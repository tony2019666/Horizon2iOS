// SPDX-License-Identifier: GPL-3.0-only
// Added portable motor response tests, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
//
// Run in this directory with a C++17 or newer compiler.
// c++ -std=c++17 -O2 test.cpp -o /tmp/fh2-motors && /tmp/fh2-motors

#include "Motors.h"
#include <cstdio>
#include <cstdlib>

using namespace fh2rumble;

static void check(bool result, int line) {
    if (result) return;
    std::fprintf(stderr, "Motor response test failed at line %d\n", line);
    std::exit(EXIT_FAILURE);
}
#define CHECK(condition) check((condition), __LINE__)

static void response() {
    static_assert(route(true, true, true, false, 0, false) == Normal);
    static_assert(route(true, true, true, false, 1, false) == Reduced);
    static_assert(route(true, true, true, false, 0, true) == Reduced);
    static_assert(route(true, true, true, false, 2, false) == Silent);
    static_assert(route(true, true, true, false, 3, false) == Silent);
    static_assert(route(true, false, true, false, 0, false) == Silent);
    static_assert(route(true, true, false, false, 0, false) == Silent);
    static_assert(route(true, true, true, true, 0, false) == Silent);
    static_assert(route(false, true, true, false, 0, false) == Silent);
    static_assert(mix(0, Normal).intensity == 0.f && mix(1u, Silent).intensity == 0.f);
    static_assert(mix(~0u, Normal).sharpness == 0.f && mix(~0u, Normal).intensity == 1.f);
    static_assert(mix(~0u, Reduced).intensity == .7f);
    static_assert(mix(343u << 16, Normal).intensity > .019f);
    static_assert(mix(343u << 16, Normal).intensity < .020f);

    float prior = 0.f;
    for (uint32_t i = 1; i <= 65535; ++i) {
        const auto bass = mix(i, Normal);
        const auto treble = mix(i << 16, Normal);
        CHECK(bass.intensity == treble.intensity && bass.intensity <= 1.f);
        CHECK(bass.sharpness < 0.f && treble.sharpness == -bass.sharpness);
        CHECK(bass.intensity > prior && bass.intensity >= float(i) / 65535.f);
        if (i >= 16384) CHECK(bass.intensity == float(i) / 65535.f);
        prior = bass.intensity;
    }
}

static void edges() {
    static_assert(attack(~0u, ~0u) == 0 && attack(~0u, 0) == 0 && attack(0, 343u << 16) == 0);
    static_assert(attack(0, 1300u << 16) == 1 && attack(0, 2600u) == 1);
    static_assert(attack(0, 8000u) == 2 && attack(0, 65535u) == 3);
    static_assert(attack(0xfffe, 0xfffe | (5000u << 16)) == 2);

    Mailbox m;
    CHECK(!m.request(65535, 0));  // No virtual controller attached.
    m.attached = true;
    m.select(Normal);
    CHECK(m.request(14000u << 16, 100));
    CHECK(!m.request(500u << 16, 101));
    const auto edge = m.take(102);
    CHECK(edge.pair == (500u << 16) && edge.hit.level == 3);  // Peak survives coalescing.
    CHECK(!m.request(500u << 16, 2000000102) && !m.take(2000000102).hit.level);
    CHECK(m.select(Reduced) && !m.take(2000000110).hit.level);
    CHECK(m.request(65535, 2000000200));
    m.stop();
    CHECK(!m.take(2000000201).hit.level);
    CHECK(m.request(65535u << 16, 2000000300));
    CHECK(!m.take(2000000300 + Hit::lifetime).hit.level);
    CHECK(m.request(65535, 3000000000));
    m.select(Silent);
    m.select(Normal);
    CHECK(!m.take(3000000010).hit.level && !m.request(65535, 3000000020));

    Limiter l;
    CHECK(l.accept({3, 100}, Normal, 100));
    CHECK(!l.accept({1, 110}, Normal, 110));
    CHECK(!l.accept({1, 120000099}, Normal, 120000099));
    CHECK(l.accept({1, 120000100}, Reduced, 120000100));
    CHECK(!l.accept({2, 320000099}, Reduced, 320000099));
    CHECK(l.accept({3, 320000100}, Reduced, 320000100));
    CHECK(!l.accept({2, 820000000}, Silent, 820000000));
    CHECK(!l.accept({2, 820000000}, Normal, 920000000));
}

static void watchdog() {
    Mailbox m;
    m.attached = true;
    m.select(Normal);
    CHECK(m.request(1, 0));
    for (unsigned i = 1; i <= 5000; ++i) CHECK(!m.request(i, i));
    CHECK(m.queued && m.take(5000).pair == 5000);
    const uint64_t resend = 2000005000;
    CHECK(!m.request(5000, resend));
    CHECK(m.take(resend + timeoutNs - 1).pair == 5000);
    CHECK(!m.take(resend + timeoutNs).pair);
    CHECK(!m.request(5000, resend + timeoutNs + 1));  // Ignore stale SDL resend.
    CHECK(m.request(6000, resend + timeoutNs + 2));
    m.request(0, resend + timeoutNs + 3);
    const auto stopped = m.take(resend + timeoutNs + 4);
    CHECK(!stopped.pair && !stopped.hit.level);
}

int main() {
    response();
    edges();
    watchdog();
    std::puts("PASS motor response, thermal routing, attack detection, coalescing, rate limits and watchdog");
}
