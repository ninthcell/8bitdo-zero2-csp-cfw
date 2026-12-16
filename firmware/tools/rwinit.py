#!/usr/bin/env python3
"""Dump the stock firmware's initial RAM (.data) contents: what RAM holds right after boot.

  python -I tools/rwinit.py official/zero2_v108.s1.plain.bin 0x20030 0x10
"""
import os
import struct
import sys

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, FW)
import build  # noqa: E402


def main():
    plain = open(sys.argv[1], "rb").read()
    addr, size = int(sys.argv[2], 0), int(sys.argv[3], 0)
    src, dst, rwsize, _ = struct.unpack_from("<4I", plain, build.SCATTER - build.BASE)
    rw, _ = build.decompress(plain, src - build.BASE, rwsize)
    for a in range(addr, addr + size, 16):
        o = a - dst
        chunk = rw[o:o + 16]
        words = " ".join(f"{w:08x}" for w in struct.unpack_from(f"<{len(chunk) // 4}I", chunk))
        print(f"{a:08x}: {chunk.hex(' ')}   {words}")


if __name__ == "__main__":
    main()
