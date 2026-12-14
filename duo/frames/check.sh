#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Standalone MetalFX interpolation demo, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
flags=(-std=c++20 -O2 -Wall -Wextra -Werror -fobjc-arc)
for sdk in iphoneos macosx; do
    if [[ "$sdk" == iphoneos ]]; then
        target=arm64-apple-ios26.0
    else
        target=arm64-apple-macos26.0
    fi
    out="$tmp/$sdk"
    mkdir "$out"
    xcrun -sdk "$sdk" metal -std=metal3.1 -c live.metal -o "$out/live.air"
    xcrun -sdk "$sdk" metallib "$out/live.air" -o "$out/live.metallib"
    python3 - "$out/live.metallib" > "$out/live.inc" <<'PY'
import pathlib, sys
data = pathlib.Path(sys.argv[1]).read_bytes()
for offset in range(0, len(data), 32):
    print(",".join(map(str, data[offset:offset + 32])) + ",")
PY
    xcrun -sdk "$sdk" clang++ -target "$target" -isysroot "$(xcrun -sdk "$sdk" --show-sdk-path)" \
        "${flags[@]}" -I"$out" -c LiveEngine.mm -o "$out/engine.o"
    echo "Built $sdk Metal library and Objective-C++ encoder"
done
xcrun -sdk macosx clang++ "${flags[@]}" -target arm64-apple-macos26.0 -I"$tmp/macosx" \
    -framework Foundation -framework Metal -framework MetalFX live_test.mm -o "$tmp/check"
MTL_DEBUG_LAYER=1 "$tmp/check"
