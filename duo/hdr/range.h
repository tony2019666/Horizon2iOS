// SPDX-License-Identifier: GPL-3.0-only
// Original HDR module for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#pragma once
// Authoring reference. Core Animation maps the linear FP16 signal to
// the current panel. This is not a request to change system brightness.
#define FH2_MASTER_HEADROOM (1000.0f / 203.0f)
#define FH2_REFERENCE_WHITE 203.f
// Linear levels in units of SDR reference white, followed by stops.
// Explicitly padded to 16 bytes for Metal's constant argument buffer.
struct FH2Calibration {
    float white, peak, shadows, reserved;
};
