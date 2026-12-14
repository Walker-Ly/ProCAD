#!/bin/bash
# Optional, local toolchain for Apple Silicon. No modifications to shell profiles.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
prefix="$root/.toolchains/rust"
if [[ $(uname -m) != arm64 || $(uname -s) != Darwin ]]; then
    echo "Install a native Rust toolchain for this architecture instead." >&2
    exit 1
fi
cache="${1:-$root/.build/rust-dist}"
mkdir -p "$cache"
cd "$cache"
while read -r package digest; do
    distribution="$package-1.100.1-aarch64-apple-darwin"
    archive="$distribution.tar.xz"
    if [[ ! -f "$archive" ]]; then
        curl --location --fail --show-error --retry 2 "https://static.rust-lang.org/dist/2026-11-27/$archive" -o "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 -c -
    tar -xf "$archive"
    "$distribution/install.sh" --prefix="$prefix" --disable-ldconfig
done <<'PACKAGES'
rustc 48a4996564c1abca4cc127fb6c4a074fa3f30a5a4e28541352410507dd994201
rust-std 8095a1b29a4ea8cc9233515a47aacc7708c2ff79a5b9b914242ce4dff1627b84
cargo cac3f5071773bce283547d7077c6503762d416f30eaf6cfdb0fca7664bd1887f
clippy 0eb73a6b5b7c6cbf44da39f0da017b23442a500b4ba565ea880af48df10bde82
rustfmt 714c9d5f41eaaaf4b436b0880eec137a19daf98966514eeba435fdb040ea18e1
PACKAGES
"$prefix/bin/rustc" -V
"$root/Scripts/configure-rust.sh"
