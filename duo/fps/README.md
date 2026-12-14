# Optional iOS frame targets

Use a dedicated [XeniOS checkout at 0761cac](https://github.com/xenios-jp/XeniOS/tree/0761cac73829cbb7dc2b85ba4060fe01e6d4bb27) for this driver. FH2 normally draws a frame every two guest vertical blanks. The patch lets the community app change that timing at runtime. Leave `guest_display_refresh_cap` enabled, its default. The uncapped branch ignores these requests.

| Requested target | Guest vertical blanks per second |
| --- | --- |
| 30 fps | 60 |
| 40 fps | 80 |
| 60 fps | 120 |
| No request, 0 or any other input | Stock 60 or PAL 50 |

A new rate starts a fresh interval. Repeating the same request leaves the deadline alone. The change affects guest timing only. It does not generate frames, change the physical display rate or guarantee a particular frame rate. Higher targets can increase heat and affect game timing. Check input, audio and elapsed race time against 30 fps during a sustained drive.

## Build

Run from the app repository root during [Metal driver setup](../../DUO.md#3-build-the-metal-driver). Set `XENIOS_SOURCE` and `XENIOS_BUILD` to the absolute paths of the dedicated checkout and its Ninja Release build directory. The build must reference that checkout. Set `rexglue_sdk` as in the main build guide.

```sh
patch="$PWD/duo/fps/xenios-frame-target.patch"
git -C "$XENIOS_SOURCE" apply --check "$patch" &&
  git -C "$XENIOS_SOURCE" apply "$patch"
```

Build the iOS Metal driver. If you previously built it, touching the source ensures the driver's object cache sees the update even after header-only edits.

```sh
touch "$XENIOS_SOURCE/src/xenia/gpu/graphics_system.cc"
XENIOS_SOURCE="$XENIOS_SOURCE" XENIOS_BUILD="$XENIOS_BUILD" \
  REXGLUE_SDK="$rexglue_sdk" metal-driver/build-ios.sh
driver=local/xenios-gpu/ios/librexgpu-xenos-metal.dylib
xcrun nm -gU "$driver" | grep ' _Fh2SetFrameTarget$'
```

Expect one matching symbol. Build the [community app](../CMakeLists.txt) with `-DFH2_METAL_DRIVER="$PWD/$driver"`. Use a fresh app build directory or force the app to relink so the post-build copy includes the new library. Verify the symbol in the bundled driver under `fh2.app/Frameworks` before signing.

The driver exports `extern "C" void Fh2SetFrameTarget(unsigned fps)`. Resolve `Fh2SetFrameTarget` after loading the driver and pass the target in fps. A stock driver has no such entry point. To revert, run `git -C "$XENIOS_SOURCE" apply -R "$patch"`, then rebuild the driver and app.

## Check the timing logic

After applying the patch, run this host test on a Mac. It requires only the new header and the C++ toolchain.

```sh
mkdir -p local
xcrun --sdk macosx clang++ -std=c++20 -Wall -Wextra -Werror -O2 \
  -fsanitize=address,undefined -fno-sanitize-recover=all \
  -I"$XENIOS_SOURCE/src" duo/fps/timing.cpp -o local/check-fps &&
  local/check-fps
```

Expect two PASS lines. The test simulates 12 seconds per selection, including repeated requests, stock fallback and changes partway through an interval. It also exercises concurrent UI requests. To check for data races, replace the two sanitizer flags with `-fsanitize=thread`. The test uses a synthetic clock and does not measure on-device performance.

## License

This optional patch and its test use the [BSD 3-Clause license](LICENSE). The original XeniOS source retains its copyright notice. Keep the notices and license terms when redistributing source or binaries.
