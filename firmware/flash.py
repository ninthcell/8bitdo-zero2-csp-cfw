#!/usr/bin/env python3
"""Write firmware to an 8BitDo Zero 2 (Yichip, USB PID 0x9018) through its USB bootloader.

Bootloader: USB 2dc8:3208 "8BitDo Boot", one HID interface, 64-byte reports, no report id.
Request : 05, cmd u16, params u16, len u16, crc16 u16, total u32, offset u32, data...
Reply   : fields repeated from byte 2, data from byte 18; success = cmd 0 and params == sent cmd.
Commands: 3 write (46 bytes, CRC-16/MODBUS), 4 erase, 5 read (32 bytes), 7 reset, 8 read pid,
          196 save (may not answer).
Protocol reference: tools/bootflash.py in github.com/Afterlight0338/8bitdo-u2-fw-docs-claude
(reimplemented from web.8bitdo.com). This bootloader decrypts what it receives (yichip cipher) and
stores plaintext: the tool sends section 1 of the .dat as is (ciphertext) and verifies the readback
against the decrypted image.

Enter the bootloader: USB unplugged, pad off (hold START), hold L+R and press START until the LED
blinks, then plug the cable in.

Usage (run with the project venv):
  python -I flash.py probe                     check the bootloader and the pad's PID
  python -I flash.py backup [file]             read the app area (default: backup/flash_<time>.bin)
  python -I flash.py flash out/zero2_v108_csp.dat
  python -I flash.py restore                   write the official 1.08 firmware back
  python -I flash.py reset                     leave the bootloader and start the firmware
"""
import argparse
import os
import struct
import sys
import time

import hid  # pip install hidapi

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "vendor"))
import cryptdo8 as c8  # noqa: E402

VID, BOOT_PID = 0x2DC8, 0x3208
PAD_PID = 0x9018
APP_START = 0x01018000          # bootloader lives below; never erase or write there
APP_MAX = 0x20000               # refuse images larger than this
WRITE, ERASE, READ, RESET, READ_PID, SAVE = 3, 4, 5, 7, 8, 196
CHUNK = 46


def crc16(d):
    c = 0xFFFF
    for x in d:
        c ^= x
        for _ in range(8):
            c = (c >> 1) ^ (0xA001 if c & 1 else 0)
    return c


class Boot:
    def __init__(self):
        devs = hid.enumerate(VID, BOOT_PID)
        if not devs:
            normal = [d for d in hid.enumerate(VID) if d["product_id"] != BOOT_PID]
            raise SystemExit("Bootloader (USB 2dc8:3208) not found."
                             + (" The pad is in normal mode." if normal else "")
                             + " Unplug, turn the pad off, hold L+R and press START until the LED"
                               " blinks, then plug the cable in.")
        self.dev = hid.device()
        self.dev.open_path(devs[0]["path"])

    def close(self):
        self.dev.close()

    def cmd(self, c, data=b"", total=0, offset=0, length=None, timeout_ms=3000, wait=True):
        if c in (ERASE, WRITE) and offset < APP_START:
            raise SystemExit(f"refusing cmd {c} at {offset:#x}: inside the bootloader")
        length = len(data) if length is None else length
        pkt = struct.pack("<BHHHHII", 5, c, 0, length, crc16(data) if data else 0, total, offset) + data
        while self.dev.read(64, 5):   # drain (timeout 0 would block forever in hidapi)
            pass
        if self.dev.write(b"\0" + pkt.ljust(64, b"\0")) < 0:
            raise IOError(f"HID write failed: {self.dev.error()}")
        if not wait:
            return None
        # The reply echoes the command in `params`. A late reply to an earlier command (an erase
        # finishing after we gave up on it) must not be taken for this one: skip it.
        deadline = time.time() + timeout_ms / 1000
        while True:
            left = int((deadline - time.time()) * 1000)
            if left <= 0:
                raise TimeoutError(f"no reply to cmd {c} @ {offset:#x}")
            r = bytes(self.dev.read(64, left))
            if r and struct.unpack_from("<H", r, 4)[0] == c:
                return r

    def ok(self, c, **kw):
        for _ in range(4):
            try:
                r = self.cmd(c, **kw)
            except TimeoutError as e:
                print(f"  {e} - retry")
                self.sync()
                continue
            rc, rp = struct.unpack_from("<HH", r, 2)
            if rc == 0 and rp == c:
                return r
            raise IOError(f"cmd {c} failed: {r[:24].hex(' ')}")
        raise IOError(f"cmd {c} timed out 4 times")

    def sync(self, seconds=20):
        """Wait until the bootloader answers again (it ignores commands while erasing)."""
        end = time.time() + seconds
        while time.time() < end:
            try:
                self.cmd(READ_PID, length=4, total=4, timeout_ms=500)
                return
            except TimeoutError:
                pass
        raise IOError("bootloader stopped answering")

    def pid(self):
        r = self.cmd(READ_PID, length=4, total=4)
        return struct.unpack_from("<I", r, 18)[0]

    def read(self, addr, size, label="reading"):
        out = bytearray()
        for n in range(0, size, 32):
            out += self.ok(READ, length=32, total=32, offset=addr + n)[18:50]
            if n % 0x4000 == 0:
                print(f"\r  {label} {n:#07x}/{size:#x}", end="", flush=True)
        print(f"\r  {label} {size:#x}/{size:#x} done")
        return bytes(out[:size])


def load_image(path, custom=False):
    """Return (addr, ciphertext, plaintext) of the section for this pad from a .dat.

    The bootloader decrypts what it receives (yichip cipher, block 0 = APP_START) and stores
    plaintext, so we send the ciphertext and verify the readback against the plaintext."""
    raw = open(path, "rb").read()
    secs = c8.parse_image(raw)
    mine = [s for s in secs if s["pid"] == PAD_PID]
    if len(mine) != 1:
        raise SystemExit(f"{path}: no single section for pid {PAD_PID:#06x}")
    s = mine[0]
    start = s["offset"] + c8.HEADER_SIZE
    cipher = raw[start:start + s["payload_len"]]
    plain = c8.decrypt_section(raw, s, c8.CIPHERS["yichip"])
    if s["addr"] != APP_START or len(plain) != s["payload_len"] or len(plain) > APP_MAX:
        raise SystemExit(f"{path}: unexpected section {s}")
    if not custom and (b"8BitDo Zero 2 gamepad" not in plain or plain[:4] != bytes.fromhex("59480047")):
        raise SystemExit(f"{path}: does not decrypt to Zero 2 firmware (use --custom for own images)")
    return s["addr"], cipher, plain


def backup(b, path=None, size=None):
    size = size or 0x11E00
    path = path or os.path.join(HERE, "backup", time.strftime("flash_%Y%m%d_%H%M%S.bin"))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    data = b.read(APP_START, size, "backup")
    open(path, "wb").write(data)
    print(f"  saved {path}")
    return path


ERASE_UNIT = 0x10000        # 64 KiB erases take ~1.8 s; anything else is erased in 512 B pages
SETTINGS_START = 0x01074000  # stock firmware settings / pairing pages: never erase


def flash(b, addr, cipher, img):
    size = len(img)
    erase = -(-size // ERASE_UNIT) * ERASE_UNIT
    if addr + erase > SETTINGS_START:
        raise SystemExit(f"image too large: erase would reach {addr + erase:#x}")
    print(f"erasing {addr:#x}..{addr + erase:#x}")
    b.ok(ERASE, total=erase, offset=addr, timeout_ms=60000)
    b.sync()  # the erase may still be running after its first reply
    t0 = time.time()
    for n in range(0, size, CHUNK):
        b.ok(WRITE, data=cipher[n:n + CHUNK], total=size, offset=addr + n)
        if n % 0x2000 < CHUNK:
            print(f"\r  writing {n:#07x}/{size:#x}", end="", flush=True)
    print(f"\r  writing {size:#x}/{size:#x} done ({time.time() - t0:.0f}s)")
    back = b.read(addr, size, "verifying")
    bad = [i for i in range(size) if back[i] != img[i]]
    if bad:
        raise SystemExit(f"VERIFY FAILED: {len(bad)} bytes differ (first at {addr + bad[0]:#x}). "
                         "The pad stays in the bootloader; run 'restore' or flash again.")
    print("  verify OK")
    try:
        b.cmd(SAVE, timeout_ms=1500)
        print("  save acknowledged")
    except TimeoutError:
        print("  save: no answer (normal for this bootloader)")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("probe")
    bk = sub.add_parser("backup")
    bk.add_argument("file", nargs="?")
    f = sub.add_parser("flash")
    f.add_argument("dat")
    f.add_argument("--no-reset", action="store_true")
    f.add_argument("--no-backup", action="store_true")
    f.add_argument("--custom", action="store_true", help="image is our own build (skip stock checks)")
    r = sub.add_parser("restore")
    r.add_argument("--no-reset", action="store_true")
    sub.add_parser("reset")
    a = ap.parse_args()

    img = cipher = None
    if a.cmd in ("flash", "restore"):
        path = a.dat if a.cmd == "flash" else os.path.join(HERE, "official", "zero2_v108.dat")
        addr, cipher, img = load_image(path, custom=getattr(a, "custom", False))
        print(f"image: {path} ({len(img)} bytes at {addr:#x})")

    b = Boot()
    try:
        pid = b.pid()
        print(f"bootloader found, pad PID {pid:#06x}")
        if pid & 0xFFFF != PAD_PID:
            raise SystemExit("PID mismatch: this is not the Zero 2 (Yichip) this tool is for")
        if a.cmd == "probe":
            head = b.read(APP_START, 32, "reading")
            print("  app starts with", head[:8].hex(" "))
            return
        if a.cmd == "backup":
            backup(b, a.file)
            return
        if a.cmd == "reset":
            b.cmd(RESET, wait=False)
            print("reset sent")
            return
        if a.cmd == "flash" and not a.no_backup:
            backup(b, size=len(img))
        flash(b, APP_START, cipher, img)
        if not a.no_reset:
            b.cmd(RESET, wait=False)
            print("reset sent. Unplug the cable; turn the pad on in keyboard mode with R+START.")
    finally:
        b.close()


if __name__ == "__main__":
    main()
