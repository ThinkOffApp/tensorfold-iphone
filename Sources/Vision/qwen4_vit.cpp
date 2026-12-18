#include "qwen4_vit.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_map>
#include <vector>

#ifdef __APPLE__
#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK
#endif
#include <Accelerate/Accelerate.h>
#endif

namespace {

constexpr int kDepth = 27;
constexpr int kHidden = 1152;
constexpr int kIntermediate = 4304;
constexpr int kHeads = 16;
constexpr int kHeadDim = 72;
constexpr int kPatchSize = 16;
constexpr int kMerge = 2;
constexpr int kPatchWidth = 3 * 2 * kPatchSize * kPatchSize; // 1536
constexpr int kGridSide = 48;                                // 48*48 = 2304
constexpr int kMergedDim = kHidden * kMerge * kMerge;        // 4608
constexpr int kOutHidden = 2048;
constexpr float kEps = 1e-6f;

struct TensorSpan {
    uint64_t offset = 0; // relative to data_base
    uint64_t nbytes = 0;
};

static inline float bf16_to_f32(uint16_t b) {
    uint32_t u = static_cast<uint32_t>(b) << 16;
    float f;
    std::memcpy(&f, &u, sizeof(f));
    return f;
}

static inline uint16_t f32_to_bf16_rn(float v) {
    uint32_t u;
    std::memcpy(&u, &v, sizeof(u));
    if (std::isnan(v)) return 0x7fc0;
    return static_cast<uint16_t>((u + 0x7fffu + ((u >> 16) & 1u)) >> 16);
}

static inline float rnd_bf16(float v) {
    return bf16_to_f32(f32_to_bf16_rn(v));
}

static void set_err(char *buf, size_t cap, const std::string &msg) {
    if (!buf || cap == 0) return;
    std::snprintf(buf, cap, "%s", msg.c_str());
}

static bool pread_all(int fd, void *dst, size_t nbytes, uint64_t offset) {
    uint8_t *p = static_cast<uint8_t *>(dst);
    size_t done = 0;
    while (done < nbytes) {
        ssize_t r = ::pread(fd, p + done, nbytes - done, static_cast<off_t>(offset + done));
        if (r <= 0) return false;
        done += static_cast<size_t>(r);
    }
    return true;
}

// Minimal parser for safetensors JSON header: extracts `"model.visual.*": { ... "data_offsets": [a, b] ... }`.
static bool parse_safetensors_header(
    const char *json, size_t len,
    std::unordered_map<std::string, TensorSpan> &out
) {
    size_t pos = 0;
    auto skip_ws = [&]() {
        while (pos < len && (json[pos] == ' ' || json[pos] == '\n' || json[pos] == '\r' || json[pos] == '\t')) ++pos;
    };
    auto parse_str = [&](std::string &s) -> bool {
        skip_ws();
        if (pos >= len || json[pos] != '"') return false;
        ++pos;
        s.clear();
        while (pos < len && json[pos] != '"') {
            if (json[pos] == '\\' && pos + 1 < len) ++pos;
            s.push_back(json[pos++]);
        }
        if (pos >= len || json[pos] != '"') return false;
        ++pos;
        return true;
    };

    const std::string needle = "\"model.visual.";
    size_t search = 0;
    while (true) {
        size_t found = std::string::npos;
        for (size_t i = search; i + needle.size() <= len; ++i) {
            if (std::memcmp(json + i, needle.data(), needle.size()) == 0) {
                found = i;
                break;
            }
        }
        if (found == std::string::npos) break;
        pos = found;
        std::string key;
        if (!parse_str(key)) break;
        search = pos;

        const char *doff = "\"data_offsets\"";
        size_t doff_len = std::strlen(doff);
        size_t obj_end = pos;
        int depth = 0;
        bool in_str = false;
        while (obj_end < len) {
            char c = json[obj_end];
            if (c == '"' && (obj_end == 0 || json[obj_end - 1] != '\\')) in_str = !in_str;
            if (!in_str) {
                if (c == '{') ++depth;
                else if (c == '}') {
                    --depth;
                    if (depth == 0) { ++obj_end; break; }
                }
            }
            ++obj_end;
        }
        size_t off_pos = std::string::npos;
        for (size_t i = pos; i + doff_len <= obj_end; ++i) {
            if (std::memcmp(json + i, doff, doff_len) == 0) {
                off_pos = i + doff_len;
                break;
            }
        }
        if (off_pos != std::string::npos) {
            while (off_pos < obj_end && json[off_pos] != '[') ++off_pos;
            if (off_pos < obj_end) {
                ++off_pos;
                char *end1 = nullptr;
                char *end2 = nullptr;
                unsigned long long a = std::strtoull(json + off_pos, &end1, 10);
                while (end1 && *end1 && *end1 != ',') ++end1;
                if (end1 && *end1 == ',') {
                    unsigned long long b = std::strtoull(end1 + 1, &end2, 10);
                    if (b >= a) {
                        out[key] = TensorSpan{static_cast<uint64_t>(a), static_cast<uint64_t>(b - a)};
                    }
                }
            }
        }
        search = obj_end;
    }
    return !out.empty();
}

static std::string find_vision_shard(const std::string &model_dir) {
    std::string idx_path = model_dir + "/model.safetensors.index.json";
    FILE *f = std::fopen(idx_path.c_str(), "rb");
    if (!f) return model_dir + "/model.safetensors";
    std::fseek(f, 0, SEEK_END);
    long sz = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    std::string buf(static_cast<size_t>(sz), '\0');
    if (std::fread(buf.data(), 1, buf.size(), f) != buf.size()) {
        std::fclose(f);
        return model_dir + "/model.safetensors";
    }
    std::fclose(f);

    const std::string key = "\"model.visual.patch_embed.proj.weight\"";
    size_t p = buf.find(key);
    if (p == std::string::npos) return model_dir + "/model.safetensors";
    p = buf.find(':', p + key.size());
    if (p == std::string::npos) return model_dir + "/model.safetensors";
    size_t q1 = buf.find('"', p + 1);
    size_t q2 = (q1 == std::string::npos) ? std::string::npos : buf.find('"', q1 + 1);
    if (q1 == std::string::npos || q2 == std::string::npos) return model_dir + "/model.safetensors";
    return model_dir + "/" + buf.substr(q1 + 1, q2 - q1 - 1);
}

static void unpack_bf16(const uint16_t *src, float *dst, size_t n) {
    for (size_t i = 0; i < n; ++i) dst[i] = bf16_to_f32(src[i]);
}

// C[M, N] = A[M, K] @ B[N, K]^T
static void gemm_nt(int M, int N, int K, const float *A, const float *B, float *C) {
#ifdef __APPLE__
    cblas_sgemm(
        CblasRowMajor, CblasNoTrans, CblasTrans,
        M, N, K,
        1.0f, A, K, B, K,
        0.0f, C, N
    );
#else
    for (int m = 0; m < M; ++m) {
        const float *ar = A + static_cast<size_t>(m) * K;
        float *cr = C + static_cast<size_t>(m) * N;
        for (int n = 0; n < N; ++n) {
            const float *br = B + static_cast<size_t>(n) * K;
            float s = 0.0f;
            for (int k = 0; k < K; ++k) s += ar[k] * br[k];
            cr[n] = s;
        }
    }
#endif
}

struct ShardReader {
    int fd = -1;
    uint64_t data_base = 0;
    std::unordered_map<std::string, TensorSpan> tensors;

    bool read_vec(const std::string &name, std::vector<uint16_t> &dst) const {
        auto it = tensors.find(name);
        if (it == tensors.end()) return false;
        size_t count = static_cast<size_t>(it->second.nbytes / 2);
        dst.resize(count);
        return pread_all(fd, dst.data(), it->second.nbytes, data_base + it->second.offset);
    }

    bool gemm_nt_streamed(
        int M, int N, int K,
        const float *A,
        const std::string &weight_name,
        float *C,
        std::vector<uint16_t> &bf16_buf,
        std::vector<float> &w_buf,
        int max_chunk_rows = 1152
    ) const {
        auto it = tensors.find(weight_name);
        if (it == tensors.end()) return false;
        const uint64_t base_off = data_base + it->second.offset;
        const int chunk = std::min(N, max_chunk_rows);
        const size_t need = static_cast<size_t>(chunk) * K;
        if (bf16_buf.size() < need) bf16_buf.resize(need);
        if (w_buf.size() < need) w_buf.resize(need);

        if (chunk == N) {
            if (!pread_all(fd, bf16_buf.data(), static_cast<size_t>(N) * K * 2, base_off)) return false;
            unpack_bf16(bf16_buf.data(), w_buf.data(), static_cast<size_t>(N) * K);
            gemm_nt(M, N, K, A, w_buf.data(), C);
            return true;
        }

        std::vector<float> c_chunk(static_cast<size_t>(M) * chunk);
        for (int n0 = 0; n0 < N; n0 += chunk) {
            int nc = std::min(chunk, N - n0);
            uint64_t off = base_off + static_cast<uint64_t>(n0) * K * 2;
            if (!pread_all(fd, bf16_buf.data(), static_cast<size_t>(nc) * K * 2, off)) return false;
            unpack_bf16(bf16_buf.data(), w_buf.data(), static_cast<size_t>(nc) * K);
            gemm_nt(M, nc, K, A, w_buf.data(), c_chunk.data());
            for (int m = 0; m < M; ++m) {
                std::memcpy(
                    C + static_cast<size_t>(m) * N + n0,
                    c_chunk.data() + static_cast<size_t>(m) * nc,
                    static_cast<size_t>(nc) * sizeof(float)
                );
            }
        }
        return true;
    }
};

static void layernorm_bf16(
    const float *x, const uint16_t *w_bf16, const uint16_t *b_bf16,
    float *y, int rows, int D
) {
    std::vector<float> w(D), b(D);
    unpack_bf16(w_bf16, w.data(), D);
    unpack_bf16(b_bf16, b.data(), D);
    for (int r = 0; r < rows; ++r) {
        const float *xr = x + static_cast<size_t>(r) * D;
        float *yr = y + static_cast<size_t>(r) * D;
        float sum = 0.0f;
        for (int i = 0; i < D; ++i) sum += xr[i];
        float mean = sum / static_cast<float>(D);
        float var = 0.0f;
        for (int i = 0; i < D; ++i) {
            float d = xr[i] - mean;
            var += d * d;
        }
        float inv = 1.0f / std::sqrt(var / static_cast<float>(D) + kEps);
        for (int i = 0; i < D; ++i) {
            yr[i] = rnd_bf16((xr[i] - mean) * inv * w[i] + b[i]);
        }
    }
}

struct Taps {
    int i[2];
    float w[2];
};

static Taps make_taps(int index, int size) {
    float side_m1 = static_cast<float>(kGridSide - 1);
    float denom = static_cast<float>(std::max(size, 2) - 1);
    float src = static_cast<float>(index) * side_m1 / denom;
    float fl = std::floor(src);
    Taps out{};
    for (int o = 0; o < 2; ++o) {
        int raw = static_cast<int>(fl) + o;
        out.i[o] = std::max(0, std::min(kGridSide - 1, raw));
        float dist = std::fabs(src - fl - static_cast<float>(o));
        out.w[o] = std::max(1.0f - dist, 0.0f);
    }
    return out;
}

} // namespace

extern "C" int tf_qwen4_vit_encode(
    const char *model_dir,
    const uint8_t *rgb_u8,
    int width,
    int height,
    float *out_embeddings,
    TFQwen4VitStats *stats,
    char *err_buf,
    size_t err_cap
) {
    auto t0 = std::chrono::steady_clock::now();

    if (!model_dir || !rgb_u8 || !out_embeddings) {
        set_err(err_buf, err_cap, "null argument");
        return -1;
    }
    if (width <= 0 || height <= 0 || (width % 32) != 0 || (height % 32) != 0) {
        set_err(err_buf, err_cap, "width and height must be positive multiples of 32");
        return -2;
    }

    const int gw = width / kPatchSize;
    const int gh = height / kPatchSize;
    const int N = gw * gh;
    const int M4 = N / (kMerge * kMerge);
    const int bw = gw / kMerge;

    std::string shard_path = find_vision_shard(model_dir);
    int fd = ::open(shard_path.c_str(), O_RDONLY);
    if (fd < 0) {
        set_err(err_buf, err_cap, "failed to open shard: " + shard_path);
        return -3;
    }
#ifdef F_NOCACHE
    // Avoid polluting iOS clean page cache with 852 MiB of one-shot vision weights.
    ::fcntl(fd, F_NOCACHE, 1);
#endif
    struct stat st{};
    if (::fstat(fd, &st) != 0 || st.st_size < 16) {
        ::close(fd);
        set_err(err_buf, err_cap, "failed to stat shard");
        return -4;
    }
    uint64_t hlen = 0;
    if (!pread_all(fd, &hlen, sizeof(hlen), 0) || 8 + hlen > static_cast<uint64_t>(st.st_size)) {
        ::close(fd);
        set_err(err_buf, err_cap, "corrupt safetensors header");
        return -6;
    }

    std::string header_json(static_cast<size_t>(hlen), '\0');
    if (!pread_all(fd, header_json.data(), header_json.size(), 8)) {
        ::close(fd);
        set_err(err_buf, err_cap, "failed to read safetensors header");
        return -6;
    }

    ShardReader reader;
    reader.fd = fd;
    reader.data_base = 8 + hlen;
    if (!parse_safetensors_header(header_json.data(), header_json.size(), reader.tensors)) {
        ::close(fd);
        set_err(err_buf, err_cap, "no model.visual.* tensors found in shard");
        return -7;
    }
    header_json.clear();
    header_json.shrink_to_fit();

    // 1. Pack RGB pixels into merge-order patches [N, 1536] (with temporal dup t=0,1)
    std::vector<float> px(static_cast<size_t>(N) * kPatchWidth);
    std::vector<int> hw(static_cast<size_t>(N) * 2);
    std::vector<int> pos_idx(static_cast<size_t>(N) * 4);
    std::vector<float> pos_wts(static_cast<size_t>(N) * 4);

    for (int i = 0; i < N; ++i) {
        int in_col = i % kMerge;
        int in_row = (i / kMerge) % kMerge;
        int block_col = (i / (kMerge * kMerge)) % bw;
        int block_row = i / (kMerge * kMerge * bw);
        int r = block_row * kMerge + in_row;
        int c = block_col * kMerge + in_col;
        hw[i * 2] = r;
        hw[i * 2 + 1] = c;

        Taps ht = make_taps(r, gh);
        Taps wt = make_taps(c, gw);
        for (int a = 0; a < 2; ++a) {
            for (int b = 0; b < 2; ++b) {
                pos_idx[i * 4 + a * 2 + b] = ht.i[a] * kGridSide + wt.i[b];
                pos_wts[i * 4 + a * 2 + b] = ht.w[a] * wt.w[b];
            }
        }

        float *row_out = px.data() + static_cast<size_t>(i) * kPatchWidth;
        for (int dy = 0; dy < kPatchSize; ++dy) {
            int py = r * kPatchSize + dy;
            for (int dx = 0; dx < kPatchSize; ++dx) {
                int px_col = c * kPatchSize + dx;
                const uint8_t *rgb = rgb_u8 + (static_cast<size_t>(py) * width + px_col) * 3;
                for (int ch = 0; ch < 3; ++ch) {
                    float val = rnd_bf16((static_cast<float>(rgb[ch]) / 255.0f - 0.5f) / 0.5f);
                    size_t idx0 = ((static_cast<size_t>(ch) * 2 + 0) * kPatchSize + dy) * kPatchSize + dx;
                    size_t idx1 = ((static_cast<size_t>(ch) * 2 + 1) * kPatchSize + dy) * kPatchSize + dx;
                    row_out[idx0] = val;
                    row_out[idx1] = val;
                }
            }
        }
    }

    // 2. Reusable scratch buffers (zero mmap; ~10 MiB BF16 read buf + ~20 MiB FP32 weight buf)
    std::vector<float> x(static_cast<size_t>(N) * kHidden);
    std::vector<float> h(static_cast<size_t>(N) * kHidden);
    std::vector<float> acc(static_cast<size_t>(N) * std::max(3 * kHidden, kIntermediate));
    std::vector<float> q(static_cast<size_t>(N) * kHidden);
    std::vector<float> k_buf(static_cast<size_t>(N) * kHidden);
    std::vector<float> v_buf(static_cast<size_t>(N) * kHidden);
    std::vector<float> att(static_cast<size_t>(N) * kHidden);
    std::vector<float> mid(static_cast<size_t>(N) * kIntermediate);
    std::vector<uint16_t> bf16_buf;
    std::vector<float> w_buf;
    bf16_buf.reserve(static_cast<size_t>(kIntermediate) * kHidden);
    w_buf.reserve(static_cast<size_t>(kIntermediate) * kHidden);

    std::vector<uint16_t> bias_tmp, nw_tmp, nb_tmp, pos_tmp;

    // 3. Patch embed + bilinear pos_embed
    if (!reader.gemm_nt_streamed(N, kHidden, kPatchWidth, px.data(), "model.visual.patch_embed.proj.weight", acc.data(), bf16_buf, w_buf) ||
        !reader.read_vec("model.visual.patch_embed.proj.bias", bias_tmp) ||
        !reader.read_vec("model.visual.pos_embed.weight", pos_tmp)) {
        ::close(fd);
        set_err(err_buf, err_cap, "missing patch_embed or pos_embed tensors");
        return -8;
    }

    for (int r = 0; r < N; ++r) {
        const int *ri = pos_idx.data() + r * 4;
        const float *rw = pos_wts.data() + r * 4;
        for (int i = 0; i < kHidden; ++i) {
            float hh = rnd_bf16(acc[static_cast<size_t>(r) * kHidden + i] + bf16_to_f32(bias_tmp[i]));
            float p = 0.0f;
            for (int t = 0; t < 4; ++t) {
                p += bf16_to_f32(pos_tmp[static_cast<size_t>(ri[t]) * kHidden + i]) * rw[t];
            }
            x[static_cast<size_t>(r) * kHidden + i] = rnd_bf16(hh + rnd_bf16(p));
        }
    }
    pos_tmp.clear();
    pos_tmp.shrink_to_fit();

    // 4. 2D axial rotary frequencies
    constexpr int kHalf = kHeadDim / 2;    // 36
    constexpr int kQuarter = kHeadDim / 4; // 18
    float inv_freq[kQuarter];
    for (int i = 0; i < kQuarter; ++i) {
        inv_freq[i] = 1.0f / std::pow(10000.0f, static_cast<float>(2 * i) / static_cast<float>(kHalf));
    }
    const float scale = 1.0f / std::sqrt(static_cast<float>(kHeadDim));

    // 5. Stream 27 ViT blocks one at a time via pread
    std::vector<float> scores(static_cast<size_t>(N) * N);
    std::vector<float> att_head(static_cast<size_t>(N) * kHeadDim);
    for (int b = 0; b < kDepth; ++b) {
        std::string pfx = "model.visual.blocks." + std::to_string(b) + ".";

        if (!reader.read_vec(pfx + "norm1.weight", nw_tmp) ||
            !reader.read_vec(pfx + "norm1.bias", nb_tmp)) {
            ::close(fd);
            set_err(err_buf, err_cap, "missing norm1 in block " + std::to_string(b));
            return -9;
        }
        layernorm_bf16(x.data(), nw_tmp.data(), nb_tmp.data(), h.data(), N, kHidden);

        if (!reader.gemm_nt_streamed(N, 3 * kHidden, kHidden, h.data(), pfx + "attn.qkv.weight", acc.data(), bf16_buf, w_buf, 3 * kHidden) ||
            !reader.read_vec(pfx + "attn.qkv.bias", bias_tmp)) {
            ::close(fd);
            set_err(err_buf, err_cap, "missing qkv in block " + std::to_string(b));
            return -9;
        }

        for (int r = 0; r < N; ++r) {
            float ph = static_cast<float>(hw[r * 2]);
            float pw = static_cast<float>(hw[r * 2 + 1]);
            const float *ar = acc.data() + static_cast<size_t>(r) * 3 * kHidden;
            for (int head = 0; head < kHeads; ++head) {
                size_t o = (static_cast<size_t>(head) * N + r) * kHeadDim;
                for (int j = 0; j < kHeadDim; ++j) {
                    int c = head * kHeadDim + j;
                    int pj = j < kHalf ? j + kHalf : j - kHalf;
                    int pc = head * kHeadDim + pj;
                    int jj = j % kHalf;
                    float ang = jj < kQuarter ? ph * inv_freq[jj] : pw * inv_freq[jj - kQuarter];
                    float cs = std::cos(ang), sn = std::sin(ang);
                    float sign = j < kHalf ? -1.0f : 1.0f;

                    float qx = rnd_bf16(ar[c] + bf16_to_f32(bias_tmp[c]));
                    float qp = rnd_bf16(ar[pc] + bf16_to_f32(bias_tmp[pc]));
                    float kx = rnd_bf16(ar[kHidden + c] + bf16_to_f32(bias_tmp[kHidden + c]));
                    float kp = rnd_bf16(ar[kHidden + pc] + bf16_to_f32(bias_tmp[kHidden + pc]));

                    q[o + j] = rnd_bf16(qx * cs + sign * qp * sn);
                    k_buf[o + j] = rnd_bf16(kx * cs + sign * kp * sn);
                    v_buf[o + j] = rnd_bf16(ar[2 * kHidden + c] + bf16_to_f32(bias_tmp[2 * kHidden + c]));
                }
            }
        }

        for (int head = 0; head < kHeads; ++head) {
            const float *qh = q.data() + static_cast<size_t>(head) * N * kHeadDim;
            const float *kh = k_buf.data() + static_cast<size_t>(head) * N * kHeadDim;
            const float *vh = v_buf.data() + static_cast<size_t>(head) * N * kHeadDim;

#ifdef __APPLE__
            cblas_sgemm(
                CblasRowMajor, CblasNoTrans, CblasTrans,
                N, N, kHeadDim,
                scale, qh, kHeadDim, kh, kHeadDim,
                0.0f, scores.data(), N
            );
#else
            gemm_nt(N, N, kHeadDim, qh, kh, scores.data());
            for (float &s : scores) s *= scale;
#endif
            for (int r = 0; r < N; ++r) {
                float *sr = scores.data() + static_cast<size_t>(r) * N;
                float mx = sr[0];
                for (int c = 1; c < N; ++c) if (sr[c] > mx) mx = sr[c];
                float sum = 0.0f;
                for (int c = 0; c < N; ++c) {
                    sr[c] = std::exp(sr[c] - mx);
                    sum += sr[c];
                }
                float inv = 1.0f / sum;
                for (int c = 0; c < N; ++c) sr[c] *= inv;
            }
#ifdef __APPLE__
            cblas_sgemm(
                CblasRowMajor, CblasNoTrans, CblasNoTrans,
                N, kHeadDim, N,
                1.0f, scores.data(), N, vh, kHeadDim,
                0.0f, att_head.data(), kHeadDim
            );
#else
            for (int r = 0; r < N; ++r) {
                for (int d = 0; d < kHeadDim; ++d) {
                    float s = 0.0f;
                    for (int c = 0; c < N; ++c) s += scores[static_cast<size_t>(r) * N + c] * vh[static_cast<size_t>(c) * kHeadDim + d];
                    att_head[static_cast<size_t>(r) * kHeadDim + d] = s;
                }
            }
#endif
            for (int r = 0; r < N; ++r) {
                float *dst = att.data() + static_cast<size_t>(r) * kHidden + head * kHeadDim;
                const float *src = att_head.data() + static_cast<size_t>(r) * kHeadDim;
                for (int d = 0; d < kHeadDim; ++d) dst[d] = rnd_bf16(src[d]);
            }
        }

        if (!reader.gemm_nt_streamed(N, kHidden, kHidden, att.data(), pfx + "attn.proj.weight", acc.data(), bf16_buf, w_buf, kHidden) ||
            !reader.read_vec(pfx + "attn.proj.bias", bias_tmp)) {
            ::close(fd);
            set_err(err_buf, err_cap, "missing attn.proj in block " + std::to_string(b));
            return -9;
        }
        for (int r = 0; r < N; ++r) {
            for (int i = 0; i < kHidden; ++i) {
                size_t idx = static_cast<size_t>(r) * kHidden + i;
                float y = rnd_bf16(acc[idx] + bf16_to_f32(bias_tmp[i]));
                x[idx] = rnd_bf16(x[idx] + y);
            }
        }

        if (!reader.read_vec(pfx + "norm2.weight", nw_tmp) ||
            !reader.read_vec(pfx + "norm2.bias", nb_tmp)) {
            ::close(fd);
            set_err(err_buf, err_cap, "missing norm2 in block " + std::to_string(b));
            return -9;
        }
        layernorm_bf16(x.data(), nw_tmp.data(), nb_tmp.data(), h.data(), N, kHidden);

        if (!reader.gemm_nt_streamed(N, kIntermediate, kHidden, h.data(), pfx + "mlp.linear_fc1.weight", acc.data(), bf16_buf, w_buf, kIntermediate) ||
            !reader.read_vec(pfx + "mlp.linear_fc1.bias", bias_tmp)) {
            ::close(fd);
            set_err(err_buf, err_cap, "missing mlp.fc1 in block " + std::to_string(b));
            return -9;
        }
        constexpr float kBeta = 0.7978845608028654f;
        for (int r = 0; r < N; ++r) {
            for (int i = 0; i < kIntermediate; ++i) {
                size_t idx = static_cast<size_t>(r) * kIntermediate + i;
                float v = rnd_bf16(acc[idx] + bf16_to_f32(bias_tmp[i]));
                float g = 0.5f * v * (1.0f + std::tanh(kBeta * (v + 0.044715f * v * v * v)));
                mid[idx] = rnd_bf16(g);
            }
        }

        if (!reader.gemm_nt_streamed(N, kHidden, kIntermediate, mid.data(), pfx + "mlp.linear_fc2.weight", acc.data(), bf16_buf, w_buf, kHidden) ||
            !reader.read_vec(pfx + "mlp.linear_fc2.bias", bias_tmp)) {
            ::close(fd);
            set_err(err_buf, err_cap, "missing mlp.fc2 in block " + std::to_string(b));
            return -9;
        }
        for (int r = 0; r < N; ++r) {
            for (int i = 0; i < kHidden; ++i) {
                size_t idx = static_cast<size_t>(r) * kHidden + i;
                float y = rnd_bf16(acc[idx] + bf16_to_f32(bias_tmp[i]));
                x[idx] = rnd_bf16(x[idx] + y);
            }
        }
    }

    // 6. Merger: LayerNorm(1152) -> reinterpret [M4, 4608] -> fc1(4608,4608) + exact GELU -> fc2(2048,4608)
    if (!reader.read_vec("model.visual.merger.norm.weight", nw_tmp) ||
        !reader.read_vec("model.visual.merger.norm.bias", nb_tmp)) {
        ::close(fd);
        set_err(err_buf, err_cap, "missing merger.norm");
        return -10;
    }
    layernorm_bf16(x.data(), nw_tmp.data(), nb_tmp.data(), h.data(), N, kHidden);

    std::vector<float> m_acc(static_cast<size_t>(M4) * kMergedDim);
    std::vector<float> m_mid(static_cast<size_t>(M4) * kMergedDim);
    if (!reader.gemm_nt_streamed(M4, kMergedDim, kMergedDim, h.data(), "model.visual.merger.linear_fc1.weight", m_acc.data(), bf16_buf, w_buf, 1152) ||
        !reader.read_vec("model.visual.merger.linear_fc1.bias", bias_tmp)) {
        ::close(fd);
        set_err(err_buf, err_cap, "missing merger.fc1");
        return -10;
    }
    for (int r = 0; r < M4; ++r) {
        for (int i = 0; i < kMergedDim; ++i) {
            size_t idx = static_cast<size_t>(r) * kMergedDim + i;
            float v = rnd_bf16(m_acc[idx] + bf16_to_f32(bias_tmp[i]));
            float g = 0.5f * v * (1.0f + std::erff(v * 0.7071067811865476f));
            m_mid[idx] = rnd_bf16(g);
        }
    }

    if (!reader.gemm_nt_streamed(M4, kOutHidden, kMergedDim, m_mid.data(), "model.visual.merger.linear_fc2.weight", out_embeddings, bf16_buf, w_buf, 1024) ||
        !reader.read_vec("model.visual.merger.linear_fc2.bias", bias_tmp)) {
        ::close(fd);
        set_err(err_buf, err_cap, "missing merger.fc2");
        return -10;
    }
    for (int r = 0; r < M4; ++r) {
        for (int i = 0; i < kOutHidden; ++i) {
            size_t idx = static_cast<size_t>(r) * kOutHidden + i;
            out_embeddings[idx] = rnd_bf16(out_embeddings[idx] + bf16_to_f32(bias_tmp[i]));
        }
    }

    ::close(fd);

    auto t1 = std::chrono::steady_clock::now();
    if (stats) {
        stats->width = width;
        stats->height = height;
        stats->num_patches = N;
        stats->num_visual_tokens = M4;
        stats->out_hidden_size = kOutHidden;
        stats->encode_seconds = std::chrono::duration<double>(t1 - t0).count();
        stats->peak_scratch_bytes = (px.size() + x.size() + h.size() + acc.size() + q.size()
            + k_buf.size() + v_buf.size() + att.size() + mid.size() + w_buf.size()
            + scores.size() + m_acc.size() + m_mid.size()) * sizeof(float)
            + bf16_buf.size() * sizeof(uint16_t);
    }
    return 0;
}

extern "C" int tf_qwen4_vit_encode_bf16(
    const char *model_dir,
    const uint8_t *rgb_u8,
    int width,
    int height,
    uint16_t *out_bf16,
    TFQwen4VitStats *stats,
    char *err_buf,
    size_t err_cap
) {
    if (!out_bf16 || width <= 0 || height <= 0 || (width % 32) != 0 || (height % 32) != 0) {
        set_err(err_buf, err_cap, "invalid arguments to tf_qwen4_vit_encode_bf16");
        return -1;
    }
    const size_t n_vis = static_cast<size_t>(width / 32) * static_cast<size_t>(height / 32);
    std::vector<float> tmp(n_vis * kOutHidden);
    int rc = tf_qwen4_vit_encode(model_dir, rgb_u8, width, height, tmp.data(), stats, err_buf, err_cap);
    if (rc != 0) return rc;
    for (size_t i = 0; i < tmp.size(); ++i) {
        out_bf16[i] = f32_to_bf16_rn(tmp[i]);
    }
    return 0;
}
