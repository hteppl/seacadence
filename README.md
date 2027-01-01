<p align="center">
  <img src=".github/assets/icon.webp" width="160" alt="Seacadence icon">
</p>

<h1 align="center">Seacadence</h1>

<p align="center">
  A macOS menu bar app for offline dictation.<br>Speak anywhere. Type nothing.
</p>

<p align="center">
  <a href="Sources/Seacadence/main.swift"><img src="https://img.shields.io/badge/version-v0.4.0-0068d9" alt="Source version v0.4.0"></a>
  <a href="https://github.com/hteppl/seacadence/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/hteppl/seacadence/build.yml?label=build&event=push" alt="Build status"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-1d1d1f?logo=apple&logoColor=white" alt="macOS 13 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-1d1d1f" alt="Tested on Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-1b7a37" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/Swift-6-f05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-0068d9" alt="SwiftUI and AppKit">
</p>

<p align="center">
  <a href="#install"><b>Install</b></a> ·
  <a href="#keyboard-shortcuts">Keyboard shortcuts</a> ·
  <a href="#privacy-and-safety">Privacy and safety</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

<p align="center">
  <img src=".github/assets/window.webp" width="49%" alt="Overview with speaking time, estimated time saved and a week of word counts">
  <img src=".github/assets/dictionary.webp" width="49%" alt="Dictionary with spoken phrases and the spellings to use for names and technical terms">
  <img src=".github/assets/panel.webp" width="49%" alt="Menu bar panel with the dictation key, daily totals and microphone">
  <img src=".github/assets/languages.webp" width="49%" alt="Languages for automatic detection and optional downloads">
</p>

<p align="center"><sub>The screenshots show example data.</sub></p>

Click where you want to type. Hold **Fn**, wait for the blue wave and speak. By default, Seacadence inserts the finished text at the cursor when you release the key. If you selected a sentence first, your words replace it.

## What it does

- Recognizes Russian, English and Ukrainian offline. **Auto** picks one language per dictation. In **Settings → Language → Manage**, choose which languages to listen for and which to use when a short phrase is ambiguous.
- Shows a blue wave as you speak. In **Settings → Recording overlay**, you can preview the last 3, 5 or 8 words or hide the window.
- Uses your **Dictionary** to spell names and technical terms. For example, enter “Сирум” as the spoken phrase and “Searoom” as the written term.
- Expands a **Voice shortcut** when you say it on its own in Clean or Smart. You can say “my signature” to insert your full sign-off.
- Lets you choose how much to change after transcription.
  - **Raw** keeps the recognizer’s wording and punctuation.
  - **Clean** applies your replacements, tidies spacing and removes simple repeats. It turns “через десять минут” into “через 10 минут”. This is the default.
  - **Smart** uses an optional local model to handle corrections and filler words, or turn speech into a list or an email.
- Lets you set different terms, shortcuts, formatting and insertion methods for each app. For example, keep line breaks in Notes and use a single line in a chat.
- Shows how many words you dictated and how much typing time you saved. The estimate assumes 40 typed words per minute.
- Stays in the menu bar when you close the window. Click the waveform to copy your last dictation, open settings or **Quit**.

## Insertion timing

In **Settings → Insertion timing**, choose when text appears in the field.

- **When finished** inserts the full text once. This is the default.
- **Live** updates a draft as you speak.
- **Every 3 words** updates the draft in groups of three words.

To move the **Recording overlay**, drag it while holding your dictation key or speaking hands-free. Drag the bottom-right corner to resize it. Seacadence remembers the position and size.

With **Automatic** or **Direct** insertion in supported native fields, start with no text selected. Seacadence can revise earlier words and apply formatting when you finish. Press **Esc** to remove an unchanged draft. The receiving app may keep a copy in its undo history or autosave.

In **PyCharm and other JetBrains terminals**, choose **Automatic** or **Paste**. Click the prompt before holding **Fn**. Each fragment briefly uses the clipboard. The first word may appear in the overlay before it reaches the prompt. Seacadence waits for recognition to confirm the word, then checks the text next to the cursor before making corrections. On a wrapped prompt it can only revise the last visible line.

If the terminal hides its text, Seacadence can still append words as they become stable. **Review earlier words** means the ending was sent but an earlier correction couldn’t be applied. **Copy** gives you the complete final text. **Esc** stops further input and text already pasted may remain. Seacadence never sends Return.

With **Smart + Live** and the **Automatic** layout, words appear as you speak. After a pause, the local editor can revise a phrase in place if the field supports corrections. When you finish, Smart checks the complete dictation. List and email formatting run only when you finish.

If you edit the draft, move the cursor or switch fields, insertion can stop. Choose **Copy** to get the corrected text if the draft could not be updated. Other unsupported editors wait until you finish. **Auto** language detection needs a little more speech before the first words appear.

## Keyboard shortcuts

| Action | Default shortcut |
|---|---|
| Dictate at the cursor or replace selected text | Hold **Fn** and release to finish |
| Dictate hands-free | Double-tap **Fn**, then tap once to finish |
| Cancel a recording, edit or preview | **Esc** |
| Insert the last dictation in the current field | **⌃⌘V** |
| Edit selected text by voice | Hold **⌃⌥E** with **Voice edits** enabled |

To change the dictation key, click **Fn** in [Settings](.github/assets/settings.webp), then press and release a new key. You can choose a modifier such as right Control, a letter or Space. A quick tap still types the letter or space. Hold it for 0.3 seconds to dictate.

To edit a sentence, download the model in **Settings → Smart** and enable **Voice edits**. Select the sentence, hold **⌃⌥E** and say “Make this a question.” Release the keys, review the result and choose **Replace**, **Copy** or **Cancel**.

## Privacy and safety

- Speech recognition and text editing run on your Mac. Audio stays in memory. The app contacts Hugging Face only when you choose to download a model.
- **History is off by default.** Seacadence keeps the last dictation in memory and saves daily totals. If you turn on [History](.github/assets/history.webp), it saves text, language, time and app name locally for seven days by default. Turning it off deletes the saved entries.
- **History → Export all** previews every saved dictation, including entries hidden by search. Choose plain text or JSON to save the text, timestamp in UTC, language, app name when available and entry ID. Anyone with the file can read it. Save it in a private folder and review it before sharing. Clearing History leaves exported files in place.
- If the field changes, is protected or refuses the text, Seacadence offers **Copy**. Before replacing a selection after a voice edit, it checks that the original field, range and text still match.
- **Automatic** insertion uses Accessibility in native fields and pastes in many web and desktop editors. Other apps can read the clipboard during a paste. Seacadence restores its previous contents only if nothing else changed them.
- In detected terminals and some IDE editors, Seacadence offers **Copy** for text with line breaks or tabs. This avoids submitting a command by accident.
- Smart can change the meaning of a sentence. Check important text. If Smart changed the last dictation, **Copy original** in the menu bar retrieves the transcript.

## Install

Seacadence v0.4.0 targets macOS 13 or later. It has been tested on an Apple M4 running macOS 26.3.1. Intel Macs and macOS 13 still need testing.

1. Choose the DMG for your Mac in [Releases](https://github.com/hteppl/seacadence/releases) or [build from source](#build-from-source). Use `arm64` for Apple silicon and `x86_64` for Intel.
2. Open the DMG and drag Seacadence to Applications. If you built it yourself, drag `dist/Seacadence.app` there instead.
3. Open Seacadence. The release builds use an ad hoc signature and are not notarized by Apple, so macOS may block the first launch.
4. In **Settings**, allow **Microphone** to capture your voice and **Accessibility** to detect the shortcut and insert text.
5. Choose a language and microphone. Russian is the default. Turn on **Launch at login** if you want Seacadence to start with your Mac.

After rebuilding with an ad hoc signature, macOS may ask for access again. If Accessibility still shows an older copy, remove it from the list and add the app in Applications.

## Built with

| | |
|---|---|
| Language | Swift 6 with strict concurrency checks |
| Interface | SwiftUI and AppKit, light and dark |
| Audio | AVAudioEngine and AVAudioConverter, 16 kHz mono |
| Recognition | [TinyASR](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84), [Telegram’s INT4 models](https://huggingface.co/TelegramMessenger/TinyASR/tree/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models), [Silero VAD](https://github.com/snakers4/silero-vad), TinyLID and TinyPar |
| Smart editing | [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/7b923e60af99239b876f33c192b736623ab573cf) with Metal and an optional [Qwen3.5-2B](https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/tree/f6d5376be1edb4d416d56da11e5397a961aca8ae) model |
| Build | Swift Package Manager and CMake |
| Tests | Swift Testing and [GitHub Actions](.github/workflows/build.yml) |

The interface and packaging adapt code from [Searoom](https://github.com/hteppl/searoom/tree/3f37736). See the [third-party credits](packaging/Licenses/README.txt) and [license files](packaging/Licenses).

## Build from source

You need the Xcode command line tools with Swift 6 and the macOS SDK, Git, CMake 3.20 or newer, and Rust with Cargo. Tested with Swift 6.3.2 and Rust 1.94.0. Run the first command from the repository root to build the app. The other two run optional tests.

```bash
./packaging/build.sh --app-only    # dist/Seacadence.app
./packaging/test.sh                # run the test suite
./scripts/smoke.sh                 # test speech, local editors and clipboard timing
```

The first build downloads the pinned engine sources and base models. The build script checks the model files, builds the local editor and signs the app ad hoc. The optional Smart model is a separate download in Settings.

The smoke test uses the macOS Milena voice, offscreen AppKit and WebKit editors, a private pasteboard shared by two processes and a pseudoterminal with no shell attached. It leaves the microphone and system clipboard alone. Set `SEACADENCE_SMART_MODEL` to the path of a local Qwen GGUF to include Smart.

To check language packs separately, run `SEACADENCE_DOWNLOAD_TESTS=1 ./packaging/test.sh --filter downloadRecognizeAndRemove`. This downloads about 96 MB to a temporary directory.

Omit `--app-only` to also create a DMG. To sign with a Developer ID, set `SIGN_IDENTITY` before building. The script does not notarize or publish the app.

## Publish a release

1. Set `version` in [main.swift](Sources/Seacadence/main.swift) to the numeric version and commit the change.
2. Tag the release commit with the same version prefixed by `v` and push the tag. For example, for version `0.4.0`, run

```bash
git tag v0.4.0
git push origin v0.4.0
```

The [release workflow](.github/workflows/release.yml) checks the tag, runs tests and builds a DMG on each architecture. It publishes both DMGs together under the tag name only after both builds pass. Rerunning the workflow replaces the matching DMGs on an existing release and keeps its notes.

## Where things live

Settings and dictionary entries live in macOS user defaults. In `~/Library/Application Support/Seacadence`, `Models/` holds optional downloads and `Activity/activity.json` holds daily totals and any history you enable. The file is unencrypted.

| Path | Purpose |
|---|---|
| [Sources/Seacadence/Core](Sources/Seacadence/Core) | Audio capture, shortcuts, recognition, formatting and text insertion |
| [Sources/Seacadence/UI](Sources/Seacadence/UI) | Menu bar panel, recording overlay and main window |
| [Sources/CTinyASR](Sources/CTinyASR) | Swift access to the TinyASR C API |
| [Smart](Smart) | Local text editor and its CMake build |
| [Tests](Tests) | Unit tests, speech integration tests and [insertion experiments](Tests/SeacadenceTests/InputMethodExperiments.swift) |
| [packaging](packaging) | App icon, bundle, signing and DMG scripts |

## License

MIT
