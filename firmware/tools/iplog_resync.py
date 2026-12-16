#!/usr/bin/env python3
"""Decode a saved IPC log, resynchronising over bytes the bootloader overwrote.

An entry is accepted when its header is plausible (dir T/D with type 1, R with type 2, len < 0x300)
and the entry right after it is plausible too (or the log ends). Unparseable bytes are skipped and
reported as gaps, so every surviving packet is shown in order.

  python -I tools/iplog_resync.py docs/logs/iplog_keyboard_pairing.bin
"""
import struct
import sys

KEEP = 64
DIRS = {0x54: ("T", 1), 0x44: ("D", 1), 0x52: ("R", 2),
        0x42: ("B", 0), 0x55: ("U", 0)}  # zigfw markers: B = boot (op 1 = warm), U = update jump


def header_ok(raw, p, end):
    if p + 5 > end:
        return None
    d, t = raw[p], raw[p + 1]
    if d not in DIRS or DIRS[d][1] != t:
        return None
    ln = struct.unpack_from("<H", raw, p + 3)[0]
    if ln >= 0x300:
        return None
    size = 5 + min(ln, KEEP)
    return size if p + size <= end else None


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    raw = open(sys.argv[1], "rb").read()
    off = struct.unpack_from("<I", raw, 8)[0]
    end = 0x20 + off
    p, n, gap = 0x20, 0, 0
    while p < end:
        size = header_ok(raw, p, end)
        if size and (p + size == end or header_ok(raw, p + size, end)):
            if gap:
                print(f"     ~~ {gap} unreadable bytes ~~")
                gap = 0
            d, op, ln = raw[p], raw[p + 2], struct.unpack_from("<H", raw, p + 3)[0]
            data = raw[p + 5:p + size]
            text = "".join(chr(c) if 32 <= c < 127 else "." for c in data)
            print(f"{n:4d} {DIRS[d][0]} op={op:#04x} len={ln:3d}  {data.hex(' ')}"
                  f"{' ...' if ln > KEEP else ''}{'  |' + text + '|' if sum(32 <= c < 127 for c in data) > 6 else ''}")
            p += size
            n += 1
        else:
            p += 1
            gap += 1
    if gap:
        print(f"     ~~ {gap} unreadable bytes ~~")


if __name__ == "__main__":
    main()
