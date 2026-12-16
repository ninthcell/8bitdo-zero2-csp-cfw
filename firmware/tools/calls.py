#!/usr/bin/env python3
"""List every BL to the given functions with the constant r0/r1/r2 loaded just before it.

  python -I tools/calls.py fw.bin 0x01018000 0x0101bc7c 0x0101bd48 ...
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from thumb import Image  # noqa: E402


def main():
    im = Image(sys.argv[1], int(sys.argv[2], 0))
    targets = {int(t, 0) for t in sys.argv[3:]}
    window = []
    for insn in im.linear():
        window = (window + [insn])[-8:]
        if insn.mnemonic != "bl" or int(insn.op_str.lstrip("#"), 0) not in targets:
            continue
        regs = {}
        for w in window[:-1]:
            ops = [o.strip() for o in w.op_str.split(",")]
            if w.mnemonic == "movs" and len(ops) == 2 and ops[1].startswith("#"):
                regs[ops[0]] = int(ops[1][1:], 0)
            elif w.mnemonic == "lsls" and len(ops) == 3 and ops[0] == ops[1] and ops[0] in regs:
                regs[ops[0]] <<= int(ops[2][1:], 0)
            elif w.mnemonic == "adds" and len(ops) == 2 and ops[0] in regs and ops[1].startswith("#"):
                regs[ops[0]] += int(ops[1][1:], 0)
            elif im.lit(w):
                regs[ops[0]] = im.lit(w)[1]
            elif ops and ops[0] in regs and w.mnemonic not in ("cmp", "str", "strb", "strh", "tst"):
                regs.pop(ops[0], None)
        args = " ".join(f"{k}={regs[k]:#x}" for k in ("r0", "r1", "r2") if k in regs)
        print(f"{insn.address:08x}: bl {insn.op_str:12s} {args}")


if __name__ == "__main__":
    main()
