<p align="center">
  <img src="Resources/tensorfold-logo.png" alt="TensorFold logo" height="104">
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="Resources/thinkoff-heart.png" alt="ThinkOff logo" height="104">
</p>

<h1 align="center">LocalFrontier for iPhone</h1>

<p align="center">
  <strong>Offline voice and text chat on iPhone. Choose from five AI models, up to Qwen4-35B, all running on the phone</strong><br>
  Powered by TensorFold
</p>

<p align="center">
  <a href="#models">Models</a> ·
  <a href="#demo-video">Demo</a> ·
  <a href="#measured-numbers">Measured Numbers</a> ·
  <a href="#build-from-source">Build from Source</a> ·
  <a href="#getting-a-model-without-a-cable">Model Download</a> ·
  <a href="#licences">Licences</a>
</p>

<p align="center">
  <strong>Two licences:</strong> the app in this repository (UI, voice, model download) is <a href="LICENSE">AGPL-3.0</a>.<br>
  The <a href="https://github.com/ThinkOffApp/TensorFold/tree/phone-0.8">TensorFold engine</a> that runs the model is <a href="https://github.com/ThinkOffApp/TensorFold/blob/phone-0.8/LICENSE">Apache 2.0</a> and lives in its own repository. <a href="#licences">Details</a>
</p>

---

> [!NOTE]
> **Version 0.8, Remote (free testing version).** Tested on an **iPhone Duo** and, for Qwen4, also on an **iPhone 16 Pro Max** and an **iPhone 18 Pro**. Other iPhones will differ. The engine commits this version is built with are pinned in [`ENGINE_PINS.json`](ENGINE_PINS.json).

**Get it:** [join the TestFlight beta](https://localfrontier.app), or [build it yourself](#build-from-source). Version 0.8 reaches the public TestFlight group when Apple has reviewed it; until then the beta has an earlier version.

## Models

Tap the model's name at the top of the chat to choose. Each card shows the size, what the model is good for and whether it is already on your phone. Every file is checked by SHA-256 before the model is used.

| Model | Download | Good for |
| --- | ---: | --- |
| **LFM3-1.7B** | 3.5 GB | Short questions and quick drafts |
| **MiniCPM5-2B** | 5.0 GB | Short questions and everyday text |
| **MiniCPM5-15B-A2.5B** | 10.5 GB | More knowledge than the small ones |
| **Inkling 2 Mini** (EXL3) | 11.1 GB | In between, with a smaller download than Qwen4 |
| **Qwen4-35B-A3B** | about 47 GB | The hardest questions, code, Canvas, photos and tools |

The small models are quick, but they get more facts wrong than Qwen4. Photos, Canvas and tools work with Qwen4 only.

## New in 0.8

- **Remote: use your iPhone by voice, in any app.** Say "open Chrome", "scroll down", "go home", "search for pizza" or "type hello". It also says the time, the date and the battery level. Remote needs the LocalFrontier pendant, a small Bluetooth board. Set it up in Settings, Hardware, Remote.
- **Try-out: flashlight, Wi-Fi and brightness by voice**, through one Apple shortcut that you add once in Settings, Hardware. It has not run on a real iPhone yet, so please tell us if it does not work. The shortcut files are made for our own bundle ids; for your own build, make one with `Tools/remote-shortcut/make.py`.
- **Longer chats:** on an iPhone with 12 GB of memory, Qwen4 can remember about four times more of a chat. Turn on Extended context in Settings.
- **Connect:** apps can let the model use their own functions (with Phone tools off), and up to 8 requests wait in line. Your own chat goes first.
- **Easier to read:** headings, points and bold words look right, and Settings are in short pages.
- **Speed:** the new engine was 4 to 12% faster on a Mac, with the same answers. It is not measured on an iPhone yet.

Thanks to **Vernon Stinebaker** (functions for connected apps, longer chats, the waiting line) and **Joey Rodriguez** (safer model loading, limits for big attachments).

## New in 0.7.2

- **Fast mode writes ordinary text about a third faster** on our iPhone Duo, with the same replies. [Numbers](#measured-numbers)
- **Coding with Canvas:** the chat says how far the page is, and no longer fills with code. The layout menu has four choices: Automatic, Big face, Half and half, Small face.
- **Small models:** the model's own thinking is taken out of the finished answer on the screen, and its tags are never read aloud. The voice can still speak the thinking itself.
- **"Scroll up"** and "scroll down" in the chat scroll the chat.
- The lobster wears an elf hat, with snow, until 30 December; Settings switches it off.

## What It Can Do

- **Chat by text or voice, offline.** Spoken replies use Apple's voices, or **Caramel 2**, a natural English voice that runs on the iPhone (1.4 GB, downloaded once).
- **Photos:** ask about a picture. Qwen4's own image part reads it on the phone.
- **Canvas:** Qwen4 writes a small web page or game, and it runs beside the chat.
- **Tools:** calendar, reminders and notes. You confirm each action.
- **Bridges (since 0.7):** connect Google and Slack in Settings, and the model on your iPhone can use your own accounts.
  Gmail: "search Gmail for my flight" finds the emails, and the model reads them on the phone. Calendar: "add it to my
  calendar". Drive: find and read your documents. Slack: search and read channels; a message is sent only after you tap
  Send. Builds from source need their own Google and Slack client IDs (`GMAIL_OAUTH_CLIENT_ID`, `SLACK_CLIENT_ID`).
- **Faster follow-ups (0.7):** a follow-up question no longer makes the model read the whole chat again.
- **Web search, only if you want it:** off until you add your own Brave or Tavily key. Then the search words go to that service. Everything else stays on the phone.
- **Your own model list:** Settings can take the address of a list made by someone else. Off until you add one.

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
- **Flash-streamed 35B engine (`Sources/Engine/`):** `Qwen4Engine` adapts the prebuilt `libtfqwen4.a` Metal engine through a clean Swift protocol (`load`, `generate`, `reset`, `close`, `greedyCheck`, memory telemetry). Only the active routed experts are streamed from flash into a bounded expert cache (sized to the memory iOS gives the app).
- **In-app model management (`Sources/Models/`):** Pinned Hugging Face manifests with SHA-256 verification and resumable Wi-Fi background downloads, or copy the model folder over USB.

---

## Measured Numbers

Tokens per second; a token is a little less than a word. Single runs, not averages, so expect differences from run to run. A warm phone is slower.

**Version 0.6 on an iPhone Duo** (17 Dec 2026):

| Model | Writing |
| --- | ---: |
| LFM3-1.7B | 54.6 to 55.4 |
| MiniCPM5-2B | 41.4 |
| MiniCPM5-15B-A2.5B | 10.4 to 11.4, and 7.6 to 8.9 on a warm phone |
| Inkling 2 Mini | 14.7 at best, 9.5 to 9.8 on a warm phone |
| Qwen4-35B-A3B | 25.9 to 27.8, and 13 to 19 on a warm phone |

**Qwen4-35B-A3B in Fast mode, best runs** (11 to 15 Dec 2026, earlier versions):

| Phone | Writing | Reading a long prompt |
| --- | ---: | ---: |
| iPhone Duo | 37.1 | 379.6 |

**Fast mode: the main change in 0.7.2, on an iPhone Duo** (22 Dec 2026, the same three questions). The model now guesses one token ahead instead of three:

| Question | Three ahead (0.7.1) | One ahead (0.7.2) |
| --- | ---: | ---: |
| A short story | 22.7 | 30.8 |
| An answer in Finnish | 18.0 | 26.6 |
| Code | 30.8 | 29.7 |

Fast mode is the default. It keeps the always-loaded weights in 4 bits instead of 8, which is faster and less exact: on one 192-token test it chose the same next token as the full-precision weights in 87% of the steps, against 97% for exact mode. You can switch it off in Settings.

<details>
<summary>Older measurements: Qwen4 in exact mode on the iPhone 16 Pro Max, 8 and 9 Dec 2026</summary>

Measured on an **iPhone 16 Pro Max** on **8 and 9 Dec 2026** (see [docs/ios-phone.md](https://github.com/ThinkOffApp/TensorFold/blob/phone-0.8/docs/ios-phone.md) for the full switch list):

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

</details>

> [!IMPORTANT]
> - The app needs Apple's `com.apple.developer.kernel.increased-memory-limit` entitlement for Qwen4's full speed (paid Apple Developer account). With less memory it picks a smaller expert cache by itself and is slower.
> - On its first load Qwen4 writes helper files beside the model, so that later loads take seconds. In Fast mode they take about 9 GB of extra storage.
> - A question and its answer share 4,096 tokens by default (10+ GiB devices have an opt-in 16K setting in Settings).

---

## Repository Structure

| Path | Role |
| --- | --- |
| `Sources/Engine/TensorFoldEngine.swift` | Shared engine protocol (`load`, `EngineConfig` with explicit `cacheMB`, `generate`, `reset`, `close`, `greedyCheck`, memory figures), the `Qwen4Engine` adapter for `libtfqwen4.a` and the `Inkling2Engine` adapter for `libtfinkling2.a` |
| `Sources/App/ChatSession.swift` | Single active engine lifecycle, chat turns, Stop handling, and headless measurement hooks (`TF_AUTOCHAT`, `TF_QWEN4_AUTOCHAT`) |
| `Sources/UI/` | Chat interface, expert cache menu, live telemetry bar (prefill, decode tok/s, peak memory), voice picker, model download sheet, and greedy reference check |
| `Sources/Voice/` | On-device `SpeechCapture`, `SentenceChunker`, `SpokenLanguage`, and `VoiceChat` (no network) |
| `Sources/Models/` | Pinned-manifest resumable HTTP Range downloader (`Sources/Models/Core`) and background `URLSession` coordinator (`ModelDownloadCenter.swift`) |
| `ENGINE_PINS.json` | Exact engine repositories, branches, and commits (full hashes; `scripts/build_ios.sh` checks them) this app is built against, one per engine |

---

## Build from Source

### Prerequisites

- **macOS** with **Xcode** and the iOS 26 SDK or newer (the app needs iOS 26)
- **Zig 0.17.0** (matching `.zig-version` in the engine repo)
- **`xcodegen`** (`brew install xcodegen`)
- **Apple Developer account** with a provisioning profile granting `com.apple.developer.kernel.increased-memory-limit`
- **iPhone** with 8 GB RAM, and free storage for the model you choose: from 3.5 GB, and for Qwen4 about 47 GB plus 9 GB for its helper files

### Step 1: Build the iOS Engine Libraries

Clone [ThinkOffApp/TensorFold](https://github.com/ThinkOffApp/TensorFold/tree/phone-0.8), check out the commit that [`ENGINE_PINS.json`](ENGINE_PINS.json) names (on the `phone-0.8` branch), and run the two build steps from its [`docs/ios-phone.md`](https://github.com/ThinkOffApp/TensorFold/blob/phone-0.8/docs/ios-phone.md):

```sh
git checkout 5babf0f20b8ced5f4dad3f8ada8db8e624788ee4
ZIG=/path/to/zig-0.17.0/zig
LIB=$("$ZIG" env | sed -n 's/.*\.lib_dir = "\(.*\)".*/\1/p')
tools/ios/zig_lib_ios.sh "$LIB" /tmp/zig-lib-ios

"$ZIG" build qwen4-app-lib -Dios-zig-lib=/tmp/zig-lib-ios
# Produces zig-out/ios/libtfqwen4.a (Qwen4, LFM3 and both MiniCPM5 models) and tools/ios/tfqwen4.h
```

Then build the Inkling library from a second checkout at the `inkling2Exl3` commit in [`ENGINE_PINS.json`](ENGINE_PINS.json) (on the `phone-inkling2` branch):

```sh
git checkout 660b7355ebb3f4a3bae7ad85f5d95dbabd4692c9
"$ZIG" build inkling2-app-lib -Dinkling2-ios-zig-lib=/tmp/zig-lib-ios
# Produces zig-out/ios/libtfinkling2.a and zig-out/ios/tfinkling2.h
```

### Step 2: Build and Sign the iPhone App

From this repository, point `QWEN_REPO` and `INKLING_REPO` at your two TensorFold checkouts and run the build script (it never installs anything automatically):

```zsh
QWEN_REPO=/path/to/TensorFold INKLING_REPO=/path/to/TensorFold-inkling BUNDLE_ID=your.bundle.id scripts/build_ios.sh OUT_DIR [PROFILE]
```

- The script refuses a TensorFold checkout that is not at the pinned commit or has changed files. `ALLOW_UNPINNED_ENGINE=1` builds with it anyway.
- The signing team is read from your provisioning profile. Omit `[PROFILE]` to let the script pick an installed development profile matching `BUNDLE_ID` (or a wildcard profile).
- Output is a signed `OUT_DIR/TensorFold.app`.
- This standard build speaks with Apple's voices. The Caramel 2 voice needs the project made from `project-caramel.yml`, whose first lines say what it needs.

### Step 3: Run the macOS Unit Tests

The downloader core and manifest verification tests run locally on macOS against a local HTTP Range test server (`scripts/dev_range_server.py`) with a synthetic test model:

```zsh
swift test
```

### Step 4: Install and Load the Model

1. Install `OUT_DIR/TensorFold.app` onto your iPhone with Xcode (**Window -> Devices and Simulators**) or `xcrun devicectl`.
2. Get a model onto the phone in either of two ways:
   - **In-app download:** open **Models** in the app menu to download over Wi-Fi with SHA-256 verification.
   - **Over USB cable:** copy the model's folder, for example `Qwen4-35B-A3B-NVFP4` (containing `config.json` and the `.safetensors` shards) into the app's **Documents** folder using Finder or the iOS Files app. For Qwen4, the Hugging Face repo keeps `tokenizer.json` only in `tokenizer-compat/`, and the engine reads it from the top of the folder, so first copy it there: `cp tokenizer-compat/tokenizer.json .` inside the model folder (the in-app download does this for you). Without it, loading stops with `UnsupportedModel`. The same step applies to checking the engine on a Mac with `qwen4-app-check`.
3. Open the app once while the phone is online. iOS has to verify the developer certificate of a freshly installed development build and shows "Unable to Verify App" in airplane mode. After that first launch the app runs fully offline.

---

## Getting a Model Without a Cable

A model that is not already in **Documents** can be downloaded inside the app (model picker, or **Models** in the menu). The app displays the download size, available free space, model licence, and attribution first, downloads over Wi-Fi in the background, verifies every file by SHA-256, and only makes the folder visible once every check passes. A folder copied by cable continues to work as before.

- `Resources/Models/*.manifest.json`, one per model: pinned Hugging Face repo, full commit revision, licence, attribution, and per-file size and SHA-256 (generated by `scripts/make_manifest.py`). A manifest without a full commit hash is refused.
- `Sources/Models/Core`: resumable HTTP Range downloader writing into `<folder>.partial` until every file passes verification.
- `Sources/Models/ModelDownloadCenter.swift`: background `URLSession` manager and app delegate hook.

---

## Licences

Two different licences apply to what ends up on the phone. GitHub's sidebar only shows the one for this repository.

| Part | Licence | Where it lives |
| --- | --- | --- |
| **The app** (UI, voice, model download, build scripts) | **AGPL-3.0-only** | This repository, [`LICENSE`](LICENSE) |
| **The TensorFold engine** (runs the model) | **Apache License 2.0** | [ThinkOffApp/TensorFold, `phone-0.8` branch](https://github.com/ThinkOffApp/TensorFold/tree/phone-0.8), a fork of [ashhart/TensorFold](https://github.com/ashhart/TensorFold). Its licence and notices are copied in [`Resources/Acknowledgements/`](Resources/Acknowledgements) and shown in the app |
| **The model** (`Qwen4-35B-A3B-NVFP4`) | Apache License 2.0, by its authors | [Hugging Face](https://huggingface.co/RadixArk/Qwen4-35B-A3B-NVFP4), downloaded separately, never stored here |
| **Inkling 2 Mini** (EXL3) | Apache License 2.0, by its authors | [Hugging Face](https://huggingface.co/turboderp/Inkling-2-Mini-exl3), downloaded separately, never stored here |
| **LFM3-1.7B, MiniCPM5-2B, MiniCPM5-15B, Caramel 2** | Their authors' licences, shown in the app before the download | Hugging Face, downloaded separately, never stored here |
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

Pull requests are welcome, and so are bug reports and suggestions as issues. What you contribute stays public under
AGPL-3.0, and you keep your copyright.

ThinkOff also plans to distribute this app through the Apple App Store, in a version that contains closed source parts.
A contribution goes into that version only if its author has agreed to it in writing, for example in a comment on the
pull request. Without that it stays in the public version here.
