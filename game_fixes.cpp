// SPDX-License-Identifier: GPL-3.0-only
// Modified 2026-12-13. Validate vertex adjacency and compare finite closest points.
// See third-party/FH2-Recompiled-LICENSE.
// Guards on three game functions, carried over from FH2 Recompiled (app/src/fh2_correcoes.cpp).
// Each keeps the game's own behaviour and adds a check the console never needed.

#include <atomic>
#include <bit>
#include <cmath>
#include <limits>
#include <cstdint>
#include <cstring>

#include <rex/logging/log_category.h>
#include <rex/memory/mapped_ptr.h>
#include <rex/ppc/hook.h>
#include <rex/ppc/recompiled_code.h>

namespace {

// Reject page zero and arithmetic wrap before examining a guest record.
// GuestPtr also accounts for the physical-view offset on Apple silicon.
bool PlausibleRange(uint32_t p, uint32_t bytes) {
  return p >= 0x10000 && bytes && p <= UINT32_MAX - (bytes - 1);
}

uint8_t LoadByte(uint8_t* base, uint32_t address) {
  return *rex::memory::GuestPtr(base, address);
}

uint32_t LoadWord(uint8_t* base, uint32_t address) {
  uint32_t value;
  std::memcpy(&value, rex::memory::GuestPtr(base, address), sizeof(value));
  return __builtin_bswap32(value);
}

void ClearWord(uint8_t* base, uint32_t address) {
  std::memset(rex::memory::GuestPtr(base, address), 0, sizeof(uint32_t));
}

// True for the first few calls, so a guard that keeps firing does not fill the log.
bool FirstFew(std::atomic<int>& count) {
  return count.fetch_add(1, std::memory_order_relaxed) < 4;
}

// Keep diagnostics sparse even if a single bad contact persists every tick.
bool ReportSample(unsigned n) {
  return n <= 4 || (n & (n - 1)) == 0;
}

}  // namespace

// Destroys an object through its virtual destructor without checking for null. Its caller
// sub_831F9210 takes the object from this+0x98, which the creator sub_831F9268 leaves null when
// the slot pool is empty. Destroying nothing does nothing, as with delete of a null pointer.
REX_EXTERN(__imp__sub_83201D50);
REX_HOOK_RAW(sub_83201D50) {
  if (ctx.r3.u32 == 0) {
    static std::atomic<int> reported{0};
    if (FirstFew(reported)) {
      REXLOG_WARN("sub_83201D50 called with a null object from {:08X}; skipped", ctx.lr);
    }
    return;
  }
  __imp__sub_83201D50(ctx, base);
}

// The hull loader relocates the adjacency table at +84 once per vertex (+96).
// The count at +98 belongs to a separate table of faces at +92.
// v2 holds the contact point in hull coordinates. Guest XYZ are lanes 3,2,1.
REX_EXTERN(__imp__sub_82EC93F8);
REX_HOOK_RAW(sub_82EC93F8) {
  const uint32_t hull = ctx.r3.u32;
  const uint32_t feature = ctx.r4.u32 & 0xFF;
  // Never follow a null or wrapped guest range. The four callers use a
  // dedicated 544-byte stack temporary for each candidate hull.
  if (!PlausibleRange(ctx.r5.u32, 544)) return;
  const uint32_t count = PlausibleRange(hull, 97) ? LoadByte(base, hull + 96) : 0;
  const auto emptyContact = [&] {
    // A point uses (kind=0, count=1). The callers explicitly recognize (0,0).
    ClearWord(base, ctx.r5.u32 + 528);
    ClearWord(base, ctx.r5.u32 + 532);
    static std::atomic<unsigned> empty[3]{};
    const unsigned group = ctx.lr == 0x82EA669C ? 0 : ctx.lr == 0x82ED0388 ? 1 : 2;
    const unsigned n = 1 + empty[group].fetch_add(1, std::memory_order_relaxed);
    if (ReportSample(n)) {
      const bool finite = std::isfinite(ctx.v2.f32[3]) && std::isfinite(ctx.v2.f32[2]) &&
                          std::isfinite(ctx.v2.f32[1]);
      REXLOG_WARN("FH2 empty contact #{} at {:08X} feature={} vertices={} finite={}",
                  n, ctx.lr, feature, count, finite);
    }
  };
  if (!count) return emptyContact();
  const uint32_t records = LoadWord(base, hull + 84);
  const uint32_t vertices = LoadWord(base, hull + 80);
  if (!PlausibleRange(records, count * 12) || !PlausibleRange(vertices, count * 16))
    return emptyContact();
  const auto usable = [&](uint32_t i) {
    if (i >= count) return false;
    const uint32_t record = records + i * 12;
    const uint32_t edges = LoadByte(base, record + 8);
    const uint32_t faces = LoadByte(base, record + 9);
    return (!edges || PlausibleRange(LoadWord(base, record), edges)) &&
           (!faces || PlausibleRange(LoadWord(base, record + 4), faces));
  };
  // Never look up the adjacency record of an out-of-bounds feature (often 0xff).
  if (!usable(feature)) {
    uint32_t best = count;
    double minDist = std::numeric_limits<double>::infinity();
    for (uint32_t i = 0; i < count; ++i) {
      if (!usable(i)) continue;
      double dist = 0;
      for (uint32_t axis = 0; axis < 3; ++axis) {
        const uint32_t word = LoadWord(base, vertices + 16 * i + axis * 4);
        const double delta = double(std::bit_cast<float>(word)) - ctx.v2.f32[3 - axis];
        dist += delta * delta;
      }
      if (dist < minDist) {
        minDist = dist;
        best = i;
      }
    }
    static std::atomic<int> reported{0};
    if (best == count) return emptyContact();
    if (FirstFew(reported)) {
      REXLOG_INFO("FH2 contact at {:08X}, invalid feature {}, {} vertices, nearest {}",
                  ctx.lr, feature, count, best);
    }
    ctx.r4.u64 = best;
  }
  __imp__sub_82EC93F8(ctx, base);
}

// GJK test between two convex shapes: r3 says whether they intersect, and the closest points go to
// r4 and r5. When it answers "apart" with identical points, its caller normalises a zero vector
// and a NaN normal reaches the contact. Shapes at distance zero touch, so answer "intersect".
REX_EXTERN(__imp__sub_82ECEB88);
REX_HOOK_RAW(sub_82ECEB88) {
  const uint32_t a = ctx.r4.u32, b = ctx.r5.u32;
  __imp__sub_82ECEB88(ctx, base);
  if ((ctx.r3.u32 & 0xFF) != 0 || !PlausibleRange(a, 12) || !PlausibleRange(b, 12)) return;
  // Numerical equality also catches +0 and -0, whose difference is still zero.
  // Ignore the feature index in the fourth lane.
  for (unsigned offset = 0; offset < 12; offset += 4) {
    const auto p = std::bit_cast<float>(LoadWord(base, a + offset));
    const auto q = std::bit_cast<float>(LoadWord(base, b + offset));
    if (p != q || !std::isfinite(p)) return;
  }
  static std::atomic<unsigned> coincident[3]{};
  const unsigned group = ctx.lr == 0x82EA64C8 ? 0 : ctx.lr == 0x82ECFA90 ? 1 : 2;
  const unsigned n = 1 + coincident[group].fetch_add(1, std::memory_order_relaxed);
  if (ReportSample(n)) {
    REXLOG_WARN("FH2 coincident contact #{} from {:08X}", n, ctx.lr);
  }
  ctx.r3.u64 = 1;
}
