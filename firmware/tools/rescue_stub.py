#!/usr/bin/env python3
"""Build out/rescue.dat: a 512-byte app that puts the clock back to the bootloader's 96 MHz
(hclk sel 0) and re-enters USB update mode.

Use it when the bootloader got entered with the clock still divided by our firmware (erase/write
become slow and time out): flash rescue.dat (small enough to work even when slow), and the pad
comes back in update mode at full speed.

  python -I tools/rescue_stub.py            (needs: pip install keystone-engine)
"""
import os
import subprocess
import sys

from keystone import KS_ARCH_ARM, KS_MODE_THUMB, Ks  # pip install keystone-engine

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

ASM = """
    cpsid i
    ldr r0, =0xE000E180
    ldr r1, =0xFFFFFFFF
    str r1, [r0]
    ldr r0, =0x000F8560
    ldr r1, [r0]
    movs r2, #0xF
    bics r1, r2
    str r1, [r0]
    ldr r0, =0x0002FFF0
    ldr r1, =0x5A5AA5A5
    str r1, [r0]
    ldr r0, =0x000F8564
    movs r1, #2
    str r1, [r0]
    ldr r0, =0x01000201
    bx r0
"""


def main():
    code, _ = Ks(KS_ARCH_ARM, KS_MODE_THUMB).asm(ASM, 0x01018000)
    os.makedirs(os.path.join(FW, "out"), exist_ok=True)
    binp = os.path.join(FW, "out", "rescue.bin")
    open(binp, "wb").write(bytes(code))
    subprocess.run([sys.executable, "-I", os.path.join(FW, "pack.py"), binp,
                    "-o", os.path.join(FW, "out", "rescue.dat")], check=True)


if __name__ == "__main__":
    main()
