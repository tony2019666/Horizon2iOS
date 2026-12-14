// SPDX-License-Identifier: GPL-3.0-only
// Original depth-based ray tracing for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#pragma once
#include <cstdint>
namespace fh2rt {
struct Cadence {
    // Permit jitter at a 30 Hz presentation boundary, never enqueue catch-up
    // work after a gap. On faster frame targets alternate 2 and 3-frame gaps.
    static constexpr double period=1./15.;
    double next=0, last=-1, traced=-1;
    unsigned reuse=0;
    bool due(double t) const {
        return last<0 || t<last || t-last>.100 || t+.003>=next || reuse>=10;
    }
    bool continuous(double t) const {
        return last>=0 && t>=last && t-last<.100 && t-traced<.130;
    }
    void submit(double t,bool fresh){
        if(fresh){
            next=last<0||t<last||t-next>.04 ? t+period : next+period;
            if(next<t+.012)next=t+period;
            traced=t;reuse=0;
        } else ++reuse;
        last=t;
    }
};
}
