#!/bin/sh
# Runs the app's data code (models + ExerStore) on the Mac against a pretend server, with no
# network: checks that a failed read can never lead to the history being overwritten, that saves
# land in order, that offline changes are kept and retried, plus the set math and Undo.
# The app has no Xcode test target, so this compiles the real model files with a small stand-in
# for DanSwiftLib (stub/) and for ApiService (FakeApi.swift).
#   sh tests/store/run.sh
set -e
here="$(cd "$(dirname "$0")" && pwd)"
models="$here/../../danreps/models"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
xcrun swiftc -swift-version 5 -emit-module -emit-library -static -module-name DanSwiftLib \
    -o "$out/libDanSwiftLib.a" -emit-module-path "$out/DanSwiftLib.swiftmodule" "$here/stub/DanSwiftLib.swift"
xcrun swiftc -swift-version 5 -suppress-warnings -I "$out" -L "$out" -lDanSwiftLib -o "$out/storetest" \
    "$here/main.swift" "$here/FakeApi.swift" \
    "$models/ExerPersist.swift" "$models/ExerSet.swift" "$models/ExerItem.swift" \
    "$models/SetItem.swift" "$models/AthleteProfile.swift"
"$out/storetest"
