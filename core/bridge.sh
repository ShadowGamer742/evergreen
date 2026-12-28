#!/bin/bash
# Regenerates the Swift bridge. Run after any change to exported functions, comments included.
set -e; cd "$(dirname "$0")"
cargo build -q
LIB=$(ls target/debug/libevergreen_core.so target/debug/libevergreen_core.dylib 2>/dev/null | head -1)
OUT=$(mktemp -d)
cargo run -q --features bindgen --bin uniffi-bindgen -- generate --library "$PWD/$LIB" --language swift --out-dir "$OUT"
cp "$OUT/evergreen_core.swift" ../App/Bridge/
cp "$OUT/evergreen_coreFFI.h" ../App/FFI/
cp "$OUT/evergreen_coreFFI.modulemap" ../App/FFI/module.modulemap
