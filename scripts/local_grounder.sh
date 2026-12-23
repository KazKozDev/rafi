#!/bin/bash
# Element finder on this computer: LFM3-VL-2B-ComputerUse in llama-server, loopback only.
# Downloads 2.2 GB once. Ctrl+C stops it. Licence of the model: LFM Open License v1.0.
set -euo pipefail
command -v llama-server >/dev/null || { echo "llama-server is missing. Run: brew install llama.cpp" >&2; exit 1; }
dir="$HOME/Library/Application Support/Rafi/models/lfm3-computer-use"
from="https://huggingface.co/Uddipan242/LFM3-VL-2B-ComputerUse/resolve/1dfc0a563aec71135b42caf10df28d003149ffb5/gguf"
mkdir -p "$dir"

fetch() { # name on the server, name here, sha256
  [ -f "$dir/$2" ] && return
  curl -fL --retry 3 -C - -o "$dir/$2.part" "$from/$1"
  echo "$3  $dir/$2.part" | shasum -a 256 -c - >/dev/null || { rm -f "$dir/$2.part"; echo "$1: wrong checksum" >&2; exit 1; }
  mv "$dir/$2.part" "$dir/$2"
}
fetch LFM3-VL-2B-ComputerUse-Q8_0.gguf model-q8.gguf 57fc4ba96fb1aa71161c6499d7326433127e872a561fe70a881cf83b3dd60b62
fetch mmproj-LFM3-VL-2B-ComputerUse-F16.gguf mmproj-f16.gguf b1605021d9fdc2a6eebbd01eb34c93968cfd76175ad603a804326ab70c27a1e2

exec llama-server -m "$dir/model-q8.gguf" --mmproj "$dir/mmproj-f16.gguf" \
  --host 127.0.0.1 --port "${RAFI_LFM3_PORT:-8791}" -c 8192 --jinja -np 1 -ngl 99
