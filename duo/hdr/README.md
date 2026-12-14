# HDR presentation in Metal

The module uses two images from the same frame. A linear exposure pass identifies bright sources. A graded SDR image supplies their final color. The compute kernel builds a gain map where the two agree. The presenter applies that gain in linear light, leaves the sky continuous to the top edge and fades the effect out near the lower instruments. These screen regions assume the original 16∶9 HUD layout.

This is a standalone shader library and a runnable test. Adding it to a checkout does **not** enable HDR in the game. The host still needs to provide synchronized textures, schedule the passes, configure an extended-range display layer, respond to available headroom and handle SDR fallback. The library contains no game resources, renderer hooks, settings UI or ray tracer.

## Run the synthetic test

On an Apple silicon Mac with Xcode, both SDKs and the Metal toolchain installed, run from this directory.

```sh
./check.sh
```

The script builds temporary macOS and iPhoneOS Metal libraries, then runs `sky.mm` on the Mac GPU with Metal validation enabled. It checks uniform sky brightness, letterboxing, the HUD boundary and synthetic reflection and shadow inputs at three output sizes. It measures the render target before display mapping. It does not test a physical iPhone, measure panel brightness or exercise the optional capture and diagnostic kernels.

## Use the library

Compile `hdr.metal` with Metal 3.1 for the intended SDK. It includes the adjacent header and snippets. Keep `sky.mm` in a separate test executable because it defines its own entry point. Its `simulate` function shows the full sequence of encoder calls.

1. Dispatch `fh2high` on a 1280 × 720 grid. The input size and orientation are fixed. Use the following texture bindings.

   | Slot | Texture | Format and coordinates |
   | --- | --- | --- |
   | 0 | Exposed scene plus bloom | RGBA16Float, linear RGB normalized by filmic white, rotated 180°. Use alpha 1 for valid samples and 0 for missing samples. |
   | 1 | Writable gain map | R16Float, upright. Provide shader read and write usage. |
   | 2 | Graded color | BGRA8Unorm with sRGB-encoded values, upright. The shader decodes sRGB explicitly. |

2. Draw a four-vertex triangle strip into an RGBA16Float target in extended linear sRGB. Use `fh2vert` with a `float4` in vertex buffer 0 containing the top-left clip position and signed extent. Full screen is `{-1, 1, 2, -2}`. Clear any letterbox bars to black.
3. For `fh2present`, bind the graded color at fragment texture 0 and the gain map at 1. Bind the 16-byte `FH2Calibration` from `range.h` at fragment buffer 0. The reference value is `{1.f, FH2_MASTER_HEADROOM, 0.f, 0.f}`. White and peak are linear multiples of reference white, shadows are in stops and the final field is reserved. The 1000/203 ratio is an authoring target. Choose output levels appropriate for the display.
4. Optionally select `fh2presentRT` with the same bindings plus an externally produced, 180°-rotated light texture at fragment slot 2. The test uses 320 × 180 RGBA16Float. RGB stores additive linear reflected light and alpha stores shadow strength from 0 to 1. A miss supplies four zeros.

## Optional kernels

- `fh2calibration` reads graded color and gain at texture slots 0 and 1. `fh2livecalibration` reads the rotated linear scene at texture slot 0. Each dispatch uses 640 × 360 threads and writes that many uncalibrated `half4` values to buffer 0, retaining bright sources in each 2 × 2 block.
- `fh2measure` samples the 720p grid at 320 × 180. Bind graded color, gain and linear scene to textures 0–2, nine zeroed 32-bit unsigned counters to buffer 0 and calibration to buffer 1. The counters track above-white source luma, output peak and luma counts, maximum output × 1000, eligible samples, new highlights relative to the direct curve, samples at or below white, saturated highlights and maximum source × 1000.

Original module for the Duo fork, 2026-12-13. Licensed under [GPL-3.0-only](../../third-party/FH2-Recompiled-LICENSE).
