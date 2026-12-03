#!/usr/bin/env python3
"""Verify GBoard's Viterbi LM score-combiner constants straight from the ELF.

These back up the conclusion in 03_analysis/11_core_algorithms.md section 5.4:
FUN_0120d5c4 is a numerically stable logaddexp implemented with a table-driven
exp2/log2, and mode 0 clamps the mixture prior p to [1e-4, 0.9999].

Ghidra virtual addresses map to file offsets with a +0x100000 bias. Calibrated
against the protodesc_cold section: vaddr 0x58e5f8 <-> file offset 0x48e5f8.

Usage:
    python3 05_experiments/scripts/verify_lm_constants.py \
        00_artifact/base_extracted/lib/arm64-v8a/libintegrated_shared_object.so
"""

import struct
import sys

VADDR_BIAS = 0x100000

# (virtual address, unpack format, expected value, label)
CONSTANTS = [
    (0x301050, "f", 1.442695, "log2(e) = 1/ln2, converts |a-b| to log2 scale"),
    (0x300e60, "f", 383.0, "127+256, software exp2 bit-pattern bias"),
    (0x3009d8, "f", 0.693147, "ln2, converts log2 result back to natural log"),
    (0x301190, "f", 1e-4, "p lower clamp (float write-back)"),
    (0x300bb8, "f", 0.9999, "p upper clamp (float write-back)"),
    (0x2f7cd8, "d", 1e-4, "p lower clamp (double comparison)"),
    (0x2f75b0, "d", 0.9999, "p upper clamp (double comparison)"),
    (0x2f7918, "d", 25.4, "mm per inch, geometry (not LM-specific)"),
    (0x301108, "f", 1e-6, "auxiliary epsilon"),
]


def main() -> int:
    so_path = sys.argv[1]
    fmt_size = {"f": 4, "d": 8}
    failures = 0
    with open(so_path, "rb") as fh:
        print(f"# {so_path}")
        print("# vaddr        offset     raw            value            label")
        for vaddr, fmt, expected, label in CONSTANTS:
            off = vaddr - VADDR_BIAS
            fh.seek(off)
            raw = fh.read(fmt_size[fmt])
            value = struct.unpack("<" + fmt, raw)[0]
            ok = abs(value - expected) < max(1e-6, abs(expected) * 1e-6)
            failures += not ok
            print(
                f"0x{vaddr:08x}   0x{off:08x}   {raw.hex():<14} "
                f"{value:<16.9g} {'OK ' if ok else 'BAD'} {label}"
            )
    print(f"# result: {len(CONSTANTS) - failures}/{len(CONSTANTS)} constants verified")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
