#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Added ARM64 copy generation, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
"""Build a local ARM64 copy hook from the user's own ReXGlue output.

Run from the repository root after code generation.

    python3 duo/copy/generate.py local/generated/default local/build/bulk_copy.cpp

The output includes a private local fallback. Keep it out of source control.
"""

import argparse
import hashlib
import os
import re
import tempfile
from pathlib import Path

# The offsets below are specific to this exact translation, with line
# endings normalized to LF. Never apply these edits to an unknown version.
SOURCE = "fh2_recomp.138.cpp"
DIGEST = "a433d47df78f1feecb7b547805bf09a446a84012e535327f060c3874ac393f35"
ENTRY = re.compile(r"^DEFINE_REX_FUNC\((sub_[0-9A-Fa-f]+)\) \{", re.MULTILINE)


def load_function(source):
    text = source.read_text(encoding="utf-8")
    matches = []
    for match in ENTRY.finditer(text):
        end = text.find("\n}", match.end())
        if end < 0:
            continue
        body = text[match.start():end + 2]
        if hashlib.sha256(body.encode("utf-8")).hexdigest() == DIGEST:
            matches.append((match.group(1), body.splitlines()))
    if len(matches) != 1:
        raise ValueError("Expected one matching copy function. Check the disc revision "
                         "and ReXGlue version or disable the ARM64 copy option.")
    return matches[0]


def prefix(unit):
    # Leave the last unit for the original loop to preserve the final
    # register state. These prefixes and tails are strictly below 128 bytes.
    return f"""    if (native && ctr.u32 >= {16 // unit}) {{
        const u32 bytes = (ctr.u32 - 1) * {unit};
        fh2copy::CopyPrefix<{unit}>(base + ctx.r3.u32 + {unit}, base + ctx.r4.u32 + {unit}, bytes);
        ctx.r3.u32 += bytes;
        ctx.r4.u32 += bytes;
        ctr.u64 = 1;
    }}"""


def blocks(unit, label):
    # Recover observable outputs from the last NEON vector, respecting the
    # big-endian guest ABI. The existing loop exit handles the remaining state.
    outputs = {
        8: ["ctx.r8.u64 = __builtin_bswap64(vgetq_lane_u64(vreinterpretq_u64_u8(last), 0));"],
        4: ["ctx.r8.u64 = __builtin_bswap32(vgetq_lane_u32(vreinterpretq_u32_u8(last), 2));",
            "ctx.r0.u64 = __builtin_bswap32(vgetq_lane_u32(vreinterpretq_u32_u8(last), 3));"],
        1: ["ctx.r7.u64 = __builtin_bswap32(vgetq_lane_u32(vreinterpretq_u32_u8(last), 3));",
            "ctx.r8.u64 = vgetq_lane_u8(last, 14);",
            "ctx.r9.u64 = vgetq_lane_u8(last, 13);",
            "ctx.r10.u64 = vgetq_lane_u8(last, 12);"],
    }
    width = 64 if unit == 1 else 32
    regs = "\n        ".join(outputs[unit])
    return f"""    if (native) {{
        const u32 bytes = ctr.u32 * 128;
        const auto last = fh2copy::CopyBlocks(base + ctx.r3.u32 + {unit}, base + ctx.r4.u32 + {unit}, bytes);
        ctx.r3.u{width} += bytes;
        ctx.r4.u{width} += bytes;
        {regs}
        ctr.u64 = 1;
        goto finish_{label};
    }}"""


def generate(source):
    name, lines = load_function(source)
    lines[0] = f"REX_RECOMPILED_CODE_SECTION REX_HOOK_RAW({name}) {{"
    # Zero-based insertion offsets in the verified function. Insert before
    # the loop entry label so branches within the fallback never reenter
    # the fast path. All unmodified lines come directly from the local file.
    inserts = {2: "    const bool native = fh2copy::CanAccelerate("
                  "ctx.r3.u32,ctx.r4.u32,ctx.r5.u32,ctx.r1.u32);"}
    for unit, first, second, start, finish in (
        (8, 100, 196, 250, 319),
        (4, 364, 420, 474, 504),
        (1, 545, 578, 632, 662),
    ):
        for index in (first, second, start):
            if not re.fullmatch(r"loc_[0-9A-F]+:", lines[index]):
                raise ValueError("Unexpected copy loop boundary")
        label = lines[start][-4:-1]
        inserts[first] = inserts[second] = prefix(unit)
        inserts[start] = blocks(unit, label)
        inserts[finish] = f"finish_{label}:"
    for index in sorted(inserts, reverse=True):
        lines.insert(index, inserts[index])
    helpers = Path(__file__).with_name("neon.inc").read_text(encoding="utf-8")
    return ("// Private build output. Regenerate locally from your own disc.\n"
            + helpers + "\n".join(lines) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("generated_dir", type=Path, help="ReXGlue main module directory")
    parser.add_argument("output", type=Path, help="Path to the private generated .cpp file")
    args = parser.parse_args()
    source = args.generated_dir / SOURCE
    output = args.output
    if output.suffix != ".cpp" or output.resolve() == source.resolve():
        parser.error("Choose a separate .cpp output in your private build directory")
    try:
        body = generate(source)
        output.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=output.parent, delete=False) as temporary:
            try:
                temporary.write(body.encode("utf-8"))
                temporary.close()
                os.replace(temporary.name, output)
            finally:
                Path(temporary.name).unlink(missing_ok=True)
    except (OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
