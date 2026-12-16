#!/usr/bin/env python3
"""Wrap a raw application binary (linked at 0x01018000) into an 8BitDo .dat for flash.py.

  python -I pack.py zigfw/zig-out/bin/zero2.bin -o out/zigfw.dat [--version 900]

The .dat holds one section: header (version, addr 0x01018000, length, pid 0x9018) and the payload
encrypted with the "yichip" cipher (the bootloader decrypts it while writing).
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "vendor"))
import cryptdo8 as c8  # noqa: E402

APP_START, PID, LIMIT = 0x01018000, 0x9018, 0x5C000


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("bin")
    ap.add_argument("-o", "--out", default=os.path.join(HERE, "out", "zigfw.dat"))
    ap.add_argument("--version", type=int, default=900)
    a = ap.parse_args()
    payload = open(a.bin, "rb").read()
    if not payload or len(payload) > LIMIT:
        raise SystemExit(f"bad image size {len(payload)} (limit {LIMIT:#x})")
    sec = c8.build_section(payload, c8.CIPHERS["yichip"], a.version, APP_START, None, PID)
    s = c8.parse_sections(sec)[0]
    back = c8.decrypt_section(sec, s, c8.CIPHERS["yichip"])
    assert back[:len(payload)] == payload
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    open(a.out, "wb").write(sec)
    print(f"{a.bin}: {len(payload)} bytes -> {a.out} (section {s['payload_len']} bytes)")


if __name__ == "__main__":
    main()
