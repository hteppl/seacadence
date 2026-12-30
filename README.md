<p align="center">
  <img src=".github/assets/icon.png" width="128" alt="Seacadence">
</p>

<h1 align="center">Seacadence</h1>
<p align="center"><em>Speak anywhere. Type nothing.</em></p>

Seacadence is a macOS menu bar app for offline dictation. Hold **Fn**, speak, then release to insert the final text. Russian, English and Ukrainian work with the bundled models. Eight more languages and a local text editor are available as optional downloads.

<p align="center">
  <img src=".github/assets/overview.png" width="49%" alt="Overview with word counts, speaking time and estimated typing time saved">
  <img src=".github/assets/dictionary.png" width="49%" alt="Dictionary with sample names, spelling hints and replacements">
</p>
<p align="center"><sub>SwiftUI previews with sample data. See <a href=".github/assets/settings.png">Settings</a> and <a href=".github/assets/history.png">History</a>.</sub></p>

## Local development build · 0.3.0

The minimum deployment target is macOS 13. Development and synthetic speech tests have run on an Apple M4 with macOS 26.3.1. Live microphone, global shortcuts, editor compatibility, Intel and macOS 13 still need verification.

In **Settings**, allow **Microphone** to capture your voice and **Accessibility** to detect the shortcut and write into the focused editor. After rebuilding an ad hoc signed app you may need to grant access again. Choose a microphone and optionally enable **Launch at login**. Close the window to keep the app in the menu bar. Choose **Quit** there to stop it.

| Action | Default shortcut |
| --- | --- |
| Dictate into the current field or replace its selection | Hold Fn and release to insert |
| Start hands-free dictation | Double-tap Fn, then tap once to finish |
| Discard a recording, pending edit or preview | Esc |
| Insert the last completed dictation at the current cursor | ⌃⌘V |
| Give an instruction for selected text | Hold ⌃⌥E with Voice edits enabled |

### Change the dictation key

In **Settings**, click the key in **Hold Fn to dictate**. Press and release one key to save it. Press **Esc** to cancel, or choose **Reset to Fn** to restore the default. The assignment follows the physical key when you switch keyboard layouts. Some system and media keys are handled by macOS before Seacadence receives them.

- **Fn, Control, Option, Command and Shift** support hold and hands-free double-tap. Left and right modifiers are distinct. If Globe switches keyboards, check its action in macOS Keyboard settings.
- **Letters, Space, arrows and other ordinary keys** keep their usual action on a quick tap. Hold for 0.3 seconds to dictate instead of repeating the key. Two taps still type twice. Keyboard shortcuts with modifiers keep working.
- **Caps Lock** starts dictation on one press and stops it on the next. It still changes capitalization.

You can change the reinsert shortcut to ⌃⇧V or disable it. The default language is Russian. **Auto** detects a single language per dictation. Use **Language → Manage** to choose candidates and a preferred language for short, uncertain phrases. The three extra packs cover French and German, Spanish, Italian and Portuguese, and Polish, Czech and Slovak.

## Formatting and dictionary

- **Raw** keeps TinyASR's wording and punctuation.
- **Clean** is the default. It applies explicit replacements, tidies spacing and simple repeats, and formats some unambiguous amounts such as “через десять минут” → “через 10 минут”.
- **Smart** uses a local model for self-corrections, filler words, lists and emails. In **Settings → Smart**, download Qwen3.5-2B (1.28 GB), select Smart formatting and choose Automatic, List or Email. Clean runs until the model is ready. Smart can change meaning or miss corrections. Check important text. Use **Copy original** in the menu bar to recover the last changed dictation. If editing fails the original transcript is used.

In **Dictionary**, add a written term to guide the recognizer. Up to 32 distinct hints go to the local decoder. Add a spoken phrase for a case-insensitive whole-phrase replacement, for example “Сирум” → “Searoom”. A **Voice shortcut** expands only when spoken on its own. Its saved text goes through unchanged in Clean and Smart. Choose **Add app** to give an app its own terms, shortcuts, formatting mode, text style, insertion method or Smart layout. App-specific entries take priority.

## Text insertion

Leave **Settings → Insertion method** on **Automatic**. Seacadence uses the focused field, its Accessibility ancestors and the app to choose how to insert the final text. Reinsert uses the current destination’s settings.

| Destination | Automatic behavior |
| --- | --- |
| Native fields | Replace the selection through Accessibility. Fall back to a single ⌘V only if selection writes are unsupported. |
| Web editors, Electron, Codex and Telegram Desktop | Send one ⌘V to the focused app. |
| Detected terminals and ambiguous IDE text areas, including JetBrains IDEs | Paste a single line. Offer **Copy** for line breaks, tabs or control characters. This can also affect code editors where the app exposes the same role for both. |

If a particular app needs an override, choose **Dictionary → Add app → Insertion**. **Direct** uses Accessibility only. **Paste** uses the clipboard. **Typing** sends a short Unicode key event without the clipboard. This experimental option is limited to 20 UTF-16 code units and a single line. Some apps ignore Unicode events. Terminal protections apply to every method. See the [input experiments](docs/input-methods.md) for test coverage and limitations.

### Voice edits

After downloading the model, enable **Voice edits** in Settings. Select text in an editor, hold ⌃⌥E and describe a change. Release and review the result. Choose **Replace**, **Copy** or **Cancel**. Seacadence checks the original field, range and selected text again before replacing it. The editor must expose the selection through Accessibility. The limit is 4,000 UTF-16 code units. Long inputs and answers can also exceed the model's token limits. A failed edit leaves the selection untouched.

## Privacy and recovery

- Speech and text processing run locally. Only explicit model downloads contact Hugging Face. Seacadence checks downloaded files against pinned SHA-256 digests. Audio stays in memory. The Smart helper receives text over anonymous pipes and exits after each request.
- **History is off by default.** The app keeps the latest dictation in memory for recovery. Settings, dictionary entries and daily counts persist. Overview estimates time saved relative to typing at 40 words per minute. Speaking speed uses the words spoken before shortcut expansion.
- If enabled, history saves the final text, time, language and app name as local, unencrypted JSON in `~/Library/Application Support/Seacadence/Activity`. Search, copy, delete individual entries or clear the history. Retention defaults to seven days. Turning history off clears saved entries. Voice editing instructions and selected text stay out of history.
- If focus changes, a protected field is detected or insertion fails, use **Copy**. Paste temporarily exposes the text to local clipboard readers. Seacadence restores the previous items only if the clipboard remains unchanged. If nobody requests the text within 1.5 seconds, the app offers **Copy**. A clipboard manager may read the text first. Neither a read nor a successful Accessibility call guarantees the editor accepted it. Seacadence avoids automatic retries after ambiguous results.
- Smart uses a separate local process with a 4,096-token context. Its first run can take longer while Metal compiles shaders. The optional model can be removed from Settings. The base recognizer works independently.

## Build and test

Use Swift 6 with the macOS SDK, Git, CMake 3.20 or newer and Rust with Cargo. Tested with Swift 6.3.2 and Rust 1.94.0. Run from the repository root.

```sh
scripts/bootstrap.sh
packaging/test.sh
packaging/build.sh --app-only
```

Bootstrap builds the pinned TinyASR C API and checks the four base model archives. The app build also compiles a pinned llama.cpp helper with embedded Metal source. Source archives and build caches live under ignored directories. The local app is in `dist/Seacadence.app`. No Smart weights are bundled. Signing is ad hoc by default. The build script accepts `SIGN_IDENTITY` for Developer ID signing. It does not notarize or publish the app.

Run `scripts/smoke.sh` with the macOS Milena voice installed to feed paced synthetic speech through the audio converter, recognition queue, Clean and an offscreen NSTextView. This substitutes the microphone and system Accessibility calls. Set `SEACADENCE_SMART_MODEL` to an existing Qwen3.5-2B-Q4_K_M.gguf file to include the Smart audio test. The tests never fetch Smart weights. Set `SEACADENCE_DOWNLOAD_TESTS=1` for a separate, opt-in language pack download test in a temporary directory.

```sh
afconvert -f WAVE -d LEI16@16000 -c 1 input.aiff /tmp/phrase.wav
.build/release/Seacadence --transcribe /tmp/phrase.wav auto --languages ru,en,uk --preferred ru
.build/release/Seacadence --transcribe /tmp/phrase.wav ru --hint 'pull request' --hint Xcode --weight 1.5 --runs 5
```

The explicit file command prints its transcript to stdout. It accepts mono 16 kHz audio and an installed language code or Auto. The first result time measures milliseconds of input audio. The finish time measures the final decoder call alone.

## Acknowledgements

Seacadence uses [TinyASR](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84), [Telegram's INT4 models](https://huggingface.co/TelegramMessenger/TinyASR/tree/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models), [Silero VAD](https://github.com/snakers4/silero-vad), [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/7b923e60af99239b876f33c192b736623ab573cf) and optional [Qwen3.5-2B GGUF weights](https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/tree/f6d5376be1edb4d416d56da11e5397a961aca8ae). The UI and packaging adapt code from [Searoom](https://github.com/hteppl/searoom/tree/3f37736). See [third-party licenses](packaging/Licenses).
