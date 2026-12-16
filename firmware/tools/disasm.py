#!/usr/bin/env python3
"""Thumb disassembler for decrypted Zero 2 images (capstone).

  disasm.py BIN BASE range START END   disassemble [START, END)
  disasm.py BIN BASE refs LO HI        literal-pool loads whose value is in [LO, HI]
  disasm.py BIN BASE bl TARGET         BL calls to TARGET
  disasm.py BIN BASE adr LO HI         ADR instructions pointing into [LO, HI]
  disasm.py BIN BASE imm VALUE         instructions whose last operand is #VALUE (e.g. 0xa1)
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from thumb import Image  # noqa: E402


def main():
    path, base, cmd = sys.argv[1], int(sys.argv[2], 0), sys.argv[3]
    im = Image(path, base)
    if cmd == "range":
        s, e = int(sys.argv[4], 0), int(sys.argv[5], 0)
        for insn in im.linear(s, e):
            r = im.lit(insn)
            extra = f" ; ={r[1]:08x}" if r else ""
            print(f"{insn.address:08x}: {insn.bytes.hex():10s} {insn.mnemonic:8s} {insn.op_str}{extra}")
    elif cmd == "refs":
        lo, hi = int(sys.argv[4], 0), int(sys.argv[5], 0)
        for insn in im.linear():
            r = im.lit(insn)
            if r and lo <= r[1] <= hi:
                print(f"{insn.address:08x}: {insn.mnemonic} {insn.op_str:30s} ; ={r[1]:08x}")
    elif cmd == "bl":
        t = int(sys.argv[4], 0)
        for insn in im.linear():
            if insn.mnemonic == "bl" and insn.op_str == f"#{t:#x}":
                print(f"{insn.address:08x}: bl {insn.op_str}")
    elif cmd == "adr":
        lo, hi = int(sys.argv[4], 0), int(sys.argv[5], 0)
        for insn in im.linear():
            if insn.mnemonic == "adr":
                t = ((insn.address + 4) & ~3) + int(insn.op_str.split("#")[-1], 0)
                if lo <= t <= hi:
                    print(f"{insn.address:08x}: adr {insn.op_str} -> {t:08x}")
    elif cmd == "imm":
        v = sys.argv[4]
        for insn in im.linear():
            if insn.op_str.endswith("#" + v):
                print(f"{insn.address:08x}: {insn.mnemonic} {insn.op_str}")
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
