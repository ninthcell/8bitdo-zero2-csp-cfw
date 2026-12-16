#!/usr/bin/env python3
"""Build a custom 8BitDo Zero 2 firmware whose keyboard mode sends the keys in keymap.json.

Target: Zero 2 on Yichip YC3121 hardware (USB PID 0x9018), official firmware 1.08.

How the official image works (found by disassembly, addresses are flash addresses):
  * The .dat holds two sections. Section 1 (pid 0x9018, load 0x01018000, "yichip" cipher) is ours.
  * Keyboard reports are built at 0x0101e2fc from a 16-entry table in RAM at 0x000201fc:
        u32 button_mask, u8 button_id, u8 type, u8 keys[4], u8 pad[2]      (12 bytes each)
    keys 0xE0..0xE7 become the modifier byte (stored, not OR-ed: one modifier per report).
  * That table lives in the RW data that the C runtime decompresses at boot
    (scatter table at 0x0102982c, decompressor at 0x010183ca, packed data at 0x0102984c).

This script decompresses the RW data, rewrites the keys of the 12 real buttons, re-compresses it
with an encoder for the same format, re-encrypts section 1 and writes the result to out/.
Every step is verified (cipher round trip, decompression equality, only the intended bytes changed).

Usage:  python -I build.py [--keymap keymap.json] [--in official/zero2_v108.dat]
"""
import argparse
import hashlib
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "vendor"))
import cryptdo8 as c8  # noqa: E402  (MIT, https://github.com/aeromodes/8cryptdo)

BASE = 0x01018000
SCATTER = 0x0102982C          # first scatter-load entry: src, dst, size, fn
DECOMPRESS_FN = 0x010183CA    # expected fn of that entry (+thumb bit stripped)
KEYMAP_RAM = 0x000201FC
ENTRY = 12
REPORT_FN = 0x0101E2FC        # sanity check: code must reference KEYMAP_RAM here

# Button -> bit mask in the firmware's button word (from the stock table + manual key letters)
BUTTON_MASK = {
    "UP": 0x0200, "DOWN": 0x0100, "LEFT": 0x0080, "RIGHT": 0x0040,
    "SELECT": 0x0008, "START": 0x0001,
    "A": 0x2000, "B": 0x1000, "X": 0x0010, "Y": 0x0020,
    "L": 0x0400, "R": 0x0800,
}

# Stock key of each button (HID usage), used to make sure we patch the table we think we patch.
STOCK = {"UP": 0x06, "DOWN": 0x07, "LEFT": 0x08, "RIGHT": 0x09, "SELECT": 0x11, "START": 0x12,
         "A": 0x0A, "B": 0x0D, "X": 0x0B, "Y": 0x0C, "L": 0x0E, "R": 0x10}

MODS = {"CTRL": 0xE0, "SHIFT": 0xE1, "ALT": 0xE2, "GUI": 0xE3,
        "RCTRL": 0xE4, "RSHIFT": 0xE5, "RALT": 0xE6, "RGUI": 0xE7}
NAMED = {
    "ENTER": 0x28, "ESC": 0x29, "BACKSPACE": 0x2A, "TAB": 0x2B, "SPACE": 0x2C, "MINUS": 0x2D,
    "EQUAL": 0x2E, "LBRACKET": 0x2F, "RBRACKET": 0x30, "BACKSLASH": 0x31, "SEMICOLON": 0x33,
    "QUOTE": 0x34, "GRAVE": 0x35, "COMMA": 0x36, "PERIOD": 0x37, "SLASH": 0x38,
    "HOME": 0x4A, "PAGE_UP": 0x4B, "DELETE": 0x4C, "END": 0x4D, "PAGE_DOWN": 0x4E,
    "RIGHT": 0x4F, "LEFT": 0x50, "DOWN": 0x51, "UP": 0x52,
    "MUTE": 0x7F, "VOLUME_UP": 0x80, "VOLUME_DOWN": 0x81,
    "KP_SLASH": 0x54, "KP_STAR": 0x55, "KP_MINUS": 0x56, "KP_PLUS": 0x57, "KP_ENTER": 0x58,
    "KP_PERIOD": 0x63,
}
# Values the firmware treats as consumer/system controls in other report paths; never emit them.
RESERVED = {0xB1, 0xB3, 0xBD, 0xC2, 0xC3, 0xCE, 0xD4}

def usage(name):
    n = str(name).strip().upper()
    if n in MODS:
        return MODS[n]
    if n in NAMED:
        return NAMED[n]
    if len(n) == 1 and "A" <= n <= "Z":
        return 0x04 + ord(n) - ord("A")
    if len(n) == 1 and "1" <= n <= "9":
        return 0x1E + ord(n) - ord("1")
    if n == "0":
        return 0x27
    if n.startswith("KP_") and len(n) == 4 and n[3].isdigit():
        return 0x62 if n[3] == "0" else 0x59 + int(n[3]) - 1
    if n.startswith("F") and n[1:].isdigit() and 1 <= int(n[1:]) <= 12:
        return 0x3A + int(n[1:]) - 1
    if n.startswith("0X"):
        return int(n, 16)
    raise ValueError(f"unknown key name: {name}")


def load_keymaps(path):
    """keymap.json -> list of key maps ({name, label, boot, led, buttons})."""
    return json.load(open(path, encoding="utf-8"))["keymaps"]


def keys_for(button, spec, one_modifier=True):
    codes = [usage(k) for k in spec["keys"]]
    mods = [c for c in codes if 0xE0 <= c <= 0xE7]
    if not codes or len(codes) - (0 if one_modifier else len(mods)) > 4:
        raise ValueError(f"{button}: 1-4 keys allowed")
    if one_modifier and len(mods) > 1:
        raise ValueError(f"{button}: only one modifier per button (firmware limitation)")
    bad = [c for c in codes if c in RESERVED or c == 0 or c > 0xE7]
    if bad:
        raise ValueError(f"{button}: unsupported usage(s) {[hex(c) for c in bad]}")
    # modifier first, then keys; pad with 0
    codes = mods + [c for c in codes if c not in mods]
    return bytes(codes + [0] * (4 - len(codes)))


# ---- RW data codec (same format as the firmware's decompressor at 0x010183ca) ----

def decompress(buf, pos, size):
    out = bytearray()
    while len(out) < size:
        tok = buf[pos]; pos += 1
        lit = tok & 7
        if lit == 0:
            lit = buf[pos]; pos += 1
        ln = tok >> 4
        if ln == 0:
            ln = buf[pos]; pos += 1
        out += buf[pos:pos + lit - 1]; pos += lit - 1
        if tok & 8:
            off = buf[pos]; pos += 1
            ref = len(out) - off
            for i in range(ln + 2):
                out.append(out[ref + i])
        else:
            out += bytes(ln)
    if len(out) != size:
        raise ValueError("decompressor overshot the RW size")
    return bytes(out), pos


def compress(data):
    out = bytearray()
    lits = bytearray()

    def emit(match, ln, off=None):
        nonlocal lits
        litv = len(lits) + 1
        tok = (ln << 4 if 1 <= ln <= 15 else 0) | (8 if match else 0) | (litv if litv <= 7 else 0)
        out.append(tok)
        if litv > 7:
            out.append(litv)
        if not 1 <= ln <= 15:
            out.append(ln)
        out.extend(lits)
        if match:
            out.append(off)
        lits = bytearray()

    i, n = 0, len(data)
    while i < n:
        z = 0
        while i + z < n and data[i + z] == 0 and z < 255:
            z += 1
        best_len, best_off = 0, 0
        for off in range(1, min(255, i) + 1):
            j = 0
            while i + j < n and j < 257 and data[i + j - off] == data[i + j]:
                j += 1
            if j > best_len:
                best_len, best_off = j, off
        if z >= 3 and z >= best_len:
            emit(False, z); i += z
        elif best_len >= 3:
            emit(True, best_len - 2, best_off); i += best_len
        else:
            lits.append(data[i]); i += 1
            if len(lits) == 254:
                emit(False, 0)          # flush: zero-run of length 0
    if lits:
        emit(False, 0)
    return bytes(out)


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser()
    ap.add_argument("--keymap", default=os.path.join(HERE, "keymap.json"))
    ap.add_argument("--in", dest="inp", default=os.path.join(HERE, "official", "zero2_v108.dat"))
    ap.add_argument("--out", default=os.path.join(HERE, "out"))
    a = ap.parse_args()

    raw = open(a.inp, "rb").read()
    secs = c8.parse_image(raw)
    idx = [i for i, s in enumerate(secs) if s["pid"] == 0x9018]
    if len(secs) != 2 or idx != [1] or secs[1]["addr"] != BASE:
        raise SystemExit(f"unexpected image layout: {secs}")
    sec = secs[1]
    yc = c8.CIPHERS["yichip"]
    plain = bytearray(c8.decrypt_section(raw, sec, yc))
    if len(plain) != sec["payload_len"]:
        raise SystemExit("section not fully decryptable")

    # cipher round trip must reproduce the official bytes exactly
    rebuilt = c8.build_section(bytes(plain), yc, sec["id"], sec["addr"], sec["payload_len"], sec["pid"])
    official = raw[sec["offset"]:sec["offset"] + c8.HEADER_SIZE + sec["payload_len"]]
    if rebuilt != official:
        raise SystemExit("cipher round trip mismatch: refusing to continue")

    src, dst, size, fn = struct.unpack_from("<4I", plain, SCATTER - BASE)
    if (fn & ~1) != DECOMPRESS_FN or dst != 0x20000 or not dst <= KEYMAP_RAM < dst + size:
        raise SystemExit(f"unexpected scatter entry {src:#x} {dst:#x} {size:#x} {fn:#x}")
    # sanity: the keyboard report builder still loads the table address from its literal pool
    if struct.pack("<I", KEYMAP_RAM) not in bytes(plain[REPORT_FN - BASE:REPORT_FN - BASE + 0x130]):
        raise SystemExit("report builder does not reference the keymap table: wrong firmware?")

    rw, end = decompress(plain, src - BASE, size)
    rw = bytearray(rw)
    old_rw = bytes(rw)
    toff = KEYMAP_RAM - dst

    keymap = load_keymaps(a.keymap)[0]["buttons"]  # the stock firmware has one keyboard key map
    unknown = set(keymap) - set(BUTTON_MASK)
    if unknown:
        raise SystemExit(f"unknown buttons in keymap: {unknown}")

    by_mask = {}
    for i in range(16):
        e = toff + i * ENTRY
        by_mask[struct.unpack_from("<I", rw, e)[0]] = e
    report = []
    for btn, mask in BUTTON_MASK.items():
        e = by_mask.get(mask)
        if e is None or rw[e + 6] != STOCK[btn] or rw[e + 5] != 1 or any(rw[e + 7:e + 10]):
            raise SystemExit(f"stock table entry for {btn} not as expected")
        spec = keymap.get(btn, {"keys": [f"0x{STOCK[btn]:02x}"], "label": "(stock)"})
        new = keys_for(btn, spec)
        rw[e + 6:e + 10] = new
        keys = "+".join(str(k).upper() for k in spec["keys"])
        report.append(f"  {btn:6s} {STOCK[btn]:02x} -> {new.hex(' ')}  {keys:14s} {spec.get('label', '')}")

    changed = [i for i in range(size) if rw[i] != old_rw[i]]
    allowed = {toff + i * ENTRY + k for i in range(16) for k in range(6, 10)}
    if not set(changed) <= allowed:
        raise SystemExit("internal error: changed bytes outside the key fields")

    packed = compress(bytes(rw))
    check, _ = decompress(packed + b"\0" * 8, 0, size)
    if check != bytes(rw):
        raise SystemExit("compressor round trip failed")
    old_len = end - (src - BASE)
    room = len(plain) - (src - BASE)          # up to the end of the section (zero padding)
    tail = plain[end:]
    if any(tail[4:]):                         # 2 bytes align + scatter "src" marker area must be free
        raise SystemExit("data after the packed RW block is not empty padding")
    if len(packed) > room - 4:
        raise SystemExit(f"packed RW data too large ({len(packed)} > {room - 4})")

    new_plain = bytearray(plain)
    new_plain[src - BASE:] = packed + bytes(len(plain) - (src - BASE) - len(packed))
    # the zero-init entry's src points just past the packed data; it is unused by zero-init
    # but keep it aligned past our data for tidiness
    zi = SCATTER + 16
    zi_src = struct.unpack_from("<I", new_plain, zi - BASE)[0]
    new_end = src + len(packed)
    if new_end > zi_src:
        struct.pack_into("<I", new_plain, zi - BASE, (new_end + 3) & ~3)

    # final verification: decompress what the device will see
    v_rw, _ = decompress(new_plain, src - BASE, size)
    assert v_rw == bytes(rw)

    new_sec = c8.build_section(bytes(new_plain), yc, sec["id"], sec["addr"], sec["payload_len"], sec["pid"])
    dec_back = c8.decrypt_section(new_sec, c8.parse_sections(new_sec)[0], yc)
    assert dec_back == bytes(new_plain)

    os.makedirs(a.out, exist_ok=True)
    s0 = raw[secs[0]["offset"]:secs[0]["offset"] + c8.HEADER_SIZE + secs[0]["payload_len"]]
    full = os.path.join(a.out, "zero2_v108_csp.dat")
    only = os.path.join(a.out, "zero2_v108_csp.s1.dat")
    open(full, "wb").write(s0 + new_sec)
    open(only, "wb").write(new_sec)

    print("keymap:")
    print("\n".join(report))
    print(f"RW data: {size:#x} bytes, packed {old_len} -> {len(packed)} bytes (room {room - 4})")
    print(f"changed RW bytes: {len(changed)}; image bytes differing: "
          f"{sum(1 for x, y in zip(plain, new_plain) if x != y)}")
    for f in (full, only):
        print(f"wrote {f}  sha256={hashlib.sha256(open(f, 'rb').read()).hexdigest()[:16]}")


if __name__ == "__main__":
    main()
