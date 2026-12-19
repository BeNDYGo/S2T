#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_SRC="$(mktemp -d)"
trap 'rm -rf "$TMP_SRC"' EXIT
REVISION=7c066a20c54601ecb909f457fd0e8cf10d3f271d
cd "$TMP_SRC"
git init -q
git remote add origin https://github.com/dkaraush/tinyasr.git
git config remote.origin.promisor true
git config remote.origin.partialclonefilter blob:none
git sparse-checkout set --no-cone /Cargo.toml /Cargo.lock /LICENSE /README.md /include /src
git fetch --filter=blob:none --depth=1 origin "$REVISION"
git checkout --detach FETCH_HEAD
RUSTFLAGS="${RUSTFLAGS:--C target-cpu=native}" cargo build --release --features c-api

mkdir -p "$ROOT_DIR/app/Sources/CTinyASR/include" "$ROOT_DIR/app/Vendor"
cp "$TMP_SRC/include/tinyasr.h" "$ROOT_DIR/app/Sources/CTinyASR/include/tinyasr.h"
cp "$TMP_SRC/target/release/libtinyasr.a" "$ROOT_DIR/app/Vendor/libtinyasr.a"

echo "==> Updated $ROOT_DIR/app/Vendor/libtinyasr.a and tinyasr.h"
