#!/bin/bash
# Fetch only the native library sources and the four base models.
set -euo pipefail
cd "$(dirname "$0")/.."
engine=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
weights=0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239
src="$PWD/.local/src/tinyasr"
mkdir -p "$src" .local/models
if [[ -x .local/cargo/bin/cargo ]]; then
    export CARGO_HOME="$PWD/.local/cargo" RUSTUP_HOME="$PWD/.local/rustup" PATH="$PWD/.local/cargo/bin:$PATH"
fi
if ! command -v cargo >/dev/null; then
    echo "Install Rust with Cargo (tested with 1.94.0). See README.md." >&2
    exit 1
fi

(
    cd "$src"
    if [[ ! -d .git ]]; then
        git init -q
        git remote add origin https://github.com/dkaraush/tinyasr.git
    fi
    if [[ $(git rev-parse --verify HEAD 2>/dev/null || true) != "$engine" ]]; then
        git fetch --filter=blob:none --depth=1 origin "$engine"
        git sparse-checkout init --cone
        git sparse-checkout set include src
        git checkout --detach "$engine"
    fi
    git diff --quiet HEAD -- Cargo.toml include src || { echo "Modified TinyASR source" >&2; exit 1; }
    MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --offline --release --features c-api
)

cd .local/models
while read -r sha name; do
    if [[ ! -f $name.gz ]] || ! echo "$sha  $name.gz" | shasum -a 256 -c -; then
        curl --fail --location --retry 3 --output "$name.gz.part" \
            "https://huggingface.co/TelegramMessenger/TinyASR/resolve/$weights/models/$name.gz"
        echo "$sha  $name.gz.part" | shasum -a 256 -c -
        mv "$name.gz.part" "$name.gz"
    fi
    gzip -dc "$name.gz" > "$name.part"
    mv "$name.part" "$name"
done <<'MODELS'
5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53 en-ru-uk.tzf
4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13 silero_vad.onnx
cc84c450dd4e4fd84932e09f1e4154cced22ce2026a2e949d26ceeca072a4d50 tinypar.tpar
40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876 tinylid.bin
MODELS
