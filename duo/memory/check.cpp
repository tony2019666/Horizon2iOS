// SPDX-License-Identifier: BSD-3-Clause
#include "kernel/duo_reserve.h"
#include <cstdio>
#include <initializer_list>

using namespace rex::kernel::duo;
constexpr auto threshold = 1536ull << 20;
static_assert(BudgetMiB(480, true, 0) == 480);
static_assert(BudgetMiB(480, true, threshold - 1) == 480);
static_assert(BudgetMiB(480, true, threshold) == 640);
static_assert(BudgetMiB(480, false, threshold) == 480);
static_assert(BudgetMiB(512, false, threshold) == 512);
static_assert(BudgetMiB(0, false, threshold) == 0);

int main() {
  // MmQueryStatistics substitutes the normal budget before this calculation
  // when the runtime is explicitly uncapped.
  constexpr unsigned normal = 480 * kPagesPerMiB;
  constexpr unsigned extended = 640 * kPagesPerMiB;
  for (unsigned used = 0; used <= extended + 1; ++used) {
    const auto expected = used < normal ? normal - used : 0;
    if (ReportedFreePages(normal, extended, used) != expected ||
        ReportedFreePages(normal, normal, used) != expected) return 1;
    for (unsigned custom : {256u, 512u * kPagesPerMiB}) {
      const unsigned original = used < custom ? custom - used : 0;
      if (ReportedFreePages(normal, custom, used) != original) return 2;
    }
  }
  std::puts("PASS headroom, explicit settings, normal and extended page accounting");
}
