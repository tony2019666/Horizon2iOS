// SPDX-License-Identifier: BSD-3-Clause
// Synthetic clock checks for the XeniOS timing patch, 2026-12-13.
#include <atomic>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <thread>

#include "xenia/gpu/fh2_frame_target.h"

static void check(bool condition, int line) {
  if (condition) return;
  std::fprintf(stderr, "Timing check failed at line %d\n", line);
  std::exit(EXIT_FAILURE);
}
#define CHECK(expr) check((expr), __LINE__)

int main() {
  constexpr uint64_t freq = 24000000;
  fh2fps::Worker worker{60};
  uint64_t now = 0, last = 0;
  CHECK(worker.poll(100, last, 60) == 60 && last == 0);

  struct Case {
    unsigned fps, stock, expected;
  };
  constexpr Case cases[] = {
      {30, 60, 60}, {40, 60, 80}, {60, 60, 120}, {30, 60, 60},
      {60, 60, 120}, {40, 60, 80}, {0, 60, 60}, {90, 60, 60},
      {120, 60, 60}, {UINT_MAX, 60, 60}, {0, 50, 50}, {30, 50, 60},
      {40, 50, 80}, {0, 50, 50}, {0, 60, 60}};
  unsigned previous = 60;
  for (const auto [fps, stock, expected] : cases) {
    Fh2SetFrameTarget(fps);
    const auto sentinel = last;
    if (expected != previous) now += freq / previous - 1;
    CHECK(worker.poll(now, last, stock) == expected);
    CHECK(last == (expected != previous ? now : sentinel));
    CHECK(now == last);
    unsigned vblanks = 0;
    const auto start = now;
    for (uint64_t step = 1; step <= 240 * 12; ++step) {
      now = start + step * freq / 240;
      if (step % 5 == 0) Fh2SetFrameTarget(fps);
      const auto period = freq / worker.poll(now, last, stock);
      if (now - last >= period) {
        last += period;
        ++vblanks;
      }
      CHECK(now - last < period);
    }
    CHECK(vblanks == expected * 12);
    previous = expected;
  }
  std::puts("PASS 12-second cadence, repeated requests, rate switches and stock fallback");

  std::atomic<bool> start{false};
  std::thread ui([&] {
    while (!start.load()) std::this_thread::yield();
    for (unsigned i = 0; i < 100000; ++i)
      Fh2SetFrameTarget(i % 3 == 0 ? 30 : i % 3 == 1 ? 60 : 40);
    Fh2SetFrameTarget(40);
  });
  start.store(true);
  for (unsigned i = 0; i < 100000; ++i) {
    const unsigned before = worker.active_hz;
    const auto sentinel = last;
    const auto hz = worker.poll(++now, last, 60);
    CHECK(hz == 60 || hz == 80 || hz == 120);
    CHECK(last == (hz != before ? now : sentinel));
  }
  ui.join();
  CHECK(worker.poll(++now, last, 60) == 80);
  std::puts("PASS concurrent requests and final target");
}
