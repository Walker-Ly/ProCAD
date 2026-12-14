#!/bin/bash
# Sourced by command-line build, validation and benchmark entry points.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export PATH="$PWD/.toolchains/rust/bin:$PATH"
export CARGO_HOME="$PWD/.build/cargo"
export MACOSX_DEPLOYMENT_TARGET=14.0
if [[ ! -x .toolchains/rust/bin/rustc || ! -x .toolchains/rust/bin/cargo ]]; then
    echo "Run Scripts/bootstrap-rust.sh to install the pinned project-local toolchain." >&2
    exit 1
fi
mkdir -p .build
if [[ ! -s .toolchains/ProCore.xcfilelist ]]; then Scripts/configure-rust.sh; fi
PROCAD_DERIVED="${PROCAD_DERIVED:-$PWD/.build/Xcode}"
project_flags=(-project ProCAD.xcodeproj -scheme ProCAD -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PROCAD_DERIVED" CODE_SIGN_IDENTITY=-)
swift_flags=(-swift-version 6 -target arm64-apple-macosx14.0 -module-cache-path "$PWD/.build/modules" -import-objc-header ProCore/include/ProCore.h)
render_sources=(ProCAD/ProVision/Arbor.swift ProCAD/ProVision/Camera.swift ProCAD/ProVision/Renderer.swift ProCAD/ProVision/PresentationRenderer.swift ProCAD/ProVision/Radiance.swift)

