#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Original ray tracing checks for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
flags=(-std=c++20 -Wall -Wextra -Werror -fobjc-arc -O2)
for sdk in iphoneos macosx; do
    if [[ "$sdk" == iphoneos ]]; then
        target=arm64-apple-ios26.0
    else
        target=arm64-apple-macos26.0
    fi
    xcrun -sdk "$sdk" metal -std=metal3.1 -fno-fast-math -c rays.metal -o "$tmp/$sdk.air"
    xcrun -sdk "$sdk" metallib "$tmp/$sdk.air" -o "$tmp/$sdk.metallib"
    xcrun -sdk "$sdk" clang++ -target "$target" -isysroot "$(xcrun -sdk "$sdk" --show-sdk-path)" \
        "${flags[@]}" -c FH2LiveRays.mm -o "$tmp/$sdk.o"
    echo "Built $sdk Metal library and Objective-C++ encoder"
done
xcrun -sdk macosx clang++ "${flags[@]}" -target arm64-apple-macos26.0 -framework Foundation \
    -framework Metal test.mm "$tmp/macosx.o" -o "$tmp/test"
MTL_DEBUG_LAYER=1 "$tmp/test" "$tmp/macosx.metallib"
