<p align="center">
  <img src="Resources/tensorfold-logo.png" alt="TensorFold logo" height="104">
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="Resources/thinkoff-heart.png" alt="ThinkOff logo" height="104">
</p>

<h1 align="center">TensorFold for iPhone</h1>

<p align="center">
  <strong>Offline voice and text chat for iPhone running Qwen4-35B-A3B (NVFP4) completely on device</strong>
</p>

<p align="center">
  <a href="#demo-video">Watch the Offline Demo</a> ·
  <a href="#measured-numbers">Measured Numbers</a> ·
  <a href="#build-from-source">Build from Source</a> ·
  <a href="#getting-a-model-without-a-cable">Model Download</a> ·
  <a href="#licences">Licences</a>
</p>

<p align="center">
  <strong>Two licences:</strong> the app in this repository (UI, voice, model download) is <a href="LICENSE">AGPL-3.0</a>.<br>
  The <a href="https://github.com/ThinkOffApp/TensorFold/tree/phone-preview">TensorFold engine</a> that runs the model is <a href="https://github.com/ThinkOffApp/TensorFold/blob/phone-preview/LICENSE">Apache 2.0</a> and lives in its own repository. <a href="#licences">Details</a>
</p>

---

> [!NOTE]
> **Preview release.** The Qwen4 numbers below were measured on an **iPhone 16 Pro Max** only (8 GB RAM); Inkling 2 Mini was measured on an iPhone Duo only. This app links the `phone-preview` branch of [ThinkOffApp/TensorFold](https://github.com/ThinkOffApp/TensorFold/blob/phone-preview/docs/ios-phone.md) (pinned in [`ENGINE_PINS.json`](ENGINE_PINS.json)). The public app + public engine commit pair compiles, signs and passes all 34 macOS unit tests, and this pair ran on the iPhone 16 Pro Max on 9 Dec 2026 (the short benchmark, model already on the phone; see Scope & caveats). An earlier pin ran three short spoken turns there on 8 Dec 2026 at 5.2 to 5.8 tok/s. The demo video and the table below come from builds of the same code in our working tree.

## Demo Video

https://github.com/user-attachments/assets/de6771bd-ee98-49c8-a8c2-82c18269571a

A spoken, hands-free conversation with the phone in airplane mode, recorded on an iPhone 16 Pro Max on 8 Dec 2026. It has sound: GitHub's player starts muted, so tap the speaker icon to hear the phone listen and answer aloud (1 min 48 s).

<p align="center">
  <img src="docs/img/demo-still.jpg" alt="TensorFold on an iPhone 16 Pro Max: a spoken conversation with Qwen4-35B-A3B, airplane mode on, 5.7 tok/s and 4.33 GiB peak in the status line" width="300">
</p>

- If the player does not show: [the same video as a file](docs/video/demo.mp4) (7 MB)
- [The announcement with this video on X](https://x.com/i/status/2130312162014880205)
- Earlier demo on X: [a spoken conversation about quantum gravity and consciousness](https://x.com/i/status/2130257525756821724) (real time, not sped up; two long answer parts were cut for length)

---

## How It Works

![TensorFold for iPhone: On-Device Voice and Chat Pipeline](docs/img/app-overview.png)

No server and no cloud calls: the 35B language model, speech recognition, and spoken replies all run locally on your iPhone.

- **On-device voice chat (`Sources/Voice/`):** `SpeechCapture` streams microphone input through Apple's on-device `SFSpeechRecognizer` (network disabled). `SentenceChunker` splits streamed tokens into speakable sentences, `SpokenLanguage` picks a natural on-device voice per sentence, and `VoiceChat` speaks answers aloud via `AVSpeechSynthesizer` while the model is still generating. A spoken question starts a hands-free conversation: after each answer has been read out the microphone opens again by itself, until nothing is said for 10 seconds. Tap the mic button or Stop to interrupt.
- **Flash-streamed 35B engine (`Sources/Engine/`):** `Qwen4Engine` adapts the prebuilt `libtfqwen4.a` Metal engine through a clean Swift protocol (`load`, `generate`, `reset`, `close`, `greedyCheck`, memory telemetry). Only the active routed experts are streamed from flash into a bounded expert cache (`1536 MB`), keeping peak memory around `4.3 GiB`.
- **In-app model management (`Sources/Models/`):** Pinned Hugging Face manifests with SHA-256 verification and resumable Wi-Fi background downloads, or copy the model folder over USB.

---

## Measured Numbers

![Measured Footprint and Throughput on iPhone 16 Pro Max](docs/img/iphone-metrics.png)

Measured on an **iPhone 16 Pro Max** on **8 and 9 Dec 2026** (see [docs/ios-phone.md](https://github.com/ThinkOffApp/TensorFold/blob/phone-preview/docs/ios-phone.md) for the full switch list):

| Metric | Measured Result | Notes |
| --- | --- | --- |
| **Model** | `RadixArk/Qwen4-35B-A3B-NVFP4` | 46.9 GB (43.7 GiB) on disk, 40 layers, 256 experts/layer |
| **Short answers (cool phone)** | **6.0 - 6.1 tok/s** | ~110-token replies starting cool (9 Dec, weights file on; 5.9 - 6.0 on 8 Dec without it) |
| **Long spoken conversation** | **4.2 - 5.8 tok/s** | Sustained spoken chat |
| **Reading a long prompt (prefill)** | **11.9 tok/s** | 163-token prompt in 13.7 s. The same build with the whole-prompt pass switched off: 6.7 tok/s (24.3 s). Flash read while reading the prompt: 8.3 GB against 24.1 GB |
| **Reading a short prompt (prefill)** | **5.8 tok/s** | 19-token prompt; too short for the whole-prompt pass to help |
| **Time to first token** | **3.0 - 4.1 s** | Short spoken question, from sending it to the first token of the reply |
| **Model load** | **4.8 s** | From opening the model to ready, with the 8-bit weights mapped from a file beside the model (`tf-resident-q8.bin`, 2.3 GB). The first load writes that file and took 14.5 s; without the file a load takes 13.1 s |
| **Peak app memory** | **~2.1 GiB counted, ~4.3 GiB in use** | `1536 MB` expert cache. With the weights file iOS counts 2.05 GiB against the app, because the 2.3 GB of mapped weights are file pages; the phone still needs that memory. Without the file the app's own peak is ~4.3 GiB |
| **Reply verification** | **Reference-identical (short benchmarks)** | Short benchmark replies identical to the engine's own reference for this 8-bit profile |

> [!IMPORTANT]
> **Scope & caveats:**
> - Tested on **iPhone 16 Pro Max** only.
> - Prompt reading: a prompt longer than 16 tokens is now read layer by layer, so each layer's experts come off flash once for the whole prompt instead of once per 16-token step. On the 163-token prompt above that is 1.8x faster with the same reply word for word. The two prompt-reading rows were measured with this engine code in a build of our working tree; the pinned public engine commit was checked on a Mac with the phone's settings (reference replies identical, and about 7x fewer flash reads on a 1,162-token prompt) and compiled for iOS, but this exact public pair has not been run on the phone. Prompts of many hundreds of tokens have not been timed on the phone yet.
> - Large shared matrices are stored at 8-bit (`RESIDENT_Q8`) to fit in 8 GB RAM; no formal quality benchmark of that step has been run yet.
> - Weights file: on its first load the app writes the 8-bit matrices to `tf-resident-q8.bin` in the model folder (2.3 GB more storage; skipped when less than 4 GB is free) and maps them from there afterwards. The reply to the short benchmark is identical with and without the file. This app and engine commit pair ran on the iPhone 16 Pro Max on 9 Dec 2026 with the phone already warm (thermal state serious): load 4.8 s with the file and 13.1 s without, the same reply both ways, and 4.1 and 4.0 tok/s in that heat. The cool-phone rows above come from builds of the same code in our working tree.
> - Expert cache sizes above `2048 MB` are no longer offered: on this 8 GB phone `3072 MB` ran the whole phone out of memory and `2560 MB` was slower than `1536 MB`, with or without the weights file.
> - Building and running with the `1536 MB` expert cache (~4.3 GiB peak) requires Apple's `com.apple.developer.kernel.increased-memory-limit` entitlement (paid Apple Developer account).

---

## Inkling 2 Mini

The app can also run **Inkling 2 Mini** (Thinking Machines) in turboderp's EXL3 `sc_3.10bpw` version: an 11.1 GB download, against 46.9 GB for Qwen4. Pick it in the model menu or under **Models**; switching closes one model and loads the other.

- **Engine:** Metal EXL3, in its own library (`libtfinkling2.a`) from the [`phone-inkling2`](https://github.com/ThinkOffApp/TensorFold/tree/phone-inkling2) engine branch.
- **Speed:** 13.0 to 15.2 tokens per second writing on an **iPhone Duo** (14 Dec 2026, the engine's test app; 15.2 with a 3840 MB expert cache, 5.65 GiB peak).
- **Not measured yet:** any other iPhone. On a phone with less free memory the app picks a smaller cache by itself. The public app and engine pair below compiles, signs and passes the macOS unit tests, but has not been run on a phone.

---

## Repository Structure

| Path | Role |
| --- | --- |
| `Sources/Engine/TensorFoldEngine.swift` | Shared engine protocol (`load`, `EngineConfig` with explicit `cacheMB`, `generate`, `reset`, `close`, `greedyCheck`, memory figures), the `Qwen4Engine` adapter for `libtfqwen4.a` and the `Inkling2Engine` adapter for `libtfinkling2.a` |
| `Sources/App/ChatSession.swift` | Single active engine lifecycle, chat turns, Stop handling, and headless measurement hooks (`TF_AUTOCHAT`, `TF_QWEN4_AUTOCHAT`) |
| `Sources/UI/` | Chat interface, expert cache menu, live telemetry bar (prefill, decode tok/s, peak memory), voice picker, model download sheet, and greedy reference check |
| `Sources/Voice/` | On-device `SpeechCapture`, `SentenceChunker`, `SpokenLanguage`, and `VoiceChat` (no network) |
| `Sources/Models/` | Pinned-manifest resumable HTTP Range downloader (`Sources/Models/Core`) and background `URLSession` coordinator (`ModelDownloadCenter.swift`) |
| `ENGINE_PINS.json` | Exact engine repositories, branches and commits this app is built against, one per model |

---

## Build from Source

### Prerequisites

- **macOS** with **Xcode** and the iOS 26 SDK or newer (the app needs iOS 26)
- **Zig 0.17.0** (matching `.zig-version` in the engine repo)
- **`xcodegen`** (`brew install xcodegen`)
- **Apple Developer account** with a provisioning profile granting `com.apple.developer.kernel.increased-memory-limit`
- **iPhone** with 8 GB RAM and about **47 GB** of free storage (measured on iPhone 16 Pro Max)

### Step 1: Build the iOS Engine Static Library (`libtfqwen4.a`)

Clone [ThinkOffApp/TensorFold](https://github.com/ThinkOffApp/TensorFold/tree/phone-preview), check out the `phone-preview` branch, and run the two build steps from its [`docs/ios-phone.md`](https://github.com/ThinkOffApp/TensorFold/blob/phone-preview/docs/ios-phone.md):

```sh
ZIG=/path/to/zig-0.17.0/zig
LIB=$("$ZIG" env | sed -n 's/.*\.lib_dir = "\(.*\)".*/\1/p')
tools/ios/zig_lib_ios.sh "$LIB" /tmp/zig-lib-ios

"$ZIG" build qwen4-app-lib -Dios-zig-lib=/tmp/zig-lib-ios
# Produces zig-out/ios/libtfqwen4.a and tools/ios/tfqwen4.h
```

Then build the Inkling library from a second checkout, on the `phone-inkling2` branch:

```sh
"$ZIG" build inkling2-app-lib -Dinkling2-ios-zig-lib=/tmp/zig-lib-ios
# Produces zig-out/ios/libtfinkling2.a and zig-out/ios/tfinkling2.h
```

### Step 2: Build and Sign the iPhone App

From this repository, point `QWEN_REPO` and `INKLING_REPO` at your two TensorFold checkouts and run the build script (it never installs anything automatically):

```zsh
QWEN_REPO=/path/to/TensorFold INKLING_REPO=/path/to/TensorFold-inkling BUNDLE_ID=your.bundle.id scripts/build_ios.sh OUT_DIR [PROFILE]
```

- The signing team is read from your provisioning profile. Omit `[PROFILE]` to let the script pick an installed development profile matching `BUNDLE_ID` (or a wildcard profile).
- Output is a signed `OUT_DIR/TensorFold.app`.

### Step 3: Run the macOS Unit Tests

The downloader core and manifest verification tests run locally on macOS against a local HTTP Range test server (`scripts/dev_range_server.py`) with a synthetic test model:

```zsh
swift test
```

### Step 4: Install and Load the Model

> [!NOTE]
> Installing with `xcrun devicectl` and loading a model folder copied over USB is the path we ran on a phone from this public cut. The in-app download is described from the app code: the downloader has passed all 34 macOS unit tests against a local server and a small-file fetch test against Hugging Face, and has not yet been run end-to-end on an iPhone.

1. Install `OUT_DIR/TensorFold.app` onto your iPhone with Xcode (**Window -> Devices and Simulators**) or `xcrun devicectl`.
2. Get `Qwen4-35B-A3B-NVFP4` (about **47 GB** free storage required) onto the phone in either of two ways:
   - **In-app download:** open **Models** in the app menu to download over Wi-Fi with SHA-256 verification.
   - **Over USB cable:** copy the `Qwen4-35B-A3B-NVFP4` folder (containing `config.json` and the `.safetensors` shards) into the app's **Documents** folder using Finder or the iOS Files app.
3. Open the app once while the phone is online. iOS has to verify the developer certificate of a freshly installed development build and shows "Unable to Verify App" in airplane mode. After that first launch the app runs fully offline.

---

## Getting a Model Without a Cable

*(Described from the code; macOS unit tests pass, end-to-end iPhone download test pending.)*

A model that is not already in **Documents** can be downloaded inside the app (model picker, or **Models** in the menu). The app displays the download size, available free space, model licence, and attribution first, downloads over Wi-Fi in the background, verifies every file by SHA-256, and only makes the folder visible once every check passes. A folder copied by cable continues to work as before.

- `Resources/Models/qwen4.manifest.json` and `inkling2-exl3.manifest.json`: pinned Hugging Face repo, full commit revision, licence, attribution, and per-file size and SHA-256 (generated by `scripts/make_manifest.py`). A manifest without a full commit hash is refused.
- `Sources/Models/Core`: resumable HTTP Range downloader writing into `<folder>.partial` until every file passes verification.
- `Sources/Models/ModelDownloadCenter.swift`: background `URLSession` manager and app delegate hook.

---

## Licences

Two different licences apply to what ends up on the phone. GitHub's sidebar only shows the one for this repository.

| Part | Licence | Where it lives |
| --- | --- | --- |
| **The app** (UI, voice, model download, build scripts) | **AGPL-3.0-only** | This repository, [`LICENSE`](LICENSE) |
| **The TensorFold engine** (runs the model) | **Apache License 2.0** | [ThinkOffApp/TensorFold, `phone-preview` branch](https://github.com/ThinkOffApp/TensorFold/tree/phone-preview), a fork of [ashhart/TensorFold](https://github.com/ashhart/TensorFold). Its licence and notices are copied in [`Resources/Acknowledgements/`](Resources/Acknowledgements) and shown in the app |
| **The model** (`Qwen4-35B-A3B-NVFP4`) | Apache License 2.0, by its authors | [Hugging Face](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4), downloaded separately, never stored here |
| **Inkling 2 Mini** (EXL3) | Apache License 2.0, by its authors | [Hugging Face](https://huggingface.co/turboderp/Inkling-2-Mini-exl3), downloaded separately, never stored here |
| **Names and logos** | Not licensed | [`TRADEMARKS.md`](TRADEMARKS.md) |

The app code in this repository (everything under `Sources/` and `scripts/`, and the project files) is licensed under the
GNU Affero General Public License, version 3 only (AGPL-3.0-only). See `LICENSE`.

Copyright (C) 2026 ThinkOff.

Not covered by that licence:

- **The TensorFold engine.** The app links the engine as prebuilt static libraries (`vendor/ios`, not stored in this
  repository). The engine is licensed under the Apache License 2.0 by its authors, the TensorFold contributors. We do
  not relicense it: its licence and notices are shipped with the app unchanged.
- **The models.** Each model has its own licence, shown in the app before it is downloaded.
- **Names and logos.** The LocalFrontier name and icon and the ThinkOff name and heart logo are not licensed under
  the AGPL. The TensorFold name and logo belong to the TensorFold project. The image files are in the repository so
  that the app builds. A redistributed or modified version must use its own name and artwork. See
  [`TRADEMARKS.md`](TRADEMARKS.md).

### Contributions

ThinkOff plans to distribute this app through the Apple App Store, which is only possible for code ThinkOff holds the
rights to. Outside contributions can therefore only be merged from people who have signed a contributor agreement.
That agreement is not set up yet, so pull requests cannot be merged for now. Bug reports and suggestions as issues are
welcome.
