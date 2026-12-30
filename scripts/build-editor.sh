#!/bin/bash
# The helper embeds Metal source and does not need Xcode's offline shader compiler.
set -euo pipefail
cd "$(dirname "$0")/.."
commit=7b923e60af99239b876f33c192b736623ab573cf
digest=f9de435f3b356d0be32198a3db551c100dcf2f6a4c85afb9c0f69a986a422fc0
work="$PWD/.local/smart"
mkdir -p "$work"
if [[ ! -e "$work/llama/.source-$commit" ]]; then
    if [[ ! -f "$work/llama.tar.gz" ]] || ! echo "$digest  $work/llama.tar.gz" | shasum -a 256 -c -; then
        curl -fLsS --retry 3 "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/$commit" -o "$work/llama.tar.gz"
    fi
    echo "$digest  $work/llama.tar.gz" | shasum -a 256 -c -
    mkdir -p "$work/llama"
    tar -xzf "$work/llama.tar.gz" -C "$work/llama" --strip-components=1
    touch "$work/llama/.source-$commit"
fi
cmake -S Smart -B "$work/build" -DLLAMA_DIR="$work/llama" -DLLAMA_BUILD_COMMIT="${commit:0:8}" -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DCMAKE_BUILD_TYPE=Release
cmake --build "$work/build" --target SeacadenceEditor --parallel 5
