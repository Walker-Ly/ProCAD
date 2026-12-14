#!/bin/bash
set -euo pipefail
cd "$SRCROOT"
export PATH="$PROCAD_RUST_PREFIX/bin:$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
if ! command -v cargo >/dev/null; then
    echo "error: ProCore needs Rust. Run Scripts/bootstrap-rust.sh once."
    exit 1
fi
export CARGO_TARGET_DIR="$TARGET_TEMP_DIR/ProCore"
export CARGO_HOME="$TARGET_TEMP_DIR/CargoHome"
flags=(--lib)
profile=debug
if [[ "$CONFIGURATION" == Release ]]; then flags+=(--release); profile=release; fi
cargo build --offline --locked --manifest-path ProCore/Cargo.toml "${flags[@]}"
cp "$CARGO_TARGET_DIR/$profile/libprocore.a" "$BUILT_PRODUCTS_DIR/libprocore.a"

