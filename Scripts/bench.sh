#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/environment.sh"
cargo build --locked --offline --manifest-path ProCore/Cargo.toml --release --lib --example bench
xcrun swiftc "${swift_flags[@]}" -O -whole-module-optimization ProCAD/Model/*.swift ProCAD/Exchange/*.swift Tests/LoadBench.swift \
    -L ProCore/target/release -lprocore -framework Accelerate -o .build/load-bench
xcrun swiftc "${swift_flags[@]}" -O -whole-module-optimization ProCAD/Model/*.swift "${render_sources[@]}" \
    Tests/VisionBench.swift -L ProCore/target/release -lprocore -framework Accelerate -o .build/vision-bench
sw_vers
sysctl -n machdep.cpu.brand_string hw.memsize hw.ncpu
xcodebuild -version
rustc -V
/usr/bin/time -l ProCore/target/release/examples/bench
/usr/bin/time -l .build/load-bench
/usr/bin/time -l .build/vision-bench

