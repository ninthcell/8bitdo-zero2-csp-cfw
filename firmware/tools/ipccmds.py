#!/usr/bin/env python3
"""List the IPC command opcodes the stock firmware sends: for each call to the command sender,
find the `movs rX, #op` / `strb rX, [r0|sp, #1]` pair that sets the opcode byte, the fixed length
if it is constant, and the enclosing function start.

  python -I tools/ipccmds.py official/zero2_v108.s1.plain.bin 0x010202c8
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from thumb import Image  # noqa: E402


def main():
    im = Image(sys.argv[1], 0x01018000)
    sender = int(sys.argv[2], 0)
    insns = list(im.linear())
    for k, insn in enumerate(insns):
        if insn.mnemonic != "bl" or int(insn.op_str.lstrip("#"), 0) != sender:
            continue
        # function start: nearest preceding push {.., lr}
        start = next((insns[j].address for j in range(k, max(k - 400, 0), -1)
                      if insns[j].mnemonic == "push" and "lr" in insns[j].op_str), None)
        regs, op, ln = {}, None, None
        for w in insns[max(k - 30, 0):k]:
            ops = [o.strip() for o in w.op_str.split(",")]
            if w.mnemonic == "movs" and len(ops) == 2 and ops[1].startswith("#"):
                regs[ops[0]] = int(ops[1][1:], 0)
            elif w.mnemonic == "strb" and len(ops) >= 2 and ops[-1] == "#1]" and ops[0] in regs:
                op = regs[ops[0]]
            elif w.mnemonic == "strh" and len(ops) >= 2 and ops[-1] == "#2]" and ops[0] in regs:
                ln = regs[ops[0]]
        print(f"{insn.address:08x}: op={'??' if op is None else f'{op:#04x}'} "
              f"len={'var' if ln is None else ln:>4}  fn={start:#010x}" if start else "")


if __name__ == "__main__":
    main()
