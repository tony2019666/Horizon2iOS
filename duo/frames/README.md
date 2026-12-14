<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Added 2026-12-13. See third-party/FH2-Recompiled-LICENSE. -->
# Standalone MetalFX frame interpolation

This experiment generates a 1280 × 720 midpoint between two synthetic frames.
The app build does not enable it. The example omits game frame capture, motion
extraction, display scheduling and dynamic resolution. Its GPU timings include
readback and cannot predict gameplay frame rate or power use.

Run from the repository root on an Apple silicon Mac with macOS 26 or newer,
a GPU that supports MetalFX frame interpolation, Xcode 26 or newer with the
iOS SDK and Metal toolchain, and Python 3.

```sh
./duo/frames/check.sh
```

The script compiles the shader and encoder separately for iOS and macOS.
It embeds each target's compiled Metal library using a temporary include.
All build outputs stay in a temporary directory and are removed on exit.
Only the Mac executes the check, with Metal API validation enabled. Exit 77
means the default GPU lacks the required capability. No game files, display
capture or connected phone are needed.

The test draws a textured moving red rectangle and a fixed green panel in
memory. It supplies synthetic reversed depth, motion and confidence maps.
For RGB10A2, RGBA8 and BGRA8 it checks three warm-up frames and four
interpolated frames per format. The measured rectangle center must fall
within two pixels of the expected halfway point. Additional checks cover
rotated geometry, unreliable motion, stationary overlays, invalid camera
input, a second command queue and recovery after a frame gap.

## Encoder contract

Use one serial producer and one ordered Metal command queue per context.
Pass display-oriented color, 180-degree-rotated R32Float reversed depth,
RG16Float pixel motion and R8Unorm confidence. The shader rotates geometry
back and negates the motion vectors. The projection array uses focal scales
at indices 0 and 5 and the coefficients of Q + B/z at indices 8 and 9.

Commit each encoded buffer in order even during warm-up. The returned
RGBA16Float texture is borrowed and reused. Consume or copy it on the same
command buffer before encoding another frame. Reset on camera cuts and
wait for outstanding work before destroying the context. The test includes
the implementation directly to inspect its intermediate textures.
