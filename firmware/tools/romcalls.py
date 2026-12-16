#!/usr/bin/env python3
"""List calls into the chip's mask ROM: `ldr rX, =<odd addr below 0x20000>` followed by `blx rX`.

  python -I tools/romcalls.py official/zero2_v108.s1.plain.bin
"""
import collections
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from thumb import Image  # noqa: E402


def main():
    im = Image(sys.argv[1], 0x01018000)
    loads, uses = {}, collections.defaultdict(list)
    for insn in im.linear():
        r = im.lit(insn)
        if r and r[1] & 1 and r[1] < 0x20000:
            loads[insn.op_str.split(",")[0]] = (r[1], insn.address)
        elif insn.mnemonic == "blx" and insn.op_str in loads:
            target, at = loads.pop(insn.op_str)
            uses[target].append(insn.address)
        elif insn.mnemonic in ("bl", "b", "bx", "pop", "push"):
            loads.clear()
    for t in sorted(uses):
        print(f"ROM {t - 1:#07x}: {len(uses[t]):3d} calls, first at {uses[t][0]:#010x}")


if __name__ == "__main__":
    main()
