// SPDX-License-Identifier: GPL-3.0-only
// Standalone MetalFX interpolation demo, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#pragma once
#ifdef __cplusplus
extern "C" {
#else
#include <stdbool.h>
#endif
// Create on a worker. One serial producer and one ordered command queue
// per context. Keep it alive until all submitted buffers retire.
void* Fh2CreateInterpolator(void* device);
void Fh2DestroyInterpolator(void* ctx);
// Encode only. Commit in order even on a null (priming) result. Pass reset
// on the first frame after a gap or camera cut. seconds is real frame delta.
// Returns a borrowed RGBA16Float midpoint in guest display orientation.
// Copy or sample on this same command buffer before the next call.
// No output for the first three inputs following a reset, or for bad inputs.
void* Fh2Interpolate(void* ctx, void* cb, void* guestColor, void* depth,
                     void* motion, void* confidence, const float* clip16,
                     float seconds, bool reset);
#ifdef __cplusplus
}
#endif
