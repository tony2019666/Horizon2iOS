#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Original HDR test for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for sdk in macosx iphoneos; do
  xcrun -sdk "$sdk" metal -std=metal3.1 -c hdr.metal -o "$tmp/$sdk.air"
  xcrun -sdk "$sdk" metallib "$tmp/$sdk.air" -o "$tmp/$sdk.metallib"
  echo "Built $sdk Metal library"
done
xcrun -sdk macosx clang++ -std=c++20 -O2 -fobjc-arc -Wall -Wextra -Werror \
  -framework Foundation -framework Metal sky.mm -o "$tmp/sky"
MTL_DEBUG_LAYER=1 "$tmp/sky" "$tmp/macosx.metallib"
