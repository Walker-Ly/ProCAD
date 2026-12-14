#!/bin/bash
# Run from a logged-in macOS session. Metal and AppKit tests need a display.
set -euo pipefail
source "$(dirname "$0")/environment.sh"
(
    cd ProCore
    cargo fmt --check
    cargo clippy --all-targets --offline --locked -- -D warnings
    cargo test --offline --locked
    cargo test --release --offline --locked
    cargo build --lib --offline --locked
    cargo run --offline --locked --release --example fuzz -- "${PROCAD_FUZZ_CASES:-100000}" 4729021951
)
xcrun clang -mmacosx-version-min=14 -Wall -Wextra -Werror -fsanitize=address,undefined \
    -I ProCore/include Tests/Bridge.c ProCore/target/debug/libprocore.a -framework Accelerate \
    -framework CoreFoundation -o .build/bridge-test
.build/bridge-test
cp ProCAD/ProVision/Surfaces.png ProCAD/ProVision/Grounds.png .build/
xcrun swiftc "${swift_flags[@]}" ProCAD/Model/*.swift ProCAD/Exchange/*.swift ProCAD/ProVision/Camera.swift \
    Tests/{Model,Plan,Building,Review,Exchange,Finish,Walk,Grounds,Drawing,Grade,Keystone,Tally}Tests.swift \
    -L ProCore/target/debug -lprocore -framework Accelerate -o .build/model-tests
.build/model-tests
xcrun swiftc "${swift_flags[@]}" ProCAD/Model/*.swift "${render_sources[@]}" \
    Tests/VisionTests.swift -L ProCore/target/debug -lprocore -framework Accelerate -o .build/vision-tests
.build/vision-tests
xcrun swiftc "${swift_flags[@]}" ProCAD/Model/*.swift "${render_sources[@]}" \
    ProCAD/Exchange/{DXF,PlanLift,Selections}.swift Tests/{Radiance,Selections}Tests.swift \
    -L ProCore/target/debug -lprocore -framework Accelerate -o .build/radiance-tests
.build/radiance-tests 768 10
xcrun swiftc "${swift_flags[@]}" ProCAD/Launch/Skyline*.swift ProCAD/ProVision/Reel.swift Tests/LaunchTests.swift -o .build/launch-tests
.build/launch-tests
xcrun swiftc "${swift_flags[@]}" ProCAD/Model/*.swift "${render_sources[@]}" \
    ProCAD/ProVision/{ClientMovie,Reel}.swift Tests/FilmTests.swift \
    -L ProCore/target/debug -lprocore -framework Accelerate -o .build/film-tests
.build/film-tests
Scripts/test-studio.sh
xcodebuild "${project_flags[@]}" -configuration Debug test

