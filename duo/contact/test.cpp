// SPDX-License-Identifier: GPL-3.0-only
// Added 2026-12-13. Synthetic tests for the shared contact hooks.
// See third-party/FH2-Recompiled-LICENSE.
#include <bit>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <vector>
#include <rex/logging/log_category.h>
#include <rex/ppc/hook.h>

// Keep the real SDK context, endianness and hook implementations. No title is linked.
#undef REXLOG_WARN
#undef REXLOG_INFO
template <typename... Args> void DiscardLog(Args&&...) {}
#define REXLOG_WARN(...) DiscardLog(__VA_ARGS__)
#define REXLOG_INFO(...) DiscardLog(__VA_ARGS__)
#include "../../game_fixes.cpp"

#define CHECK(expr) do { if (!(expr)) { \
  std::fprintf(stderr, "Failed at line %d: %s\n", __LINE__, #expr); \
  std::exit(EXIT_FAILURE); } } while (false)

static int observed;
static unsigned forwarded;
static uint32_t gjkResult;
REX_EXTERN(__imp__sub_83201D50) { ++forwarded; }
REX_EXTERN(__imp__sub_82ECEB88) { ctx.r3.u64 = gjkResult; }
REX_EXTERN(__imp__sub_82EC93F8) { observed = int(ctx.r4.u32); }

int main() {
  // The last record ends at the end of the buffer. With ASan an unchecked
  // lookup for feature 24 or 255 fails immediately.
  constexpr uint32_t hull = 0x11000, verts = 0x13000, out = 0x17000;
  constexpr uint32_t end = 0x20000, count = 24, records = end - 12 * count;
  std::vector<uint8_t> memory(end);
  auto* base = memory.data();
  PPCContext ctx{};
  auto store = [&](uint32_t offset, uint32_t word) {
    word = __builtin_bswap32(word);
    std::memcpy(memory.data() + offset, &word, sizeof(word));
  };
  sub_83201D50(ctx, base);
  CHECK(!forwarded);
  ctx.r3.u64 = hull;
  sub_83201D50(ctx, base);
  CHECK(forwarded == 1);
  ctx.r5.u64 = out;
  store(hull + 80, verts);
  store(hull + 84, records);
  base[hull + 96] = count;
  base[hull + 98] = 14;
  auto setpoint = [&](int i) {
    ctx.v2.f32[3] = i % 4 - 1.5f;
    ctx.v2.f32[2] = i / 4 % 3 - 1.0f;
    ctx.v2.f32[1] = i / 12 - 0.5f;
    ctx.v2.u32[0] = UINT32_MAX;
  };
  auto select = [&](unsigned input, int expected) {
    ctx.r4.u64 = input;
    observed = -1;
    sub_82EC93F8(ctx, base);
    CHECK(observed == expected);
  };
  for (unsigned i = 0; i < count; ++i) {
    setpoint(i);
    for (unsigned axis = 0; axis < 3; ++axis)
      store(verts + 16 * i + 4 * axis, std::bit_cast<uint32_t>(ctx.v2.f32[3 - axis]));
  }
  for (unsigned i = 0; i < count; ++i) {
    const unsigned next = (i + 1) % count;
    setpoint(next);
    select(i, i);
    select(255, next);
    select(count, next);
  }
  setpoint(22);
  for (unsigned i = 0; i < 256; ++i) select(i, i < count ? i : 22);
  std::puts("PASS all 256 feature indices, 24 vertices, 14 faces, nearest XYZ");

  setpoint(19);
  base[records + 12 * 5 + 8] = 1;
  select(5, 19);
  base[records + 12 * 8 + 9] = 1;
  select(8, 19);
  store(records + 12 * 5, UINT32_MAX);
  base[records + 12 * 5 + 8] = 2;
  select(5, 19);
  auto empty = [&] {
    store(out + 528, 5);
    store(out + 532, 123);
    select(255, -1);
    CHECK(LoadWord(base, out + 528) == 0 && LoadWord(base, out + 532) == 0);
  };
  ctx.v2.f32[2] = std::numeric_limits<float>::quiet_NaN();
  empty();
  setpoint(22);
  store(hull + 84, UINT32_MAX - 4);
  empty();
  store(hull + 84, records);
  store(hull + 80, 0);
  empty();
  store(hull + 80, verts);
  base[hull + 96] = 0;
  empty();
  base[hull + 96] = count;
  ctx.r5.u64 = UINT32_MAX - 250;
  select(0, -1);
  ctx.r5.u64 = out;
  for (unsigned i = 0; i < count; ++i) {
    store(records + 12 * i, 0);
    base[records + 12 * i + 8] = 1;
  }
  empty();
  std::puts("PASS invalid adjacency lists, empty hull, wrapped ranges and nonfinite fallback");

  constexpr unsigned a = 0x18000, b = 0x18100;
  ctx.r4.u64 = a;
  ctx.r5.u64 = b;
  auto gjk = [&](uint32_t expected) {
    sub_82ECEB88(ctx, base);
    CHECK(ctx.r3.u32 == expected);
  };
  store(a, std::bit_cast<uint32_t>(-0.0f));
  store(b, std::bit_cast<uint32_t>(0.0f));
  store(a + 12, UINT32_MAX);
  gjk(1);
  store(a + 8, std::bit_cast<uint32_t>(1.0f));
  gjk(0);
  for (float nonfinite : {std::numeric_limits<float>::infinity(),
                          std::numeric_limits<float>::quiet_NaN()}) {
    store(a + 8, std::bit_cast<uint32_t>(nonfinite));
    store(b + 8, std::bit_cast<uint32_t>(nonfinite));
    gjk(0);
  }
  ctx.r4.u64 = UINT32_MAX - 4;
  gjk(0);
  ctx.r4.u64 = 0;
  gjk(0);
  gjkResult = 3;
  gjk(3);
  std::puts("PASS signed zero, nonfinite closest points, invalid addresses and existing hits");
}
