#!/bin/bash
# Package the same local, ad-hoc signed app as the verified ZIP.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -f Build/ProCAD.zip || ! -d Build/ProCAD.app ]]; then
    echo "Run Scripts/build.sh first." >&2
    exit 1
fi
stage="$(mktemp -d "${TMPDIR:-/tmp}/ProCAD-image.XXXXXX")"
mounted=0
cleanup_procad_image() {
    if (( mounted )); then
        if ! hdiutil detach -quiet "$stage/volume"; then
            echo "Could not unmount $stage/volume. Temporary image retained." >&2
            return 1
        fi
    fi
    if [[ -d "$stage/volume" ]]; then rmdir "$stage/volume"; fi
    if [[ -d "$stage/content" ]]; then find "$stage/content" -depth -delete; fi
    if [[ -f "$stage/ProCAD.dmg" ]]; then unlink "$stage/ProCAD.dmg"; fi
    rmdir "$stage"
}
trap cleanup_procad_image EXIT
mkdir "$stage/content" "$stage/volume"
ditto -x -k Build/ProCAD.zip "$stage/content"
codesign --verify --strict --verbose=2 "$stage/content/ProCAD.app"
cmp Build/ProCAD.app/Contents/MacOS/ProCAD "$stage/content/ProCAD.app/Contents/MacOS/ProCAD"
hdiutil create -quiet -srcfolder "$stage/content" -volname ProCAD -format UDZO -fs HFS+ "$stage/ProCAD.dmg"
hdiutil verify -quiet "$stage/ProCAD.dmg"
hdiutil attach -readonly -nobrowse -quiet -mountpoint "$stage/volume" "$stage/ProCAD.dmg"
mounted=1
codesign --verify --strict --verbose=2 "$stage/volume/ProCAD.app"
cmp Build/ProCAD.app/Contents/MacOS/ProCAD "$stage/volume/ProCAD.app/Contents/MacOS/ProCAD"
hdiutil detach -quiet "$stage/volume"
mounted=0
mv "$stage/ProCAD.dmg" Build/ProCAD.dmg
(cd Build && shasum -a 256 ProCAD.dmg ProCAD.zip ProCAD.app/Contents/MacOS/ProCAD > SHA256SUMS)
printf 'Verified %s/Build/ProCAD.dmg\n' "$PWD"
