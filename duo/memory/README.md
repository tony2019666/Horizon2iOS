# Optional iPhone memory reserve

Apply this patch to a dedicated [ReXGlue v0.13.1](https://github.com/rexglue/rexglue-sdk/tree/v0.13.1) checkout used for this app. It changes how the runtime budgets guest allocations for iOS devices. A shared runtime would apply this behavior to other games too.

## Enable

Run these commands from the app repository root **after the normal runtime patches in build step 2 and before configuring CMake**.

```sh
patch="$PWD/duo/memory/rexglue-0.13.1-reserve.patch"
git -C local/rexglue-source apply --check "$patch" &&
  git -C local/rexglue-source apply "$patch"
```

Continue the normal iOS runtime and app build. For an existing configured checkout, rebuild the runtime with `cmake --build local/rexglue-source/out/build/ios-arm64 --target rexkernel` and repackage the app with that library.

Leave `runtime.title_memory_mb` unset. An explicit setting takes precedence, even if it is 480. The ordinary setting still accepts a maximum of 512 MiB. Do not pass 640 on the command line.

At launch, the runtime checks the process memory headroom after mapping the title image. With at least 1536 MiB available it raises the aggregate title commitment limit from 480 to 640 MiB for that session. With less headroom or an unavailable estimate it retains 480 MiB. The decision is made once per load. The extra 160 MiB is available on demand. No allocation is made for it at startup.

The physical address map stays at 512 MiB. The game continues to see the normal available-page count, which bottoms out at zero as usage reaches 480 MiB. This reserve can help with transient virtual commitments. It cannot fix an allocation leak, physical heap fragmentation, thermal throttling or an iOS process termination. The iOS Simulator, Mac Catalyst, macOS and tool runtimes keep their original budgets.

## Verify

Run the policy test on the Mac after applying the patch.

```sh
xcrun --sdk macosx clang++ -std=c++20 -Wall -Wextra -Werror \
  -Ilocal/rexglue-source/src duo/memory/check.cpp -o local/check-reserve &&
  local/check-reserve
```

The test checks the exact threshold, explicit overrides and page reports through the first page beyond 640 MiB. It does not allocate guest memory. For a device check, look for `Duo reserve initial=` at launch. Verify the effective and physical sizes. Drive and switch events for at least 20 minutes. During gameplay, `Duo title memory` reports samples about every ten seconds and when sampled peaks cross 16 MiB boundaries from 464 MiB onward. The peak covers presented frames and can miss brief allocations. Failed commits include the charged pages, newly requested pages, effective cap and heap base. Each page is 4 KiB.

To revert, run `git -C local/rexglue-source apply -R "$PWD/duo/memory/rexglue-0.13.1-reserve.patch"` and rebuild the runtime and app.

## License

This optional patch and its test use the [BSD 3-Clause license](LICENSE). Portions are derived from ReXGlue and Xenia. Retain their copyright notices and license terms in source and binary distributions. This notice covers the memory patch and its test only.
