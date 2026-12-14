#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/StudioTests.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp ProCAD-Info.plist "$app/Info.plist"
plutil -insert CFBundleIdentifier -string 'com.walker-lee.procad.tests' "$app/Info.plist"
plutil -insert CFBundleExecutable -string StudioTests "$app/Info.plist"
plutil -insert CFBundleName -string StudioTests "$app/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$app/Info.plist"
cp ProCAD/ProVision/ProVision.metal.txt "$app/Resources/"
cp ProCAD/ProVision/Surfaces.png "$app/Resources/"
cp ProCAD/ProVision/Grounds.png "$app/Resources/"
cp ProCAD/Samples/Studio.dxf "$app/Resources/"
cp ProCAD/Samples/StudioTakeoff.procad "$app/Resources/"
cp ProCAD/ProVision/Garden.png "$app/Resources/"
cp ProCAD/ProVision/Radiance.metal.txt "$app/Resources/"
cp ProCAD/ProVision/Skyline.png ProCAD/Launch/Skyline.metal.txt "$app/Resources/"
xcrun clang -fobjc-arc -mmacosx-version-min=14 -Wall -Wextra -Werror -c ProCAD/FolioBridge.m -o .build/FolioBridge.o
xcrun swiftc -D STUDIO_TESTS -swift-version 6 -target arm64-apple-macosx14.0 -whole-module-optimization -num-threads 4 \
    -module-cache-path "$PWD/.build/modules" -import-objc-header ProCAD/FolioBridge.h .build/FolioBridge.o \
    ProCAD/*.swift ProCAD/*/*.swift Tests/StudioTests.swift Tests/BlueprintTests.swift -module-name StudioTests \
    -L ProCore/target/debug -lprocore -framework Accelerate -o "$app/MacOS/StudioTests"
"$app/MacOS/StudioTests" -ApplePersistenceIgnoreState YES "$@"

