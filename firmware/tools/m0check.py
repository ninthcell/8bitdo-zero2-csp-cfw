#!/usr/bin/env python3
"""Check a raw Thumb image for instructions a Cortex-M0 (ARMv6-M) cannot execute.

ARMv6-M has only these 32-bit encodings: BL, MRS, MSR, DSB, DMB, ISB. Anything else that is
4 bytes long (movw, udiv, cbz is 16-bit but v7 only, it, ...) faults. Data in the image (literal
pools, blobs) can decode as such instructions too, so hits are listed for inspection, not proof.

  python -I tools/m0check.py zigfw/zig-out/bin/zero2.bin [code_end_offset]
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from thumb import Image  # noqa: E402

OK32 = {"bl", "mrs", "msr", "dsb", "dmb", "isb"}
V7_16 = {"cbz", "cbnz", "it", "ite", "itt", "itte", "itet", "ittt", "itee"}


def main():
    im = Image(sys.argv[1], 0x01018000)
    end = im.base + (int(sys.argv[2], 0) if len(sys.argv) > 2 else len(im.b))
    bad = 0
    for insn in im.linear(im.base, end):
        m = insn.mnemonic.split(".")[0]
        if (insn.size == 4 and m not in OK32) or m in V7_16:
            print(f"{insn.address:08x}: {insn.bytes.hex():10s} {insn.mnemonic} {insn.op_str}")
            bad += 1
    print(f"{bad} suspicious instruction(s)")


if __name__ == "__main__":
    main()
