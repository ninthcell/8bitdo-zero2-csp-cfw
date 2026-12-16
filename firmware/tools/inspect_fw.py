#!/usr/bin/env python3
"""Inspect a Zero 2 firmware: decrypt section 1 of a .dat, or read a raw flash dump, and print the
keyboard-mode key table the firmware will load into RAM.

  python -I tools/inspect_fw.py official/zero2_v108.dat            key table of a .dat
  python -I tools/inspect_fw.py backup/stock_flash_before_mod.bin  key table of a flash dump
  python -I tools/inspect_fw.py out/zero2_v108_csp.dat --plain fw.bin   also write the plaintext

For disassembly: python -I tools/disasm.py fw.bin 0x01018000 range 0x0101e2fc 0x0101e420
"""
import argparse
import os
import struct
import sys

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, FW)
sys.path.insert(0, os.path.join(FW, "vendor"))
import build  # noqa: E402
import cryptdo8 as c8  # noqa: E402

NAMES = {v: k for k, v in build.BUTTON_MASK.items()}


def name_of(u):
    for k, v in {**build.MODS, **build.NAMED}.items():
        if v == u:
            return k
    if 0x04 <= u <= 0x1D:
        return chr(ord("A") + u - 0x04)
    if 0x1E <= u <= 0x27:
        return str((u - 0x1D) % 10)
    return f"0x{u:02x}"


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--plain", help="write the decrypted image here")
    a = ap.parse_args()
    raw = open(a.file, "rb").read()
    if a.file.lower().endswith(".dat"):
        sec = [s for s in c8.parse_image(raw) if s["pid"] == 0x9018][0]
        plain = c8.decrypt_section(raw, sec, c8.CIPHERS["yichip"])
        print(f"section: version {sec['id']} addr {sec['addr']:#x} len {sec['payload_len']}")
    else:
        plain = raw
    if a.plain:
        open(a.plain, "wb").write(plain)
        print(f"plaintext written to {a.plain}")
    src, dst, size, fn = struct.unpack_from("<4I", plain, build.SCATTER - build.BASE)
    rw, _ = build.decompress(plain, src - build.BASE, size)
    off = build.KEYMAP_RAM - dst
    print("button  mask      keys")
    for i in range(16):
        e = rw[off + i * 12: off + i * 12 + 12]
        mask = struct.unpack_from("<I", e)[0]
        keys = [name_of(k) for k in e[6:10] if k]
        print(f"{NAMES.get(mask, '(spare)'):7s} {mask:08x}  {' + '.join(keys)}")


if __name__ == "__main__":
    main()
