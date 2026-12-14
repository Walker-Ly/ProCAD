#!/bin/bash
# Ad-hoc signed Release build for local use.
set -euo pipefail
source "$(dirname "$0")/environment.sh"
xcodebuild "${project_flags[@]}" -configuration Release build
product="$PROCAD_DERIVED/Build/Products/Release/ProCAD.app"
# File Provider can attach FinderInfo to a newly built app directory on
# Desktop. Clear just this metadata on our generated bundles and revalidate.
verify_procad_bundle() {
    local attempt
    for attempt in 1 2 3; do
        if xattr "$1" | grep -Fxq com.apple.FinderInfo; then
            xattr -d com.apple.FinderInfo "$1"
        fi
        if codesign --verify --strict --verbose=2 "$1"; then return 0; fi
        # Retry only when Desktop restored the attribute during verification.
        if ! xattr "$1" | grep -Fxq com.apple.FinderInfo; then return 1; fi
    done
    return 1
}
verify_procad_bundle "$product"
entitlements="$(codesign -d --entitlements - "$product" 2>/dev/null)"
for name in com.apple.security.app-sandbox com.apple.security.files.user-selected.read-write; do
    if ! grep -Fq "$name" <<< "$entitlements"; then
        echo "Missing required entitlement $name" >&2
        exit 1
    fi
done
mkdir -p Build
# Stage separately to avoid shipping files from a prior app bundle.
stage="$(mktemp -d "${TMPDIR:-/tmp}/ProCAD-package.XXXXXX")"
ditto --norsrc "$product" "$stage/ProCAD.app"
verify_procad_bundle "$stage/ProCAD.app"
# Check the delivered archive after a real extraction outside the Desktop
# file-provider domain. Keep the signed sandbox entitlements intact.
ditto -c -k --norsrc --keepParent "$stage/ProCAD.app" "$stage/ProCAD.zip"
verify="$(mktemp -d "${TMPDIR:-/tmp}/ProCAD-verify.XXXXXX")"
ditto -x -k "$stage/ProCAD.zip" "$verify"
codesign --verify --strict --verbose=2 "$verify/ProCAD.app"
cmp "$verify/ProCAD.app/Contents/MacOS/ProCAD" "$stage/ProCAD.app/Contents/MacOS/ProCAD"
find "$verify/ProCAD.app" -depth -delete
rmdir "$verify"
mv "$stage/ProCAD.zip" Build/ProCAD.zip
if [[ -e Build/ProCAD.app ]]; then
    if [[ "$(plutil -extract CFBundleIdentifier raw Build/ProCAD.app/Contents/Info.plist)" != Walker-Lee.ProCAD ]]; then
        echo "Unexpected bundle at Build/ProCAD.app. Existing files were left in place." >&2
        exit 1
    fi
    mv Build/ProCAD.app "$stage/previous.app"
fi
if ! mv "$stage/ProCAD.app" Build/ProCAD.app; then
    if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" Build/ProCAD.app; fi
    exit 1
fi
verify_procad_bundle Build/ProCAD.app
if [[ -d "$stage/previous.app" ]]; then
    find "$stage/previous.app" -depth -delete
fi
rmdir "$stage"
printf '\nBuilt %s/Build/ProCAD.app\n' "$PWD"

