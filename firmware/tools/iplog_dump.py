#!/usr/bin/env python3
"""Read and decode the IPC log left at 0x28000 by the instrumented stock firmware (or save it).

  python -I tools/iplog_dump.py [--save log.bin] [--file log.bin]
Each entry: dir ('T' cmd to BT, 'D' data to BT, 'R' from BT), type, op, len:u16, data[min(len,64)].
"""
import argparse
import os
import struct
import sys

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, FW)

LOG, SIZE = 0x28000, 0x2000  # readable RAM window: 0x28000..0x29FFF


def fetch():
    import flash
    b = flash.Boot()
    try:
        head = b.read(LOG, 0x20, "log header")
        used = struct.unpack_from("<I", head, 8)[0]
        size = min(SIZE, (0x20 + used + 31) // 32 * 32) if head[4:8] == b"ZLOG" else SIZE
        return (head + b.read(LOG + 0x20, size - 0x20, "log")).ljust(SIZE, b"\0")
    finally:
        b.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--save")
    ap.add_argument("--file")
    a = ap.parse_args()
    sys.stdout.reconfigure(encoding="utf-8")
    raw = open(a.file, "rb").read() if a.file else fetch()
    if a.save:
        open(a.save, "wb").write(raw)
    magic, off, count, dropped, usb, ticks = struct.unpack_from("<6I", raw, 4)
    print(f"magic={magic:#x} bytes={off} packets={count} dropped={dropped} ticks={ticks}")
    p, n = 0x20, 0
    while p < 0x20 + off:
        d, t, op, ln = raw[p], raw[p + 1], raw[p + 2], struct.unpack_from("<H", raw, p + 3)[0]
        keep = min(ln, 64)
        data = raw[p + 5:p + 5 + keep]
        tag = chr(d) if d in (0x44, 0x52, 0x54) else f"?{d:02x}"
        print(f"{n:4d} {tag} t={t} op={op:#04x} len={ln:3d}  {data.hex(' ')}{' ...' if ln > keep else ''}")
        p += 5 + keep
        n += 1


if __name__ == "__main__":
    main()
