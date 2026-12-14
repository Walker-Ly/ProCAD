#!/bin/bash
# Export the current Juniper demonstration through the same tour encoder as the app.
set -euo pipefail
source "$(dirname "$0")/environment.sh"
cargo build --offline --locked --lib --release --manifest-path ProCore/Cargo.toml
xcrun swiftc "${swift_flags[@]}" -O -whole-module-optimization ProCAD/Model/*.swift "${render_sources[@]}" \
    ProCAD/ProVision/{ClientMovie,Reel}.swift Tests/FilmTests.swift \
    -L ProCore/target/release -lprocore -framework Accelerate -o .build/preview-tour
.build/preview-tour --full
printf 'Verified %s/.build/Juniper Walkthrough.mp4\n' "$PWD"
