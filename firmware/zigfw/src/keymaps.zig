//! Key maps as fixed-size binary records (layout: ../../tools/gen_keymap.py).
//!
//! Each of the MAX slots holds one key map. A slot comes from flash when the companion app has
//! written one there, otherwise from the firmware's built-in defaults (keymap_gen.zig, generated
//! from keymap.json), otherwise it is empty. A record edited from a built-in default remembers that
//! default's tag: when a later firmware brings a different default for the slot, the new default
//! wins (whoever changed the key map last).

const hw = @import("hw.zig");
const gen = @import("keymap_gen.zig");
const store = @import("store.zig");

pub const SIZE = gen.SIZE;
pub const MAX = 4;
pub const BUTTONS = 12;
pub const LAYERS = 3; // base + 2 shift layers
const MAGIC: u8 = 0x4B;
const VERSION: u8 = 1;
const OFF_BOOT = 2;
const OFF_LED = 3;
const OFF_NLAYERS = 4;
const OFF_SHIFT = 5;
const OFF_TAG = 7;
const OFF_ENTRIES = 32;
const ENTRY = 5;

/// Buttons in record order.
pub const order = [BUTTONS]hw.Button{ .start, .select, .x, .y, .right, .left, .down, .up, .l, .r, .b, .a };

pub var slots: [MAX][SIZE]u8 = @splat(@splat(0));
pub var present: [MAX]bool = @splat(false);

fn checksum(r: *const [SIZE]u8) u8 {
    var x: u8 = 0xA5;
    for (r[0 .. SIZE - 1]) |b| x ^= b;
    return x;
}

fn isButton(id: u8) bool {
    for (order) |b| {
        if (@intFromEnum(b) == id) return true;
    }
    return false;
}

pub fn valid(r: *const [SIZE]u8) bool {
    if (r[0] != MAGIC or r[1] != VERSION or r[SIZE - 1] != checksum(r)) return false;
    if (!isButton(r[OFF_BOOT]) or r[OFF_NLAYERS] > LAYERS - 1 or r[OFF_LED] & 7 == 0) return false;
    for (0..r[OFF_NLAYERS]) |l| {
        if (!isButton(r[OFF_SHIFT + l])) return false;
    }
    return true;
}

/// Tag of the built-in default of a slot (never 0), 0 when the slot has none.
fn defaultTag(slot: usize) u8 {
    if (slot >= gen.defaults.len) return 0;
    const c = gen.defaults[slot][SIZE - 1];
    return if (c == 0) 1 else c;
}

fn loadSlot(slot: usize) void {
    var r: [SIZE]u8 = undefined;
    if (store.readKeymap(slot, &r) and valid(&r) and r[OFF_TAG] == defaultTag(slot)) {
        slots[slot] = r;
        present[slot] = true;
    } else if (slot < gen.defaults.len) {
        slots[slot] = gen.defaults[slot];
        present[slot] = true;
    } else {
        present[slot] = false;
    }
}

pub fn load() void {
    for (0..MAX) |i| loadSlot(i);
}

/// Store a record written by the app. The firmware fills in the tag and the checksum.
pub fn save(slot: usize, r: *[SIZE]u8) bool {
    if (slot >= MAX) return false;
    r[OFF_TAG] = defaultTag(slot);
    r[SIZE - 1] = checksum(r);
    if (!valid(r)) return false;
    if (!store.writeKeymap(slot, r)) return false;
    slots[slot] = r.*;
    present[slot] = true;
    return true;
}

/// Drop the stored record of a slot: back to the built-in default (or empty).
pub fn reset(slot: usize) bool {
    if (slot >= MAX) return false;
    var blank: [SIZE]u8 = @splat(0xFF);
    const ok = store.writeKeymap(slot, &blank);
    loadSlot(slot);
    return ok;
}

// ---- accessors ----
pub fn boot(slot: usize) hw.Button {
    return @enumFromInt(slots[slot][OFF_BOOT]);
}
pub fn led(slot: usize) [3]bool {
    const v = slots[slot][OFF_LED];
    return .{ v & 1 != 0, v & 2 != 0, v & 4 != 0 };
}
/// Number of shift layers (0..2).
pub fn shiftLayers(slot: usize) usize {
    return slots[slot][OFF_NLAYERS];
}
/// Shift button of shift layer `l` (0-based).
pub fn shiftButton(slot: usize, l: usize) hw.Button {
    return @enumFromInt(slots[slot][OFF_SHIFT + l]);
}
/// Entry of button index `i` (see `order`) in layer `layer` (0 = base): modifier bits + 4 keys.
pub fn entry(slot: usize, layer: usize, i: usize) *const [ENTRY]u8 {
    return slots[slot][OFF_ENTRIES + (layer * BUTTONS + i) * ENTRY ..][0..ENTRY];
}
