# Depth-based reflections and shadows

This standalone Metal pass builds a triangle mesh from a single camera depth image. It traces reflections for selected surfaces and optionally tests whether geometry blocks a directional light. Only geometry visible in the depth image can reflect or cast shadows. Hidden and offscreen objects are absent. The coarse mesh can miss thin details and deliberately skips discontinuities.

## Run the checks

On an Apple silicon Mac with Xcode, the Metal toolchain and the iPhoneOS and macOS 26 SDKs, run `./check.sh` here. It builds both Metal libraries and Objective-C++ encoders in a temporary directory, tests the cadence helper and runs synthetic scenes on the Mac with Metal validation. The GPU tests skip devices without both Apple GPU family 9 support and Metal ray tracing. The tests require no game files.

## Integrate the pass

1. Compile `rays.metal` with Metal 3.1 and `-fno-fast-math` for depth validity checks. Compile `FH2LiveRays.mm` as Objective-C++ with ARC and C++20. Link Foundation and Metal. Supply the compiled library to `initWithDevice:library:` on the same device. Create one instance per serial command queue. See [test.mm](test.mm) for encoder calls.
2. Supply synchronized, shader-readable textures with matching orientation. Use 1280 × 720 R32Float depth (zero for sky), 1280 × 720 RGBA16Float linear color (alpha 1 for valid samples) and a 320 × 180 R8Unorm receiver mask. The mask bytes are 0 for no reflection, 64 for mixed materials, 128 for glass and 255 for paint. Shadows are independent of the mask. The [camera fields](FH2LiveRays.h) support reversed device depth or axial distance in meters.
3. Encode after writing the inputs. Omit the pass if initialization or encoding fails. The caller commits the command buffer. Consume or copy `indirect` before the next encode. This 320 × 180 RGBA16Float texture stores additive linear reflected light in RGB and independent shadow occlusion in alpha. When using the [HDR example](../hdr/README.md), align the inputs with its rotated linear scene and bind `indirect` at fragment texture 2 for `fh2presentRT`.
4. Optionally use [cadence.h](cadence.h) to target 15 traces per second. With monotonic time in seconds, trace if `!clock.continuous(t) || clock.due(t)`. Call `clock.submit(t, fresh)` after successful tracing or reuse, where `fresh` means the frame was traced. Reset the clock on camera cuts and scene changes.

The host must provide camera parameters, input textures, material classification, reprojection for history reuse and final composition. This example does not enable the feature in the app or measure phone performance.

Original module for the Duo fork, 2026-12-13. Licensed under [GPL-3.0-only](../../third-party/FH2-Recompiled-LICENSE).
