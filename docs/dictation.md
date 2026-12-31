# Dictation guide

[Seacadence](../README.md) inserts the final text when you release the dictation key. To try it, open a blank TextEdit document and put the cursor on an empty line. Hold **Fn**, wait for the blue wave, speak a sentence and release. Press **Esc** during a recording to discard it.

## Choose a key

Click the key at the top of [Settings](../.github/assets/settings.webp). Press and release one key to assign it. **Esc** cancels the change. **Reset to Fn** restores the default. The assignment follows the physical key across keyboard layouts.

| Key | How it works |
|---|---|
| Fn, Control, Option, Command or Shift | Hold to dictate. With **Hands-free** on, double-tap to start and tap once to finish. Left and right modifiers are distinct. |
| Letters, Space, arrows and other ordinary keys | Tap to type, or hold for 0.3 seconds to dictate instead of repeating the key. Two taps still type twice. |
| Caps Lock | Press once to start and again to finish. Caps Lock also changes capitalization. |

If Globe switches keyboards, check the Globe key action in macOS Keyboard settings. macOS may handle some system and media keys before Seacadence receives them.

## Choose what appears while you speak

In **Settings → Dictation → Recording overlay**, choose **Waveform** (the default), **Last 3 words**, **Last 5 words**, **Last 8 words** or **Hidden**. The setting applies to your next recording.

The preview updates as you speak. Words can change as Seacadence hears more of the sentence. With **Auto**, the first words appear once Seacadence selects a language. Only the finished text goes into your editor.

With **Hidden**, the waveform in the menu bar changes to a filled circle while recording. You can still review voice edits, see errors and choose **Copy** if insertion fails.

## Choose languages

The default language is Russian. English and Ukrainian are also included. Choose **Auto** to detect the language once at the start of each dictation. In **Settings → Language → Manage**, check the languages you use and choose a fallback for short or uncertain phrases.

Three optional packs add French and German, Spanish, Italian and Portuguese, or Polish, Czech and Slovak. Each download is about 32 MB. Once a pack is installed, select a language directly or check it in the Auto list.

## Names, shortcuts and app settings

In [Dictionary](../.github/assets/dictionary.webp), enter a **Written term** to guide recognition. The recognizer uses up to 32 distinct hints. To replace a particular phrase in Clean or Smart, also fill in **Spoken phrase**. Replacements match whole phrases regardless of case.

Use **Voice shortcuts** for longer passages. For example, save “running late” as “I’ll be ten minutes late. Please start without me.” Say just “running late” to insert the saved text exactly. A longer sentence that contains the phrase stays a dictation.

Choose **Add app…** to give an app its own terms, voice shortcuts, formatting mode, text style, insertion method or Smart layout. App-specific entries take priority over entries for all apps.

## Smart formatting and voice edits

Download Qwen3.5-2B (1.28 GB) in **Settings → Smart**. Choose **Smart** under **Formatting**, then choose **Automatic**, **List** or **Email**. Clean runs while the model is unavailable. The first request can take longer while Metal compiles shaders.

The editor runs in a separate process that receives text over anonymous pipes and exits after each request. If Smart fails during dictation, Seacadence uses the original transcript. You can remove the model in Settings and keep dictating with Raw or Clean.

To give instructions for selected text, enable **Voice edits** and hold **⌃⌥E**. The app needs to be able to read the selection through Accessibility. Selections can contain up to 4,000 UTF-16 code units. The instructions, selection and reply must also fit the model’s 4,096-token context. Review the result before choosing **Replace**. If the selection has changed, you can still copy the preview.

## When text does not appear

Check the field before trying again. A clipboard reader can request the text before the editor does, and an editor can report success without displaying it. To avoid duplicates, Seacadence does not retry an uncertain insertion automatically.

- Choose **Copy** on the overlay or **Copy last dictation** in the menu bar.
- Move the cursor to the intended field and press **⌃⌘V** to insert the last dictation there. The destination app’s settings apply. You can change the shortcut to **⌃⇧V** or turn it off in **Settings → Insert last dictation**.
- Leave **Insertion method** on **Automatic** unless a particular app needs an override. To change it for one app, use **Dictionary → Add app… → Insertion**.

| Method | Behavior |
|---|---|
| Automatic | Tries Accessibility in native fields and falls back to one paste if selection writes are unsupported. Uses paste in web editors, Electron, Codex and Telegram Desktop. |
| Direct | Writes the selection through Accessibility only. |
| Paste | Sends one **⌘V** using the clipboard. If no reader requests the text within 1.5 seconds, Seacadence offers **Copy**. |
| Typing | Sends a single Unicode key event for one line of up to 20 UTF-16 code units. Some editors ignore it. |

In detected terminals, Automatic and Paste accept a single line without tabs or control characters. Direct and Typing offer **Copy**. Some IDEs expose a terminal and a code editor as the same type of field, so the same limits can apply to both. See the [insertion experiments](input-methods.md) for examples and test coverage.

## Activity and history

[Overview](../.github/assets/window.webp) shows totals for today, the last seven days or all time. Speaking speed counts the words you said before shortcut expansion. Time saved compares the length of the final text at 40 typed words per minute with the time you spent speaking.

[History](../.github/assets/history.webp) is optional. **Keep for** offers Today, 7 days, 30 days or Forever. Search by text or app name, copy an entry, delete it or choose **Clear history**. Voice edit instructions and selected text stay out of history. Turning history off deletes saved entries and keeps the daily totals.

## Test a recording from the command line

After [building the app](../README.md#build-from-source), run these commands from the repository root with a recording named `input.aiff`.

```bash
afconvert -f WAVE -d LEI16@16000 -c 1 input.aiff phrase.wav
.build/release/Seacadence --transcribe phrase.wav auto --languages ru,en,uk --preferred ru
.build/release/Seacadence --transcribe phrase.wav ru --hint 'pull request' --hint Xcode --weight 1.5 --runs 5
```

The file command accepts 16 kHz mono audio and prints the transcript to standard output. `first_audio_ms` measures how much audio the recognizer received before its first result. `finish_ms` measures only the final decoder call.

For tests without an app build, run `./scripts/bootstrap.sh` before `./packaging/test.sh`. The smoke test uses synthetic speech and an offscreen text view. Set `SEACADENCE_SMART_MODEL` to an existing `Qwen3.5-2B-Q4_K_M.gguf` file to include Smart in `./scripts/smoke.sh`. The tests never fetch Smart weights. Set `SEACADENCE_DOWNLOAD_TESTS=1` for the optional language pack download test in a temporary directory.
