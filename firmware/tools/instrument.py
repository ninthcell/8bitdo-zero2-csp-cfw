#!/usr/bin/env python3
"""Splice the IPC logger (zigfw: `zig build iplog`) into the official 1.08 image (analysis aid).

  python -I tools/instrument.py [official/zero2_v108.dat] [-o out/zero2_iplog.dat]
  python -I flash.py flash out/zero2_iplog.dat --custom

The logger is appended at 0x01029E00 and four BL call sites are redirected to its jump table.
Every call site is checked against the expected original target before it is patched.
"""
import argparse
import os
import struct
import sys

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(FW, "vendor"))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cryptdo8 as c8  # noqa: E402

BASE, HOOKS, PID = 0x01018000, 0x01029E00, 0x9018
PATCHES = [  # call site, original target, hook table offset
    (0x010202EA, 0x0101EB50, 0x0),
    (0x01020338, 0x0101EC38, 0x4),
    (0x01018E10, 0x0101E9D0, 0x8),
    (0x0101F3F2, 0x0101E2FC, 0xC),  # keyboard report (L+R+SELECT -> update mode)
    (0x0101F588, 0x0101E2FC, 0xC),
]


def bl_target(code, at):
    hi, lo = struct.unpack_from("<HH", code, at - BASE)
    if hi & 0xF800 != 0xF000 or lo & 0xF800 != 0xF800:
        return None
    imm = ((hi & 0x7FF) << 11) | (lo & 0x7FF)
    if imm & (1 << 21):
        imm -= 1 << 22
    return at + 4 + (imm << 1)


def bl_encode(at, target):
    off = (target - (at + 4)) >> 1
    if not -(1 << 21) <= off < (1 << 21):
        raise ValueError("BL out of range")
    off &= (1 << 22) - 1
    return struct.pack("<HH", 0xF000 | (off >> 11), 0xF800 | (off & 0x7FF))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dat", nargs="?", default=os.path.join(FW, "official", "zero2_v108.dat"))
    ap.add_argument("--hooks", default=os.path.join(FW, "zigfw", "zig-out", "bin", "iplog.bin"))
    ap.add_argument("-o", "--out", default=os.path.join(FW, "out", "zero2_iplog.dat"))
    a = ap.parse_args()

    raw = open(a.dat, "rb").read()
    sec = [s for s in c8.parse_image(raw) if s["pid"] == PID][0]
    plain = bytearray(c8.decrypt_section(raw, sec, c8.CIPHERS["yichip"]))
    if BASE + len(plain) != HOOKS:
        raise SystemExit(f"unexpected image end {BASE + len(plain):#x}")
    for site, orig, slot in PATCHES:
        t = bl_target(plain, site)
        if t != orig:
            raise SystemExit(f"call site {site:#x}: expected bl {orig:#x}, found {t}")
        plain[site - BASE:site - BASE + 4] = bl_encode(site, HOOKS + slot)
        assert bl_target(plain, site) == HOOKS + slot
        print(f"  {site:#010x}: bl {orig:#010x} -> {HOOKS + slot:#010x}")
    hooks = open(a.hooks, "rb").read()
    payload = bytes(plain) + hooks
    out = c8.build_section(payload, c8.CIPHERS["yichip"], sec["id"], BASE, None, PID)
    s = c8.parse_sections(out)[0]
    assert c8.decrypt_section(out, s, c8.CIPHERS["yichip"])[:len(payload)] == payload
    open(a.out, "wb").write(out)
    print(f"wrote {a.out}: stock {len(plain)} + hooks {len(hooks)} bytes")


if __name__ == "__main__":
    main()
