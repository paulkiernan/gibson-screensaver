#!/usr/bin/env bash
# Use the same verified wasm-pack binary in CI, manual Pages builds and releases.
set -euo pipefail
version=0.15.0
pkg="wasm-pack-v$version-x86_64-unknown-linux-musl"
sha256=c09f971ecaed9a2efc80fdcea7a00ef6b53c7fadc8c57d1f61b53a6aa66b668a
tools=$(mktemp -d)
trap 'rm -rf "$tools"' EXIT
curl -fsSL --retry 3 -o "$tools/wasm-pack.tar.gz" \
  "https://github.com/rustwasm/wasm-pack/releases/download/v$version/$pkg.tar.gz"
echo "$sha256  $tools/wasm-pack.tar.gz" | sha256sum -c -
tar -xzf "$tools/wasm-pack.tar.gz" -C "$tools" "$pkg/wasm-pack"
PATH="$tools/$pkg:$PATH" make web
