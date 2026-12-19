#!/bin/bash
set -eu
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
root="$HOME/Library/Application Support/S2T/Silero"
mkdir -p "$root"
exec >>"$root/install.log" 2>&1
if [[ ! -x "$root/venv/bin/python" ]]; then
    uv venv --python 3.12 "$root/venv"
fi
uv pip install --python "$root/venv/bin/python" numpy onnxruntime
"$root/venv/bin/python" -I -B -c 'import numpy, onnxruntime'
