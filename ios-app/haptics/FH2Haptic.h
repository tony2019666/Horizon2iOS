// SPDX-License-Identifier: GPL-3.0-only
// Added layered phone vibration, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#pragma once
#include <SDL3/SDL_joystick.h>

// Only the phone's virtual pad uses these callbacks. SDL routes requests for
// real controllers through their original drivers, including zero/stop.
extern "C" {
bool Fh2HapticAvailable();
bool Fh2HapticEnabled();
void Fh2HapticSetEnabled(bool);
void Fh2HapticStop();
void Fh2HapticPrepare();
bool SDLCALL Fh2HapticRumble(void *, Uint16 low, Uint16 high);
void SDLCALL Fh2HapticCleanup(void *);
}

static inline void Fh2HapticAttach(SDL_VirtualJoystickDesc *d) {
    Fh2HapticPrepare();
    d->Rumble = Fh2HapticRumble;
    d->Cleanup = Fh2HapticCleanup;
}
