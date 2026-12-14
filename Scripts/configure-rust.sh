#!/bin/bash
# Enumerate project-local Rust inputs for Xcode's user-script sandbox.
set -euo pipefail
cd "$(dirname "$0")/.."
prefix="$PWD/.toolchains/rust"
if [[ ! -x "$prefix/bin/cargo" || ! -x "$prefix/bin/rustc" ]]; then
    echo "No project-local Rust compiler. Run Scripts/bootstrap-rust.sh." >&2
    exit 1
fi
(
    cd "$prefix"
    find bin lib -type f | LC_ALL=C sort | sed 's|^|$(PROCAD_RUST_PREFIX)/|'
) > .toolchains/ProCore.xcfilelist
