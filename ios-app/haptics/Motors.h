// SPDX-License-Identifier: GPL-3.0-only
// Added layered phone vibration, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#pragma once
#include <algorithm>
#include <cstdint>

namespace fh2rumble {
enum Mode : uint32_t { Silent, Reduced, Normal };

constexpr Mode route(bool hardware, bool enabled, bool active, bool controller,
                     int thermal, bool lowPower) {
    return (!hardware || !enabled || !active || controller || thermal >= 2)
          ? Silent : (thermal == 1 || lowPower) ? Reduced : Normal;
}

struct Feel {
    float intensity{}, sharpness{};
};
// Raise small signals continuously without a minimum vibration. Join the
// unmodified curve at 25%, leaving strong collision signals untouched.
constexpr float road(float t) {
    return t < .25f ? t / (.25f + 3.f*t) : t;
}

// One phone actuator. Map the stronger motor to overall force, and the
// balance of bass and treble motors to sharpness. No speed, collision, touch
// or other substitute signals. The player has an absolute 0.80 intensity cap.
constexpr Feel mix(uint32_t pair, Mode mode) {
    if (!pair || mode == Silent) return {};
    const float low = float(pair & 65535u) / 65535.f;
    const float high = float(pair >> 16) / 65535.f;
    return { road(std::max(low, high)) * (mode == Reduced ? .70f : 1.f),
             .43f * (high-low) / (high+low) };
}

// Detect attacks on each original 16-bit channel before coalescing. A
// held motor, a release and a small noisy change never cause a new hit.
// Emphasize the treble motor. Require a larger jump for the bass motor.
constexpr unsigned attack(uint32_t from, uint32_t to) {
    const int bass = int(to & 65535u) - int(from & 65535u);
    const int treble = int(to >> 16) - int(from >> 16);
    const int rise = std::max(treble,bass/2);
    return rise >= 10000 ? 3 : rise >= 4000 ? 2 : rise >= 1300 ? 1 : 0;
}

struct Hit {
    unsigned level{};
    uint64_t at{};
    static constexpr uint64_t lifetime=90000000ull;
    bool fresh(uint64_t now) const {return level && now-at<lifetime;}
    void add(unsigned rise,uint64_t now) {
        if(rise && (!fresh(now) || rise>=level))*this={rise,now};
    }
};
struct Limiter {
    uint64_t next{};
    bool accept(Hit h,Mode m,uint64_t now) {
        if(m==Silent || !h.fresh(now) || now<next)return false;
        next=now+(m==Reduced ? 200000000ull : 120000000ull);
        return true;
    }
};

// SDL resends its last non-zero motor pair every 2 seconds. Never let a
// resend restore rumble from before a background, detach or controller swap.
constexpr uint64_t timeoutNs = 2400000000ULL;
struct Message {
    uint32_t pair{};
    Mode mode{};
    uint64_t until{};
    Hit hit{};
};
struct Mailbox {
    Message msg;
    bool attached{};
    uint32_t last{};
    bool queued{};
    bool refresh() {
        if (queued) return false;
        queued=true;
        return true;
    }
    bool stop() {
        msg.pair=0;
        msg.hit={};
        return refresh();
    }
    bool select(Mode m) {
        if (m==msg.mode) return false;
        msg.mode=m;
        if (m==Silent) return stop();
        return msg.pair && refresh();
    }
    bool request(uint32_t pair,uint64_t now) {
        if (!attached) return false;
        const auto before=last;
        bool changed=before!=pair;
        last=pair;
        if (msg.mode==Silent || (!msg.pair && !changed)) return false;
        if (!pair) return stop();
        if(changed)msg.hit.add(attack(before,pair),now);
        msg.until=now+timeoutNs;
        msg.pair=pair;
        return changed && refresh();
    }
    Message take(uint64_t now) {
        queued=false;
        if (now>=msg.until) msg.pair=0;
        Message out=msg;
        msg.hit={};
        if(!out.pair || !out.hit.fresh(now))out.hit={};
        return out;
    }
};
}
