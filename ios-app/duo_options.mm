// SPDX-License-Identifier: GPL-3.0-only
// Added 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
#include "duo_options.h"

__attribute__((constructor)) static void PrepareDuoOutput() {
  @autoreleasepool {
    if (!duo::scalingEnabled()) return;
    const auto options = duo::scaleOptions(true, std::getenv("REX_METAL_OPTIONS"));
    if (setenv("REX_METAL_OPTIONS", options.c_str(), 1) != 0) {
      NSLog(@"Could not request MetalFX upscaling.");
    }
  }
}
