#!/bin/bash
# Optional end-to-end fixture. Uses installed macOS voices, never the microphone.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT

# Test delayed pasteboard reads in a separate process without touching the
# user's clipboard, opening a window or posting a key to another app.
core=Sources/Seacadence/Core
swiftc -swift-version 6 "$core"/{TextInsertion,InsertionPolicy,TerminalInput,LiveText,Shortcut,ShortcutKey}.swift \
    Tests/ClipboardProbe/main.swift -o "$work/clipboard-probe"
"$work/clipboard-probe"

say -v Milena -o "$work/ru.aiff" "Привет, я буду через десять минут. Ты уже заказал кофе?"
if [[ -n "${SEACADENCE_SMART_MODEL:-}" ]]; then
    say -v Milena -o "$work/smart.aiff" "Перенеси встречу на пятницу, нет, лучше на понедельник в три часа дня."
    say -v Milena -o "$work/edit.aiff" "Замени пятницу на понедельник."
    export SEACADENCE_EDIT_FIXTURE="$work/edit.aiff"
    export SEACADENCE_SMART_FIXTURE="$work/smart.aiff"
    if [[ -z "${SEACADENCE_EDITOR:-}" ]]; then scripts/build-editor.sh; fi
fi
SEACADENCE_FIXTURE="$work/ru.aiff" SEACADENCE_WEB_TESTS=1 SEACADENCE_KEY_TESTS=1 \
    packaging/test.sh --no-parallel --filter 'IntegrationTests|InputMethodExperiments|WebInputExperiments'
afconvert -f WAVE -d LEI16@16000 -c 1 "$work/ru.aiff" "$work/ru.wav"
swift build -c release
.build/release/Seacadence --transcribe "$work/ru.wav" ru --runs 5
