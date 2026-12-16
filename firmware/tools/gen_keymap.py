#!/usr/bin/env python3
"""Generate zigfw/src/keymap_gen.zig from keymap.json: the firmware's built-in (default) key maps.

  python -I tools/gen_keymap.py

A key map is one fixed-size binary record. The firmware keeps the built-in ones as defaults, the
companion app reads and writes the same records over Bluetooth, and edited ones are stored in
flash (zigfw/src/keymaps.zig). Layout (SIZE = 213 bytes):

   0  magic 'K' (0x4B)
   1  version (1)
   2  boot button (id below): held at power-on to select this key map
   3  LED colour, bit 0 red, bit 1 green, bit 2 blue
   4  number of shift layers (0..2)
   5  shift button of layer 1, 6 shift button of layer 2 (0xFF = none)
   7  tag of the built-in default this record was edited from (set by the firmware)
   8  name length, 9..31 name (UTF-8, at most 23 bytes)
  32  3 layers (base, layer 1, layer 2) x 12 buttons x 5 bytes: modifier bits, key 1..4
      (HID usages, 0 = none); buttons in the order START SELECT X Y RIGHT LEFT DOWN UP L R B A
 212  checksum: 0xA5 xor all bytes before it

Button ids: START 0, SELECT 3, X 4, Y 5, RIGHT 6, LEFT 7, DOWN 8, UP 9, L 10, R 11, B 12, A 13.
"""
import json
import os

FW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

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


def usage(name):
    """HID keyboard usage of a key name from keymap.json."""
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


def keys_for(button, spec):
    """Usages of a button: modifiers (any number) plus 1-4 keys."""
    codes = [usage(k) for k in spec["keys"]]
    keys = [c for c in codes if not 0xE0 <= c <= 0xE7]
    if not codes or len(keys) > 4:
        raise ValueError(f"{button}: 1-4 keys allowed")
    if any(c == 0 or c > 0xE7 for c in codes):
        raise ValueError(f"{button}: unsupported usage(s) {[hex(c) for c in codes]}")
    return codes


def load_keymaps(path):
    """keymap.json -> list of key maps ({name, label, boot, led, buttons, layers})."""
    return json.load(open(path, encoding="utf-8"))["keymaps"]

ORDER = ["START", "SELECT", "X", "Y", "RIGHT", "LEFT", "DOWN", "UP", "L", "R", "B", "A"]
BUTTON_ID = {"START": 0, "SELECT": 3, "X": 4, "Y": 5, "RIGHT": 6, "LEFT": 7, "DOWN": 8, "UP": 9,
             "L": 10, "R": 11, "B": 12, "A": 13}
# red, green, blue; plain red is kept for charging, power-off and failures
LED = {"green": 0b010, "blue": 0b100, "cyan": 0b110, "yellow": 0b011, "magenta": 0b101, "white": 0b111}
SIZE, MAX_KEYMAPS, MAX_LAYERS, NAME_MAX = 213, 4, 2, 23


def entries(where, buttons):
    out = bytearray()
    for name in ORDER:
        mod, keys = 0, []
        if name in buttons:
            for c in keys_for(f"{where}.{name}", buttons[name]):
                if 0xE0 <= c <= 0xE7:
                    mod |= 1 << (c - 0xE0)
                elif c:
                    keys.append(c)
        out += bytes([mod] + keys + [0] * (4 - len(keys)))
    return out


def record(km):
    if km["led"] not in LED:
        raise SystemExit(f"{km['name']}: led must be one of {sorted(LED)}")
    layers = km.get("layers", [])
    if len(layers) > MAX_LAYERS:
        raise SystemExit(f"{km['name']}: at most {MAX_LAYERS} layers")
    shifts = [l["shift"] for l in layers]
    if len(set(shifts)) != len(shifts) or any(s not in BUTTON_ID for s in shifts):
        raise SystemExit(f"{km['name']}: each layer needs its own shift button")
    for where, buttons in [("base", km["buttons"])] + [(l["shift"], l["buttons"]) for l in layers]:
        bad = (set(buttons) - set(ORDER)) | (set(buttons) & set(shifts))
        if bad:
            raise SystemExit(f"{km['name']} ({where}): unknown or shift buttons {bad}")
    name = km.get("label", km["name"]).encode("utf-8")
    if len(name) > NAME_MAX:
        raise SystemExit(f"{km['name']}: label longer than {NAME_MAX} bytes in UTF-8")
    r = bytearray([0x4B, 1, BUTTON_ID[km["boot"]], LED[km["led"]], len(layers)])
    r += bytes([BUTTON_ID[s] for s in shifts] + [0xFF] * (MAX_LAYERS - len(shifts)))
    r += bytes([0, len(name)]) + name + bytes(NAME_MAX - len(name))
    r += entries(km["name"], km["buttons"])
    for i in range(MAX_LAYERS):
        r += entries(f"{km['name']}.{shifts[i]}", layers[i]["buttons"]) if i < len(layers) else bytes(60)
    x = 0xA5
    for b in r:
        x ^= b
    r.append(x)
    assert len(r) == SIZE
    return bytes(r)


def main():
    kms = load_keymaps(os.path.join(FW, "keymap.json"))
    if not 1 <= len(kms) <= MAX_KEYMAPS:
        raise SystemExit(f"1 to {MAX_KEYMAPS} key maps")
    boots = [km["boot"] for km in kms]
    if len(set(boots)) != len(boots) or any(b not in BUTTON_ID or b in ("START", "SELECT") for b in boots):
        raise SystemExit("each key map needs its own boot button (not START or SELECT)")
    lines = ["//! Generated by tools/gen_keymap.py from keymap.json. Do not edit.",
             "//! Built-in key maps as binary records; the layout is described in tools/gen_keymap.py.", "",
             f"pub const SIZE = {SIZE};", "",
             f"pub const defaults = [{len(kms)}][SIZE]u8{{"]
    for km in kms:
        r = record(km)
        lines.append(f"    .{{ // {km['name']}: {km.get('label', '')}")
        for i in range(0, SIZE, 20):
            lines.append("        " + " ".join(f"0x{b:02x}," for b in r[i:i + 20]))
        lines.append("    },")
    lines.append("};")
    out = os.path.join(FW, "zigfw", "src", "keymap_gen.zig")
    open(out, "w", encoding="utf-8", newline="\n").write("\n".join(lines) + "\n")
    print(f"wrote {out}: {', '.join(km['name'] for km in kms)}")


if __name__ == "__main__":
    main()
