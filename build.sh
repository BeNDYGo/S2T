#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=14.0
export RUSTFLAGS="${RUSTFLAGS:--C target-cpu=generic} --remap-path-prefix=$HOME=/home/build"
export S2T_CODESIGN_IDENTITY="${S2T_CODESIGN_IDENTITY:--}"
./scripts/rebuild-tinyasr.sh
./scripts/build-app.sh
codesign --verify --deep --strict dist/S2T.app
echo "Built dist/S2T.app and dist/S2T-icon.png"
