#!/bin/bash
# Standalone plan-import integration tests for a Mac with Metal access.
set -euo pipefail
source "$(dirname "$0")/environment.sh"
dir=$(mktemp -d .build/plan-tests.XXXXXX)
trap 'rm -f "$dir/artifacts" "$dir/plan-tests"; rmdir "$dir"' EXIT
cargo test --offline --locked --manifest-path ProCore/Cargo.toml --test construction \
    --message-format=json door_window_and_beam_reference > "$dir/artifacts" || { cat "$dir/artifacts"; exit 1; }
archive=$(python3 - "$dir/artifacts" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    if line.startswith("{"):
        item = json.loads(line)
        if item.get("target", {}).get("name") == "procore":
            print(next(path for path in item["filenames"] if path.endswith(".a")))
            break
else:
    sys.exit("Missing ProCore test archive")
PY
)
xcrun swiftc "${swift_flags[@]}" -D PLAN_RENDER_TESTS -whole-module-optimization -num-threads 4 \
    ProCAD/Model/*.swift ProCAD/Exchange/*.swift "${render_sources[@]}" \
    Tests/{Model,Plan,PlanRender,Walk}Tests.swift "$archive" -framework Accelerate -o "$dir/plan-tests"
"$dir/plan-tests"
