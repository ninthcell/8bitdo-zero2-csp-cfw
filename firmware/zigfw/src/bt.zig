//! YC3121 Bluetooth core bring-up and IPC rings (reimplemented from the stock firmware 1.08).
//!
//! The BT protocol stack lives in the BT core's ROM. The application powers the core, loads a
//! code patch + configuration records (blob taken from the stock image), and then talks to it
//! through two byte rings in BT memory (0xC0000 + offset):
//!   M0 <- BT: descriptor 0xC4FF0, ring 0xC1C00..0xC1FFF
//!   M0 -> BT: descriptor 0xC4FF8, ring 0xC4C80..0xC4FE0
//! descriptor = { start: u16, end: u16 (inclusive), rd: u16, wr: u16 }, packet = type, op, len, data[len].

const hw = @import("hw.zig");

pub const BT_MEM: u32 = 0xC0000;
const BT_CTRL: u32 = 0xC8000;
const SYS_BTCTL: u32 = 0xF853C; // SYSCTRL + 0x3C: BT core power / run control
const DESC_RX: u32 = 0xC4FF0;
const DESC_TX: u32 = 0xC4FF8;
const WAKE_FLAG: u32 = 0xC4FE0 + 0xF;

const rom_lpm_bt_read: *const fn (u32) callconv(.c) u32 = @ptrFromInt(0x4D25); // BT low-power register `type`

pub const blob = @embedFile("blobs/bt_patch.bin");

fn delayUs(us: u32) void {
    hw.rom_delay_us(us);
}
fn delayMs(ms: u32) void {
    hw.rom_delay_ms(ms);
}

/// DMA "memcp" channel copy, as the stock loader does (channel 6).
fn dmaCopy(dst: u32, src: u32, len: u32) void {
    const ch: u32 = 0xF8800 + 6 * 0x100;
    hw.reg32(ch + 0).* = src;
    hw.reg32(ch + 4).* = dst;
    hw.reg32(ch + 8).* = (len << 16) | len;
    hw.reg8(ch + 0xF).* = 0x80;
    while (hw.reg32(ch + 0x10).* & 1 == 0) {}
}

fn clkOn(bit_: u5) void {
    const r = hw.reg32(hw.SYSCTRL_CLK_CLS);
    r.* &= ~(@as(u32, 1) << bit_);
}

/// stock 0x01024edc
fn regWrite(idx: u3, v: u32) void {
    clkOn(13);
    hw.reg8(BT_CTRL + 0x4C).* = @truncate(v);
    delayUs(1);
    hw.reg8(BT_CTRL + 0x4D).* = @truncate(v >> 8);
    delayUs(1);
    hw.reg8(BT_CTRL + 0x4E).* = @truncate(v >> 16);
    delayUs(1);
    hw.reg8(BT_CTRL + 0x4F).* = @truncate(v >> 24);
    delayUs(1);
    hw.reg8(BT_CTRL + 0x05).* = @as(u8, 1) << idx;
    delayMs(1);
}

fn rd16(b: []const u8, i: usize) u16 {
    return @as(u16, b[i]) | (@as(u16, b[i + 1]) << 8);
}

/// stock 0x010233b8
fn loadBlob() bool {
    var p: usize = 2;
    if (rd16(blob, p) != 0x55AA) return false;
    p += 2;
    clkOn(13);
    const n = rd16(blob, p);
    p += 2;
    hw.reg8(BT_CTRL + 0x24).* = 0;
    hw.reg8(BT_CTRL + 0x22).* = 0;
    hw.reg8(BT_CTRL + 0x23).* = 0x80;
    hw.reg8(0xF8E0C).* = 8;
    dmaCopy(BT_CTRL + 0x25, @intFromPtr(blob.ptr) + p, n);
    hw.reg8(BT_CTRL + 0x23).* = 0;
    hw.reg8(0xF8E0C).* = 0;
    p += n;
    while (p + 6 <= blob.len and rd16(blob, p) == 0x55AA) {
        const len = rd16(blob, p + 2);
        const addr = rd16(blob, p + 4);
        p += 6;
        dmaCopy(BT_MEM + addr, @intFromPtr(blob.ptr) + p, len);
        p += len;
    }
    return true;
}

pub const InitResult = enum(u32) { ok = 7, ready_timeout = 0x103, bad_blob = 0x106 };

/// stock 0x0101ee60 (bt power-up, patch load, start)
pub fn init(stage: *u32) InitResult {
    hw.reg8(SYS_BTCTL).* = 0x94;
    stage.* = 2;
    delayMs(10);
    hw.reg8(BT_CTRL + 0x10).* = 1;
    delayMs(1);
    var t: u32 = 0;
    while (hw.reg8(BT_CTRL + 0x43).* & 0x80 == 0) : (t += 1) {
        if (t > 200) return .ready_timeout;
        delayMs(1);
    }
    hw.reg8(BT_CTRL + 0x43).* &= ~@as(u8, 0x80);
    stage.* = 3;
    const ef = rom_lpm_bt_read(1);
    regWrite(1, ef | 0x00D0_0000);
    regWrite(0, 0x3084_CF0F);
    stage.* = 4;
    // clear BT memory windows (stock 0x01024284)
    var i: u32 = 0;
    while (i < 0x1000) : (i += 1) {
        hw.reg8(BT_MEM + i).* = 0;
        delayUs(1);
        hw.reg8(BT_MEM + 0x4000 + i).* = 0;
        delayUs(1);
    }
    stage.* = 5;
    if (!loadBlob()) return .bad_blob;
    stage.* = 6;
    hw.reg8(SYS_BTCTL).* = 0x9C;
    delayMs(100);
    return .ok;
}

/// Stop the BT core (back to the pre-run state of init: powered, halted).
pub fn halt() void {
    hw.reg8(SYS_BTCTL).* = 0x94;
}

// ---- IPC rings ----
const Ring = struct {
    desc: u32,
    fn get(self: Ring, off: u32) u16 {
        return @as(u16, hw.reg8(self.desc + off).*) | (@as(u16, hw.reg8(self.desc + off + 1).*) << 8);
    }
    fn set(self: Ring, off: u32, v: u16) void {
        hw.reg8(self.desc + off).* = @truncate(v);
        hw.reg8(self.desc + off + 1).* = @truncate(v >> 8);
    }
    fn next(self: Ring, i: u16) u16 {
        return if (i == self.get(2)) self.get(0) else i + 1;
    }
};
const rx = Ring{ .desc = DESC_RX };
const tx = Ring{ .desc = DESC_TX };

pub fn rxPending() bool {
    return rx.get(4) != rx.get(6);
}

/// Read one packet (type, op, len, data) into buf; returns bytes stored (3 + len, clipped to buf).
pub fn recv(buf: []u8) usize {
    if (!rxPending()) return 0;
    var r = rx.get(4);
    var hdr: [3]u8 = undefined;
    for (&hdr) |*h| {
        h.* = hw.reg8(BT_MEM + r).*;
        r = rx.next(r);
    }
    var n: usize = 0;
    for (hdr) |h| {
        if (n < buf.len) buf[n] = h;
        n += 1;
    }
    var k: usize = 0;
    while (k < hdr[2]) : (k += 1) {
        const v = hw.reg8(BT_MEM + r).*;
        r = rx.next(r);
        if (n < buf.len) buf[n] = v;
        n += 1;
    }
    rx.set(4, r);
    return @min(n, buf.len);
}

/// Free bytes in the M0 -> BT ring.
pub fn txFree() u32 {
    const start: u32 = tx.get(0);
    const end: u32 = tx.get(2);
    const rd: u32 = tx.get(4);
    const wr: u32 = tx.get(6);
    const size = end - start + 1;
    const used = if (wr >= rd) wr - rd else size - (rd - wr);
    return size - used - 1;
}

fn put(head: []const u8, data: []const u8) bool {
    if (txFree() < head.len + data.len) return false;
    var w = tx.get(6);
    for (head) |b| {
        hw.reg8(BT_MEM + w).* = b;
        w = tx.next(w);
    }
    for (data) |b| {
        hw.reg8(BT_MEM + w).* = b;
        w = tx.next(w);
    }
    tx.set(6, w); // publish the packet only once it is complete
    return true;
}

/// Command packet: type 1, op, u8 len, data (stock 0x0101eb50).
pub fn send(op: u8, data: []const u8) bool {
    return put(&[3]u8{ 1, op, @intCast(data.len) }, data);
}

/// Data packet: type 1, op, u16 len, data (stock 0x0101ec38) — ops 0xA0 (SDP), 0xB0 (HID).
pub fn sendData(op: u8, data: []const u8) bool {
    const n: u16 = @intCast(data.len);
    return put(&[4]u8{ 1, op, @truncate(n), @truncate(n >> 8) }, data);
}

// ---- events (BT -> M0, type 2) ----
pub const Event = struct {
    op: u8 = 0,
    len: u8 = 0,
    data: [255]u8 = undefined,

    pub fn payload(self: *const Event) []const u8 {
        return self.data[0..self.len];
    }
};

/// Take one packet off the BT -> M0 ring.
pub fn poll(ev: *Event) bool {
    var buf: [258]u8 = undefined;
    const n = recv(&buf);
    if (n < 3) return false;
    ev.op = buf[1];
    ev.len = buf[2];
    @memcpy(ev.data[0..ev.len], buf[3 .. 3 + @as(usize, ev.len)]);
    return true;
}

pub fn descSnapshot(out: *[16]u8) void {
    for (0..8) |i| out[i] = hw.reg8(DESC_RX + i).*;
    for (0..8) |i| out[8 + i] = hw.reg8(DESC_TX + i).*;
}
