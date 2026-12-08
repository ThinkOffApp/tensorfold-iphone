#!/usr/bin/env python3
"""Write the download manifest of one model from a local copy of its folder.

The app bundles one manifest per model (Resources/Models/<family>.manifest.json) and downloads exactly the
files it lists, checking the size and sha256 of each. This script computes those from a folder on disk.

    python3 -I scripts/make_manifest.py --spec scripts/manifest_specs/qwen4.json \
        --model-dir <folder> --out Resources/Models/qwen4.manifest.json

What comes from where:
  * family, name, folder, repo, licence, attribution and the list of files to include: the spec (hand written,
    from the model card) or the matching command line options.
  * revision: the commit hash the Hugging Face downloader left in <folder>/.cache/huggingface/download/
    *.metadata, when that directory exists and every file agrees. Otherwise the spec's value, otherwise a
    marker that the app refuses to download from. It is never guessed.
  * path, size, sha256 of each file: computed here.
  * cross-check: the same metadata files carry an etag per file. For a large (LFS) file the etag is its sha256,
    for a small file it is its git blob sha1. Both are compared, and any mismatch is an error.

Standard library only. Reads the model folder, writes only --out (and --report / --hash-cache when given).
"""
import argparse
import concurrent.futures
import fnmatch
import hashlib
import json
import os
import re
import sys

UNPINNED = "UNPINNED-fill-in-the-40-character-commit-hash"
SCHEMA = 1
CHUNK = 8 << 20


def fail(msg):
    print("make_manifest: " + msg, file=sys.stderr)
    sys.exit(1)


def hash_file(path):
    """sha256 and git blob sha1 of a file in one pass."""
    size = os.path.getsize(path)
    sha = hashlib.sha256()
    blob = hashlib.sha1(b"blob %d\0" % size)
    seen = 0
    with open(path, "rb", buffering=0) as f:
        while True:
            chunk = f.read(CHUNK)
            if not chunk:
                break
            sha.update(chunk)
            blob.update(chunk)
            seen += len(chunk)
    if seen != size:
        fail("%s changed size while it was read" % path)
    return size, sha.hexdigest(), blob.hexdigest()


def front_matter(readme):
    """The few scalar keys of a model card's YAML header (license, license_link). No YAML parser needed."""
    out = {}
    try:
        with open(readme, encoding="utf-8") as f:
            if f.readline().strip() != "---":
                return out
            for line in f:
                if line.strip() == "---":
                    break
                m = re.match(r"^([A-Za-z_]+):\s*(\S.*)$", line)
                if m:
                    out[m.group(1)] = m.group(2).strip().strip("'\"")
    except OSError:
        pass
    return out


def hf_metadata(model_dir, rel):
    """(commit, etag) the Hugging Face downloader recorded for one file, or None."""
    p = os.path.join(model_dir, ".cache", "huggingface", "download", rel + ".metadata")
    try:
        with open(p, encoding="utf-8") as f:
            lines = [l.strip() for l in f.read().splitlines()]
    except OSError:
        return None
    if len(lines) < 2 or not re.fullmatch(r"[0-9a-f]{40}", lines[0]):
        return None
    return lines[0], lines[1].strip('"')


def walk(model_dir):
    """Relative paths of regular files and of symlinks, the cache directory left out."""
    files, links = [], {}
    for root, dirs, names in os.walk(model_dir):
        dirs[:] = sorted(d for d in dirs if not (root == model_dir and d == ".cache"))
        for n in sorted(names):
            full = os.path.join(root, n)
            rel = os.path.relpath(full, model_dir).replace(os.sep, "/")
            if os.path.islink(full):
                target = os.path.normpath(os.path.join(os.path.dirname(rel), os.readlink(full))).replace(os.sep, "/")
                links[rel] = target
            elif os.path.isfile(full):
                files.append(rel)
    return files, links


def matches(rel, patterns):
    return any(fnmatch.fnmatchcase(rel, p) for p in patterns)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model-dir", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--spec", help="JSON with the hand written fields; options below override it")
    ap.add_argument("--family")
    ap.add_argument("--name")
    ap.add_argument("--folder", help="folder name on the phone (default: the spec's, else the local folder name)")
    ap.add_argument("--repo")
    ap.add_argument("--revision")
    ap.add_argument("--license-name")
    ap.add_argument("--license-url")
    ap.add_argument("--attribution", action="append")
    ap.add_argument("--include", action="append", help="glob on the path inside the folder; repeat")
    ap.add_argument("--jobs", type=int, default=3)
    ap.add_argument("--hash-cache", help="JSON file that remembers hashes by path, size and mtime")
    ap.add_argument("--report", help="write the cross-check details here as JSON")
    a = ap.parse_args()

    spec = {}
    if a.spec:
        with open(a.spec, encoding="utf-8") as f:
            spec = json.load(f)
    model_dir = os.path.abspath(os.path.expanduser(a.model_dir))
    if not os.path.isdir(model_dir):
        fail("no such folder: " + a.model_dir)

    family = a.family or spec.get("family") or fail("no family (spec or --family)")
    folder = a.folder or spec.get("folder") or os.path.basename(model_dir)
    name = a.name or spec.get("name") or folder
    repo = a.repo or spec.get("repo") or fail("no repo (spec or --repo); it is not guessed")
    include = a.include or spec.get("include") or fail("no include patterns (spec or --include)")
    attribution = a.attribution or spec.get("attribution") or []
    card = front_matter(os.path.join(model_dir, "README.md"))
    lic = dict(spec.get("license") or {})
    if a.license_name:
        lic["name"] = a.license_name
    if a.license_url:
        lic["url"] = a.license_url
    if card.get("license"):
        lic.setdefault("id", card["license"])
        if lic.get("id") != card["license"]:
            fail("licence in the spec (%s) is not the model card's (%s)" % (lic.get("id"), card["license"]))
    if card.get("license_link"):
        lic.setdefault("url", card["license_link"])
    lic.setdefault("name", lic.get("id", ""))
    if not lic.get("name") or not lic.get("url"):
        fail("no licence name and link (spec, options or the model card header)")

    present, links = walk(model_dir)
    chosen = [p for p in present if matches(p, include)]
    left_out = [p for p in present if not matches(p, include)]
    unused = [p for p in include if not any(fnmatch.fnmatchcase(x, p) for x in present + list(links))]
    if unused:
        fail("include patterns that match nothing: " + ", ".join(unused))
    if not chosen:
        fail("nothing to include")
    # A symlink inside the folder (a local convenience, not a file of the repo) becomes a copy made on the phone.
    copies = []
    for rel, target in sorted(links.items()):
        if not matches(rel, include):
            left_out.append(rel + " -> " + target)
            continue
        if target not in chosen:
            fail("%s links to %s, which is not an included file" % (rel, target))
        copies.append({"path": rel, "from": target})

    cache = {}
    if a.hash_cache and os.path.exists(a.hash_cache):
        with open(a.hash_cache, encoding="utf-8") as f:
            cache = json.load(f)

    def one(rel):
        full = os.path.join(model_dir, rel)
        st = os.stat(full)
        key = "%s|%d|%d" % (full, st.st_size, st.st_mtime_ns)
        if key in cache:
            return rel, tuple(cache[key]), key
        return rel, hash_file(full), key

    hashed = {}
    order = sorted(chosen, key=lambda p: -os.path.getsize(os.path.join(model_dir, p)))
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, a.jobs)) as pool:
        for rel, triple, key in pool.map(one, order):
            hashed[rel] = triple
            cache[key] = list(triple)
            print("hashed %s (%d bytes)" % (rel, triple[0]), flush=True)
    if a.hash_cache:
        with open(a.hash_cache, "w", encoding="utf-8") as f:
            json.dump(cache, f)

    commits = set()
    check = {"sha256MatchesEtag": 0, "gitBlobMatchesEtag": 0, "noMetadata": 0, "mismatch": 0}
    details = []
    for rel in sorted(chosen):
        size, sha, blob = hashed[rel]
        meta = hf_metadata(model_dir, rel)
        if meta is None:
            check["noMetadata"] += 1
            details.append({"path": rel, "result": "no metadata"})
            continue
        commit, etag = meta
        commits.add(commit)
        if re.fullmatch(r"[0-9a-f]{64}", etag):
            ok, kind = etag == sha, "sha256MatchesEtag"
        elif re.fullmatch(r"[0-9a-f]{40}", etag):
            ok, kind = etag == blob, "gitBlobMatchesEtag"
        else:
            ok, kind = False, "unknown etag form"
        check[kind if ok else "mismatch"] += 1
        details.append({"path": rel, "etag": etag, "sha256": sha, "gitBlob": blob, "result": kind if ok else "MISMATCH"})

    revision = a.revision or spec.get("revision")
    if len(commits) > 1:
        fail("the Hugging Face metadata names more than one revision: " + ", ".join(sorted(commits)))
    if commits:
        found = next(iter(commits))
        if revision and revision != found:
            fail("revision given (%s) is not the one in the Hugging Face metadata (%s)" % (revision, found))
        revision, revision_source = found, "Hugging Face download metadata in the local folder"
    elif revision:
        revision_source = "spec or command line"
    else:
        revision, revision_source = UNPINNED, "not recoverable offline: fill in before the app may download this model"

    manifest = {
        "schema": SCHEMA,
        "family": family,
        "name": name,
        "folder": folder,
        "repo": repo,
        "revision": revision,
        "revisionSource": revision_source,
        "license": {"id": lic.get("id", ""), "name": lic["name"], "url": lic["url"]},
        "attribution": attribution,
        "totalBytes": sum(hashed[p][0] for p in chosen),
        "hashCheck": {k: v for k, v in check.items() if k != "mismatch"},
        "files": [{"path": p, "size": hashed[p][0], "sha256": hashed[p][1]} for p in sorted(chosen)],
        "copies": copies,
    }
    if spec.get("notes"):
        manifest["notes"] = spec["notes"]
    out_dir = os.path.dirname(os.path.abspath(a.out))
    os.makedirs(out_dir, exist_ok=True)
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
        f.write("\n")
    if a.report:
        with open(a.report, "w", encoding="utf-8") as f:
            json.dump({"revision": revision, "revisionSource": revision_source, "check": check,
                       "files": details, "leftOut": sorted(left_out)}, f, indent=2)
            f.write("\n")

    print("repo %s  revision %s (%s)" % (repo, revision, revision_source))
    print("%d files, %d bytes (%.2f GiB), %d copies" % (len(chosen), manifest["totalBytes"],
                                                     manifest["totalBytes"] / 2 ** 30, len(copies)))
    print("left out: " + (", ".join(sorted(left_out)) or "nothing"))
    print("cross-check: %(sha256MatchesEtag)d sha256 match the etag, %(gitBlobMatchesEtag)d git blob hashes match "
          "the etag, %(noMetadata)d without metadata, %(mismatch)d MISMATCH" % check)
    if check["mismatch"]:
        fail("some files do not match the Hugging Face metadata; see --report")


if __name__ == "__main__":
    main()
