# TensorFold for iPhone

A voice and text chat app for iPhone that runs **Qwen4-35B-A3B (NVFP4)** on the phone itself, on the TensorFold
engine. No server: the model, the speech recognition and the spoken answers all run on the device.

This is a preview. It was measured on an iPhone 16 Pro Max only (8 GB of memory); no other phone has been tried.
The engine it links is the `phone-preview` branch of [ThinkOffApp/TensorFold](https://github.com/ThinkOffApp/TensorFold/blob/phone-preview/docs/ios-phone.md),
which also has the measured numbers.

## What is in it

- `Sources/Engine/TensorFoldEngine.swift`: the engine interface the app uses (`load`, `EngineConfig` with an explicit
  `cacheMB`, `generate` with a token callback, `reset`, `close`, `greedyCheck`, memory figures) and `Qwen4Engine`,
  the adapter for `libtfqwen4.a`.
- `Sources/App/ChatSession.swift`: one engine at a time, the chat turns, Stop, and the headless hooks used for
  measuring (`TF_AUTOCHAT`, `TF_QWEN4_AUTOCHAT`).
- `Sources/UI/`: the chat screen, the expert cache menu, the line with prefill, decode and peak memory, and the sheet
  for the greedy reference check.
- `Sources/Voice/`: voice chat. `SpeechCapture` (microphone to `SFSpeechRecognizer`, on-device only),
  `SentenceChunker` (streamed text to speakable sentences), `SpokenLanguage` (picks the voice per sentence),
  `VoiceChat` (audio session, `AVSpeechSynthesizer`, interrupting an answer by speaking). No network.
- `Sources/Models/`: the in-app model download (see below).
- `ENGINE_PINS.json`: the engine commit this app is built against.

## Build from source

You need a Mac with Xcode and the iOS SDK, Zig 0.17.0, `xcodegen`, and an Apple developer account whose provisioning
profile grants `com.apple.developer.kernel.increased-memory-limit`.

1. Build the engine library. Check out the `phone-preview` branch of ThinkOffApp/TensorFold and follow "Build the iOS
   Static Library" in its `docs/ios-phone.md`. The result is `zig-out/ios/libtfqwen4.a` in that checkout.
2. Build and sign the app. The script never installs anything:

   ```zsh
   QWEN_REPO=/path/to/TensorFold BUNDLE_ID=your.bundle.id scripts/build_ios.sh OUT_DIR [PROFILE.mobileprovision]
   ```

   The signing team comes from your provisioning profile. Without a profile argument the script looks for an installed
   development profile that matches the bundle id.
3. Install `OUT_DIR/TensorFold.app` with Xcode (Devices and Simulators) or `xcrun devicectl`.
4. Get the model onto the phone: download it inside the app, or copy the `Qwen4-35B-A3B-NVFP4` folder (with its
   `config.json`) into the app's Documents folder with Finder or the Files app. It needs about 47 GB of free storage.

## Getting a model without a cable

A model that is not in Documents can be downloaded inside the app (model picker, or Models in the menu). The app shows the size, the free space, the licence and the credits first, then downloads over Wi-Fi in the background, checks every file by sha256 and only then makes the folder visible. A folder copied by cable is used as before.

- `Resources/Models/<family>.manifest.json`: repo, pinned revision, licence, attribution and every file with size and sha256. Written by `scripts/make_manifest.py` from a local copy of the model (`--spec scripts/manifest_specs/<family>.json --model-dir <folder> --out ...`). A manifest without a full commit hash as revision is never downloaded from.
- `Sources/Models/Core`: the downloader. Files are fetched in pieces with HTTP Range into `<folder>.partial`; the folder is renamed when every file passed its check.
- `Sources/Models/ModelDownloadCenter.swift`: the background URLSession and the app delegate hook.

Tests for the downloader run on the Mac, against a local server (`scripts/dev_range_server.py`), with a made-up model:

```zsh
swift test
```

`swift run tfdl --manifest Resources/Models/qwen4.manifest.json --dest <empty dir> --only-up-to-mb 20` runs the same downloader from a terminal against the real host, small files only.

## Licence

The app code in this repository (everything under `Sources/` and `scripts/`, and the project files) is licensed under the
GNU Affero General Public License, version 3 only (AGPL-3.0-only). See `LICENSE`.

Copyright (C) 2026 ThinkOff.

Not covered by that licence:

- **The TensorFold engine.** The app links the engine as prebuilt static libraries (`vendor/ios`, not stored in this
  repository). The engine is licensed under the Apache License 2.0 by its authors. Its licence and notices are shipped
  with the app.
- **The models.** Each model has its own licence, shown in the app before it is downloaded.
- **Names and logos.** The ThinkOff name and heart logo are not licensed under the AGPL. The TensorFold name and logo
  belong to the TensorFold project. The image files are in the repository so that the app builds. A redistributed or
  modified version must use its own name and artwork.

### Contributions

ThinkOff also distributes this app through the Apple App Store, which is only possible for code ThinkOff holds the
rights to. Outside contributions can therefore only be merged from people who have signed a contributor agreement.
That agreement is not set up yet, so pull requests cannot be merged for now. Bug reports and suggestions as issues are
welcome.
