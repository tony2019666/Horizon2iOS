// SPDX-License-Identifier: GPL-3.0-only
// Added ARM64 copy helpers, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#include "fh2_pch.h"
#include <arm_neon.h>
namespace fh2copy {
constexpr bool VirtualRAM(u32 address, u32 length) {
  // GuestAddressSpace::MapViews. Only ordinary virtual RAM. Reject GPU
  // writeback, XEX aliases, MMIO, physical views and cross-view ranges.
  const u32 max = address < 0x40000000u ? 0x40000000u : 0x7F000000u;
  return address >= 0x10000u && address < max && length <= max-address;
}
constexpr bool CanAccelerate(u32 dst, u32 src, u32 length, u32 stack) {
  if (length < 16 || !VirtualRAM(dst,length) || !VirtualRAM(src,length) || stack < 8)
    return false;
  if (dst < src + length && src < dst + length) return false;
  return (stack <= dst || stack-8 >= dst+length) && (stack <= src || stack-8 >= src+length);
}
// Copy exactly n bytes. The six small loops that use this strip the
// last unit (1, 4 or 8 bytes) for the original update-form load and store.
// Its final load sets r6 or r7, including the correct guest byte order.
template<unsigned Unit>
__attribute__((always_inline)) inline void CopyPrefix(u8* __restrict dst, const u8* __restrict src, u32 n) {
  if (n & 64) { vst1q_u8_x4(dst, vld1q_u8_x4(src)); dst += 64; src += 64; }
  if (n & 32) { vst1q_u8_x2(dst, vld1q_u8_x2(src)); dst += 32; src += 32; }
  if (n & 16) { vst1q_u8(dst, vld1q_u8(src)); dst += 16; src += 16; }
  if (n & 8) { vst1_u8(dst, vld1_u8(src)); dst += 8; src += 8; }
  if constexpr (Unit <= 4) {
    if (n & 4) { __builtin_memcpy(dst,src,4); dst += 4; src += 4; }
  }
  if constexpr (Unit == 1) {
    if (n & 2) { __builtin_memcpy(dst,src,2); dst += 2; src += 2; }
    if (n & 1) { *dst = *src; }
  }
}
// bytes is a positive multiple of 128. Return the last vector instead of
// rereading guest memory to recover the observable register values.
__attribute__((always_inline)) inline uint8x16_t CopyBlocks(u8* __restrict dst, const u8* __restrict src, u32 bytes) {
  uint8x16_t last;
  do {
    const auto a = vld1q_u8_x4(src);
    const auto b = vld1q_u8_x4(src + 64);
    vst1q_u8_x4(dst, a);
    vst1q_u8_x4(dst + 64, b);
    last = b.val[3];
    dst += 128; src += 128; bytes -= 128;
  } while (bytes);
  return last;
}
} // namespace fh2copy
