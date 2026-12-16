#!/usr/bin/env python3
"""Derive the files this project needs from the official 8BitDo Zero 2 firmware 1.08.

8BitDo's firmware is not part of this repository. Put your own copy of the official Zero 2
firmware 1.08 for the Yichip hardware (USB PID 0x9018) at firmware/official/zero2_v108.dat, then:

  python -I tools/prepare.py

It checks the file and writes:
  official/zero2_v108.s1.plain.bin   decrypted application image (base 0x01018000), for build.py
                                     and the analysis tools
  zigfw/src/blobs/bt_patch.bin       BT core patch + configuration records, loaded by the Zig
                                     firmware (stock loader 0x010233b8 is called with 0x01025a6e)
  zigfw/src/blobs/sdp_keyboard.bin   keyboard-mode SDP record (stock 0x01028f07, 508 bytes)

Every input and output is compared with the SHA-256 of the files this project was developed with,
so a different firmware version is refused instead of producing a broken build.
"""
import hashlib
import os
import struct
import sys

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(FW, "vendor"))
import cryptdo8 as c8  # noqa: E402

BASE = 0x01018000
PID = 0x9018
OFFICIAL = os.path.join(FW, "official", "zero2_v108.dat")
PLAIN = os.path.join(FW, "official", "zero2_v108.s1.plain.bin")
BLOBS = os.path.join(FW, "zigfw", "src", "blobs")
BT_PATCH = os.path.join(BLOBS, "bt_patch.bin")
SDP = os.path.join(BLOBS, "sdp_keyboard.bin")
BT_BLOB_START = 0x01025A6E
SDP_START, SDP_LEN = 0x01028F07, 508

SHA256 = {
    "zero2_v108.dat": "43a313564ac1125df1de9c5b47c393fb5ebfc4d9ff70790e519fb72e609da808",
    "zero2_v108.s1.plain.bin": "e661156ba9871167ab0ab7e40d05ee573a07581e5c5157c6e195ff3a5c4823b0",
    "bt_patch.bin": "73d2a159a27681a20dd45ab2cae2923f2cfa634e6b95f20e60c4288d54974283",
    "sdp_keyboard.bin": "0edceb664fc4ea2756e5e732276f90208fcdf0c62893ce07a57d1f6cb5643b1f",
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def decrypt(raw):
    """The Yichip application section of the .dat, decrypted (as the bootloader stores it)."""
    secs = c8.parse_image(raw)
    sec = next((s for s in secs if s["pid"] == PID and s["addr"] == BASE), None)
    if sec is None:
        raise SystemExit(f"no section for PID {PID:#06x} at {BASE:#x}: {secs}")
    plain = c8.decrypt_section(raw, sec, c8.CIPHERS["yichip"])
    if len(plain) != sec["payload_len"]:
        raise SystemExit("section not fully decryptable")
    return bytes(plain)


def bt_blob(img):
    """Bytes from 0x01025a6e through the last `AA 55` record (see firmware/docs/re-notes.md 5)."""
    p = BT_BLOB_START - BASE + 2
    if struct.unpack_from("<H", img, p)[0] != 0x55AA:
        raise SystemExit("BT blob: no record 0")
    p += 4 + struct.unpack_from("<H", img, p + 2)[0]
    while struct.unpack_from("<H", img, p)[0] == 0x55AA:
        p += 6 + struct.unpack_from("<H", img, p + 2)[0]
    return img[BT_BLOB_START - BASE:p]


def write(path, data):
    name = os.path.basename(path)
    if sha(data) != SHA256[name]:
        raise SystemExit(f"{name}: unexpected content (sha256 {sha(data)})")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "wb").write(data)
    print(f"  {os.path.relpath(path, FW)}  {len(data)} bytes  ok")


def main():
    if not os.path.exists(OFFICIAL):
        raise SystemExit(
            f"missing {os.path.relpath(OFFICIAL, FW)}\n"
            "Get the official 8BitDo Zero 2 firmware 1.08 (Yichip hardware, USB PID 0x9018), for example\n"
            "from 8BitDo's Firmware Updater, and save it there under that name.")
    raw = open(OFFICIAL, "rb").read()
    if sha(raw) != SHA256["zero2_v108.dat"]:
        raise SystemExit(f"{os.path.relpath(OFFICIAL, FW)} is not the expected firmware 1.08 (sha256 {sha(raw)})")
    print(f"  {os.path.relpath(OFFICIAL, FW)}  ok")
    img = decrypt(raw)
    write(PLAIN, img)
    write(BT_PATCH, bt_blob(img))
    write(SDP, img[SDP_START - BASE:SDP_START - BASE + SDP_LEN])


if __name__ == "__main__":
    main()
