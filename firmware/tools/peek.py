#!/usr/bin/env python3
"""Read memory through the USB bootloader (read command, 32-byte chunks).

  python -I tools/peek.py 0x0002ffc0 0x40      hex dump
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import flash  # noqa: E402


def main():
    addr, size = int(sys.argv[1], 0), int(sys.argv[2], 0)
    b = flash.Boot()
    try:
        out = bytearray()
        for n in range(0, size, 32):
            r = b.cmd(flash.READ, length=32, total=32, offset=addr + n)
            rc, rp = r[2] | r[3] << 8, r[4] | r[5] << 8
            if not (rc == 0 and rp == flash.READ):
                raise SystemExit(f"read refused at {addr + n:#x}: {r[:12].hex(' ')}")
            out += r[18:50]
        for n in range(0, size, 16):
            print(f"{addr + n:08x}: {out[n:n + 16].hex(' ')}")
    finally:
        b.close()


if __name__ == "__main__":
    main()
