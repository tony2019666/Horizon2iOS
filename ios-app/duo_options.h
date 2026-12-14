// SPDX-License-Identifier: GPL-3.0-only
// Added 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
#pragma once

#import <Foundation/Foundation.h>

#include <cstdlib>
#include <string>

namespace duo {
inline NSString* const kScale = @"Duo.ScreenUpscaling";
inline NSString* const kHideHUD = @"Duo.HidePerformance";
inline bool scalingEnabled() {
  return [NSUserDefaults.standardUserDefaults boolForKey:kScale];
}

// The renderer reads its options once when the graphics module starts.
// Keep existing launch overrides. The host adds its shader preference in main.
inline std::string scaleOptions(bool enabled, const char* supplied) {
  std::string options = supplied ? supplied : "";
  if (enabled) {
    for (const auto* key : {"metal_presenter_use_backing_scale", "metal_presenter_use_metalfx"}) {
      const std::string prefix = std::string("--") + key + "=";
      if (options.find(prefix) == std::string::npos) {
        if (!options.empty()) options += ' ';
        options += prefix + "true";
      }
    }
  }
  return options;
}
}  // namespace duo
