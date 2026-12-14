#!/bin/bash
# Render the same 3D shot as the app, without window controls.
set -euo pipefail
source "$(dirname "$0")/environment.sh"
xcrun swiftc "${swift_flags[@]}" ProCAD/Launch/Skyline*.swift ProCAD/ProVision/Reel.swift Tests/LaunchTests.swift -o .build/launch-tests
.build/launch-tests --movie
printf 'Verified %s/.build/Skyline.mp4\n' "$PWD"
