//! Settings flash: the pairing the stock firmware also uses, so both firmwares share it.
//!
//!   0x0107E000  5 records of 28 bytes (own addr[6], peer addr[6], link key[16]); record 4 is
//!               the keyboard mode
//!               +140: key map used last (this firmware only; the stock firmware rewrites the
//!               first 140 bytes and so resets it)
//!   0x0107F000  BT core key table, 170 bytes
//!   0x0107B000, 0x0107A000, 0x01079000, 0x01078000  key map slots 0..3 written by the companion
//!               app (keymaps.zig); also unused by the stock firmware
//!   0x0107C000  battery runtime statistics of this firmware (runtime.zig); a sector the stock
//!               firmware does not use
//!
//! The application runs from this same QSPI flash, so the settings pages are reached with flash
//! commands, the way the stock firmware does it (read 0x0102393c, write 0x010239cc, erase ROM
//! 0x48b5, each wrapped by 0x01024fbc / 0x01024264 which clear and restore bit 7 of the QSPI
//! control register). Code that runs while the controller is busy with a command must not be
//! fetched from flash: the stock firmware preloads it into the cache (ROM 0x4405), here it simply
//! lives in RAM (section .data.ramfunc). Interrupts are always masked in this firmware.

const hw = @import("hw.zig");

pub const RECORDS_ADDR: u32 = 0x0107_E000;
pub const TABLE_ADDR: u32 = 0x0107_F000;
pub const STATS_ADDR: u32 = 0x0107_C000;
pub const KEYMAP_ADDR: u32 = 0x0107_B000; // slot n at KEYMAP_ADDR - n * 0x1000
pub const KEYMAP_SLOTS = 4;

fn keymapAddr(slot: usize) u32 {
    return KEYMAP_ADDR - @as(u32, @intCast(slot)) * 0x1000;
}
pub fn readKeymap(slot: usize, buf: []u8) bool {
    return slot < KEYMAP_SLOTS and read(keymapAddr(slot), buf);
}
pub fn writeKeymap(slot: usize, data: []const u8) bool {
    return slot < KEYMAP_SLOTS and program(keymapAddr(slot), data);
}
pub const RECORD_SIZE = 28;
pub const KEYBOARD_RECORD = 4;
pub const TABLE_SIZE = 170;

/// RAM copies, filled by `load`.
pub var records: [5 * RECORD_SIZE + 4]u8 = @splat(0xFF);
const KEYMAP_OFFSET = 5 * RECORD_SIZE;
pub var key_table: [TABLE_SIZE]u8 = @splat(0);

pub fn record() *[RECORD_SIZE]u8 {
    return records[KEYBOARD_RECORD * RECORD_SIZE ..][0..RECORD_SIZE];
}

/// Key map used last (0xFF when never stored).
pub fn keymap() u8 {
    return records[KEYMAP_OFFSET];
}
pub fn setKeymap(i: u8) bool {
    records[KEYMAP_OFFSET] = i;
    return saveRecords();
}

/// A host is stored when the peer address is neither erased nor zero.
pub fn paired() bool {
    var all_ff = true;
    var all_00 = true;
    for (record()[6..12]) |b| {
        if (b != 0xFF) all_ff = false;
        if (b != 0x00) all_00 = false;
    }
    return !all_ff and !all_00;
}

pub fn load() bool {
    const a = read(RECORDS_ADDR, &records);
    const b = read(TABLE_ADDR, &key_table);
    if (!a) records = @splat(0xFF);
    if (!b) key_table = @splat(0);
    return a and b;
}

pub fn saveRecords() bool {
    return program(RECORDS_ADDR, &records);
}

pub fn saveKeyTable() bool {
    return program(TABLE_ADDR, &key_table);
}

/// Battery runtime statistics (runtime.zig).
pub const Stats = extern struct {
    magic: u8 = MAGIC,
    /// 1 = `since_full_min` really counts from a full charge.
    cycle_valid: u8 = 0,
    /// Minutes on battery since the last full charge.
    since_full_min: u16 = 0,
    /// Learned: minutes a full battery lasts, 0xFFFF = not known yet.
    full_runtime_min: u16 = 0xFFFF,

    const MAGIC: u8 = 0xB7;
};
pub var stats: Stats = .{};

pub fn loadStats() void {
    var raw: [@sizeOf(Stats)]u8 = undefined;
    if (read(STATS_ADDR, &raw) and raw[0] == Stats.MAGIC) {
        stats = @as(*align(1) const Stats, @ptrCast(&raw)).*;
    } else {
        stats = .{};
    }
}

pub fn saveStats() bool {
    const raw: *const [@sizeOf(Stats)]u8 = @ptrCast(&stats);
    return program(STATS_ADDR, raw);
}

// ---- QSPI controller ----
const QSPI: u32 = 0xF8800;
const QSPI_TX: u32 = QSPI + 0x00; // command buffer address
const QSPI_RX: u32 = QSPI + 0x04; // receive buffer address
const QSPI_LEN: u32 = QSPI + 0x08; // [23:16] command length, [15:0] receive length
const QSPI_START: u32 = QSPI + 0x0F;
const QSPI_STATUS: u32 = QSPI + 0x10; // [0] done
const QSPI_CTRL: u32 = QSPI + 0x1C; // [23:16] read opcode, [7] cleared around flash commands

var tx: [8]u8 align(4) = @splat(0);

/// Stock 0x01025110: set or clear bit 7 of the control register.
noinline fn ramCtrlBit7(on: u32) linksection(".data.ramfunc") callconv(.c) void {
    const ctrl = hw.reg32(QSPI_CTRL);
    if (on != 0) ctrl.* |= 0x80 else ctrl.* &= ~@as(u32, 0x80);
}

/// Stock 0x0102393c, with the bit-7 bracket of 0x01025018 folded in.
noinline fn ramRead(addr: u32, len: u32, buf: [*]u8) linksection(".data.ramfunc") callconv(.c) u32 {
    const ctrl = hw.reg32(QSPI_CTRL);
    const entry = ctrl.*;
    ctrl.* = entry & ~@as(u32, 0x80);
    const saved = ctrl.*;
    const opcode: u32 = (saved >> 16) & 0xFF;
    const t: [*]volatile u8 = @ptrCast(&tx);
    t[0] = @truncate(opcode);
    t[1] = @truncate(addr >> 16);
    t[2] = @truncate(addr >> 8);
    t[3] = @truncate(addr);
    t[4] = 0;
    // dual / quad I/O reads carry one mode byte after the address
    const tx_len: u32 = if (opcode == 0xBB or opcode == 0xE7 or opcode == 0xEB) 5 else 4;
    ctrl.* = saved & 0xFCFF_CFFF;
    hw.reg32(QSPI_TX).* = @intFromPtr(t);
    hw.reg32(QSPI_RX).* = @intFromPtr(buf);
    hw.reg32(QSPI_LEN).* = (tx_len << 16) | len;
    hw.reg8(QSPI + 0x0C).* = 0;
    const start = hw.reg8(QSPI_START);
    start.* = 0x20;
    start.* = start.* & 0xDF;
    start.* = 0x80;
    var ok: u32 = 1;
    var n: u32 = 0;
    while (hw.reg32(QSPI_STATUS).* & 1 == 0) {
        n += 1;
        if (n > 0x10000) {
            ok = 0;
            break;
        }
    }
    ctrl.* = saved;
    ctrl.* = entry;
    return ok;
}

// Called through pointers kept in RAM: a direct call from flash to RAM is out of BL range.
var ram_ctrl_bit7: *const fn (u32) callconv(.c) void = &ramCtrlBit7;
var ram_read: *const fn (u32, u32, [*]u8) callconv(.c) u32 = &ramRead;

fn vol(comptime T: type, p: *T) T {
    return @as(*volatile T, p).*;
}

fn read(addr: u32, buf: []u8) bool {
    return vol(@TypeOf(ram_read), &ram_read)(addr, buf.len, buf.ptr) != 0;
}

// ---- mask ROM flash services used by the stock write path ----
const rom_header: *const fn ([*]u8, u32, u32) callconv(.c) void = @ptrFromInt(0x47E5); // opcode + 24-bit address
const rom_write_enable: *const fn () callconv(.c) u32 = @ptrFromInt(0x47D1);
const rom_send: *const fn ([*]u8, u32) callconv(.c) u32 = @ptrFromInt(0x468D);
const rom_wait_ready: *const fn () callconv(.c) u32 = @ptrFromInt(0x4741);
const rom_erase_sector: *const fn (u32) callconv(.c) u32 = @ptrFromInt(0x48B5);

var page: [260]u8 align(4) = @splat(0);

/// Erase the settings sector at `addr`, write `data` (at most one 256-byte page) and read it back.
fn program(addr: u32, data: []const u8) bool {
    // Only these settings sectors may ever be erased by this firmware.
    var allowed = addr == RECORDS_ADDR or addr == TABLE_ADDR or addr == STATS_ADDR;
    for (0..KEYMAP_SLOTS) |s| {
        if (addr == keymapAddr(s)) allowed = true;
    }
    if (!allowed) return false;
    if (data.len > 256) return false;

    const ctrl_bit7 = hw.reg32(QSPI_CTRL).* & 0x80;
    const set_bit7 = vol(@TypeOf(ram_ctrl_bit7), &ram_ctrl_bit7);
    set_bit7(0);
    _ = rom_erase_sector(addr);
    var ok = false;
    rom_header(&page, 0x02, addr); // page program
    for (data, 0..) |b, i| page[4 + i] = b;
    if (rom_write_enable() != 0 and rom_send(&page, data.len + 4) != 0 and rom_wait_ready() != 0) ok = true;
    set_bit7(ctrl_bit7);
    if (!ok) return false;

    var back: [256]u8 = undefined;
    if (!read(addr, back[0..data.len])) return false;
    for (data, 0..) |b, i| {
        if (back[i] != b) return false;
    }
    return true;
}
