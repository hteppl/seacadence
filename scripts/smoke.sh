#!/bin/bash
# Optional end-to-end fixture. Uses installed macOS voices, never the microphone.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
say -v Milena -o "$work/ru.aiff" "Привет, я буду через десять минут. Ты уже заказал кофе?"
if [[ -n "${SEACADENCE_SMART_MODEL:-}" ]]; then
    say -v Milena -o "$work/smart.aiff" "Перенеси встречу на пятницу, нет, лучше на понедельник в три часа дня."
    say -v Milena -o "$work/edit.aiff" "Замени пятницу на понедельник."
    export SEACADENCE_EDIT_FIXTURE="$work/edit.aiff"
    export SEACADENCE_SMART_FIXTURE="$work/smart.aiff"
    if [[ -z "${SEACADENCE_EDITOR:-}" ]]; then scripts/build-editor.sh; fi
fi
SEACADENCE_FIXTURE="$work/ru.aiff" packaging/test.sh --filter IntegrationTests
afconvert -f WAVE -d LEI16@16000 -c 1 "$work/ru.aiff" "$work/ru.wav"
swift build -c release
.build/release/Seacadence --transcribe "$work/ru.wav" ru --runs 5
