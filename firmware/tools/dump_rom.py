#!/usr/bin/env python3
"""Dump the YC3121 mask ROM through the 8BitDo bootloader (pad in update mode).

The bootloader's read command also reads the ROM at 0x0000.., but an address past its end hangs
the bootloader (seen at 0x7FE0), so the dump goes upwards in small steps and keeps what it got.

  python -I tools/dump_rom.py out/rom.bin [end=0x6000]
"""
import os
import sys

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, FW)
import flash  # noqa: E402

STEP = 0x100


def main():
    out = sys.argv[1]
    end = int(sys.argv[2], 0) if len(sys.argv) > 2 else 0x6000
    data = bytearray(open(out, "rb").read()) if os.path.exists(out) else bytearray()
    data = data[: len(data) // STEP * STEP]
    b = flash.Boot()
    try:
        while len(data) < end:
            data += b.read(len(data), STEP, f"rom {len(data):#06x}")
            open(out, "wb").write(data)
    finally:
        b.close()
    print(f"\n{len(data):#x} bytes in {out}")


if __name__ == "__main__":
    main()
