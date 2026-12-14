# Collision guard tests

Both builds use [game_fixes.cpp](../../game_fixes.cpp). Re-run the [staging step](../../DUO.md) before rebuilding an existing Mac checkout to refresh its local copy.

The hull selector indexes adjacency by vertex count. For a missing feature or broken record it chooses the closest usable vertex in XYZ. If no candidate qualifies, it clears the contact kind and count. The original solver still handles valid and recovered records. When the solver reports that two shapes are apart despite identical finite closest points, the guard treats them as touching to avoid normalizing a zero vector.

## Run on an Apple silicon Mac

Set `rexglue_sdk` to the extracted macOS ReXGlue SDK as in the [build guide](../../DUO.md). Run from the repository root with Xcode installed. Only the SDK headers are needed.

```sh
mkdir -p local
xcrun --sdk macosx clang++ -std=c++23 -O2 -Wall -Wextra -Werror \
  -isystem "$rexglue_sdk/include" -fexperimental-library -fno-char8_t \
  -DREX_PHYSICAL_OFFSET_IN_CODE=1 -fsanitize=address,undefined \
  -fno-sanitize-recover=all duo/contact/test.cpp -o local/check-contact
local/check-contact
```

Expect three PASS lines. The test runs all 256 feature indices against a synthetic hull with 24 vertices and 14 faces. It also checks invalid lists, arithmetic overflow, empty results, signed zero and nonfinite coordinates. The arithmetic guards cannot establish whether each address is mapped. The test stubs the imported functions, so driving behavior still needs a separate in-game check.

The [GPL-3.0-only license](../../third-party/FH2-Recompiled-LICENSE) applies to the contact hooks and test.
