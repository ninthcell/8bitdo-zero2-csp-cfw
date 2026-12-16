//! 8BitDo Zero 2 (YC3121) firmware: a Bluetooth keyboard remote (Clip Studio Paint, e-book
//! reader, or any key map the companion app stores), nothing else.
//!
//! Behaviour
//!   START (power key)        power on; reconnects to the paired host
//!   START held 2.5 s         power off (battery supply is cut)
//!   SELECT held 3 s          pairing mode (fast blink): visible to new hosts
//!   A / B held at power-on   select the key map (keymap.json); otherwise the one used last
//!   L + R held 1 s           app link on (white blink x2) / off (x1): the companion app can
//!                            connect over Bluetooth LE (GATT FF10/FF13: battery, key map). The
//!                            keyboard link drops for a moment; off by itself after 3 minutes
//!                            without the app
//!   shift buttons            a key map can make buttons (CSP: L, R) switch the others to a
//!                            second set of keys while held
//!   SELECT + START held 1 s  USB update mode (bootloader, USB 2dc8:3208)
//!   no input for 2 hours     power off
//!   host not reachable       power off after ~60 s of trying
//!   USB power while off      charging only (red = charging, green = full); START starts the pad
//!   LED while running        short blink in the key map's colour = connecting, off = connected,
//!                            red x3 = powering off
//!   nothing paired yet       starts in pairing mode
//!
//! Structure: hw.zig (registers, pins, ROM services, bootloader entry), bt.zig (BT core bring-up
//! and IPC rings), store.zig (settings flash: pairing, key maps, statistics), keymaps.zig (key
//! map records: from flash or the built-in ones in keymap_gen.zig, generated from ../keymap.json),
//! battery.zig (battery voltage), runtime.zig (remaining battery time). The Bluetooth command
//! sequence is the stock firmware's keyboard mode (1.08, 0x0101a5c0); see ../docs/re-notes.md.
//! A packet log is kept in RAM at 0x28000 (tools/iplog_dump.py + iplog_resync.py after entering
//! update mode without a power cycle).

const std = @import("std");
const hw = @import("hw.zig");
const bt = @import("bt.zig");
const store = @import("store.zig");
const battery = @import("battery.zig");
const runtime = @import("runtime.zig");
const keymaps = @import("keymaps.zig");

pub const panic = std.debug.no_panic;

const TICK_MS = 5;
const IDLE_OFF_MS = 2 * 60 * 60 * 1000;
const RECONNECT_EVERY_MS = 4000;
const RECONNECT_TRIES = 15;
const POWER_OFF_HOLD_MS = 2500;
const UPDATE_HOLD_MS = 1000;
const PAIRING_HOLD_MS = 3000;
const SAVE_DELAY_MS = 1000;

/// Power options. Each can be switched off on its own if it misbehaves.
const power = struct {
    /// Stop the CPU core between ticks (WFI, woken by SysTick) instead of busy-waiting.
    const cpu_sleep = true;
    /// Gate the clocks of blocks this firmware never uses: the stock set (CRC, USB, RSA, UART)
    /// plus SHA. The USB clock is switched back on before entering the bootloader.
    const gate_clocks = true;
    const gated: u32 = (1 << 2) | (1 << 3) | (1 << 6) | (1 << 9) | (1 << 14);
    /// Once connected, turn page scan off (op 0x02 = 0): nobody needs to find or page the pad
    /// then. It is turned back on when the link is lost.
    const scan_off_when_connected = true;
};

/// Bluetooth LE side channel for the companion app (../../app). The BT core is dual mode: next
/// to the keyboard link it serves the GATT service FF10 with one characteristic FF13 (write +
/// notify) that the stock firmware registers too.
///   visibility command 0x02, bit 2   starts LE advertising (about 9 per second), but only when
///                                    it is sent before the keyboard link is up. Once started it
///                                    cannot be stopped or slowed down by any command found so
///                                    far (clearing the bit, 0x39). So the app link is a property
///                                    of the session: switching it restarts the BT core, with
///                                    the bit set from the start or not at all.
///   event 0x02                       LE central connected
///   event 0x05                       LE central disconnected
///   event 0x08 [handle u16, data]    the central wrote a characteristic or its CCCD
///   command 0x09 [handle u16, data]  notify
/// Key maps (records of keymaps.SIZE bytes, layout in tools/gen_keymap.py) travel in pieces:
///   app [2, slot]                 pad notifies [2, slot, offset, 16 bytes]... then [2, slot, 0xFF];
///                                 [2, slot, 0xFE] when the slot is empty
///   app [3, slot, offset, bytes]  piece of a new record, any order, into a staging buffer
///   app [4, slot]                 check and store the staged record: pad notifies [4, slot, ok]
///   app [5, slot]                 back to the built-in key map: pad notifies [5, slot, ok]
///   app [6, slot]                 use this key map now (and at the next power-on): the LED shows
///                                 its colour for a moment and the pad notifies a status
/// Messages (first byte = type): the app writes [1] to ask for the status, the pad notifies
/// [1, version, battery mV u16, percent, flags, key map, slots in use (bit mask), raw u16, cal500 u16, cal1000 u16,
/// minutes on u16, minutes left u16 (0xFFFF = not learned yet), minutes since full charge u16];
/// flags bit 0 = charging, bit 1 = USB power, bit 2 = the count since the full charge is valid.
const ble = struct {
    /// Visibility bit that starts LE advertising.
    const ADVERTISE: u8 = 4;
    /// Holding exactly L + R this long switches the app link on or off.
    const LINK_HOLD_MS = 1000;
    /// App link on, no app connected for this long and no button pressed for IDLE_MS: off again.
    const UNLINKED_OFF_MS = 3 * 60 * 1000;
    const IDLE_MS = 60 * 1000;
    const STATUS_EVERY_MS = 30 * 1000;
    const MSG_STATUS: u8 = 1;
    const MSG_READ: u8 = 2;
    const MSG_DATA: u8 = 3;
    const MSG_COMMIT: u8 = 4;
    const MSG_RESET: u8 = 5;
    const MSG_ACTIVATE: u8 = 6;
    const VERSION: u8 = 3;
    const NONE: u8 = 0xFF;
    const CHUNK = 16;

    var char_handle: u16 = 0;
    /// This session runs with the app link: advertising is on.
    var advertising = false;
    var linked = false;
    var want_status = false;
    /// Key map transfer state; the work is done from the main loop (`service`), not from the
    /// event handler.
    var stage: [keymaps.SIZE]u8 = @splat(0);
    var read_slot: u8 = NONE;
    var read_off: usize = 0;
    var commit_slot: u8 = NONE;
    var reset_slot: u8 = NONE;
    var activate_slot: u8 = NONE;

    fn onWrite(data: []const u8) void {
        if (data.len < 2) return;
        const h = @as(u16, data[0]) | @as(u16, data[1]) << 8;
        linked = true;
        if (h == char_handle + 1) { // CCCD: notifications switched on
            want_status = true;
            return;
        }
        if (h != char_handle or data.len < 3) return;
        const msg = data[2..];
        switch (msg[0]) {
            MSG_STATUS => want_status = true,
            MSG_READ => if (msg.len >= 2) {
                read_slot = msg[1];
                read_off = 0;
            },
            MSG_DATA => if (msg.len > 3) {
                const off: usize = msg[2];
                const bytes = msg[3..];
                if (off + bytes.len <= stage.len) @memcpy(stage[off..][0..bytes.len], bytes);
            },
            MSG_COMMIT => if (msg.len >= 2) {
                commit_slot = msg[1];
            },
            MSG_RESET => if (msg.len >= 2) {
                reset_slot = msg[1];
            },
            MSG_ACTIVATE => if (msg.len >= 2) {
                activate_slot = msg[1];
            },
            else => {},
        }
    }

    fn notify(payload: []const u8) void {
        var m: [22]u8 = undefined;
        std.mem.writeInt(u16, m[0..2], char_handle, .little);
        @memcpy(m[2..][0..payload.len], payload);
        cmd(0x09, m[0 .. 2 + payload.len], 50);
        if (last_ack == 0x09 and last_status != 0) linked = false; // nobody is listening
    }

    /// One step of key map work per call.
    fn service() void {
        if (commit_slot != NONE) {
            const slot = commit_slot;
            commit_slot = NONE;
            const ok = keymaps.save(slot, &stage);
            if (ok) held_layer = @splat(0);
            notify(&[_]u8{ MSG_COMMIT, slot, @intFromBool(ok) });
        } else if (reset_slot != NONE) {
            const slot = reset_slot;
            reset_slot = NONE;
            const ok = keymaps.reset(slot);
            held_layer = @splat(0);
            if (!keymaps.present[active]) active = 0;
            notify(&[_]u8{ MSG_RESET, slot, @intFromBool(ok) });
        } else if (activate_slot != NONE) {
            const slot = activate_slot;
            activate_slot = NONE;
            if (slot < keymaps.MAX and keymaps.present[slot]) {
                active = slot;
                held_layer = @splat(0);
                if (store.keymap() != slot) _ = store.setKeymap(slot);
                ledMode(true); // the main loop switches it off again
                hw.rom_delay_ms(300);
            }
            want_status = true;
        } else if (read_slot != NONE) {
            const slot = read_slot;
            if (slot >= keymaps.MAX or !keymaps.present[slot]) {
                read_slot = NONE;
                notify(&[_]u8{ MSG_READ, slot, 0xFE });
            } else if (read_off >= keymaps.SIZE) {
                read_slot = NONE;
                notify(&[_]u8{ MSG_READ, slot, 0xFF });
            } else {
                const n = @min(CHUNK, keymaps.SIZE - read_off);
                var p: [3 + CHUNK]u8 = undefined;
                p[0] = MSG_READ;
                p[1] = slot;
                p[2] = @intCast(read_off);
                @memcpy(p[3..][0..n], keymaps.slots[slot][read_off..][0..n]);
                notify(p[0 .. 3 + n]);
                read_off += n;
            }
        }
    }

    fn sendStatus(minutes: u32) void {
        const b = battery.read();
        const lv = hw.pins();
        var flags: u8 = 0;
        if (hw.reg32(hw.SYSCTRL_STATUS).* & (1 << 28) != 0) flags |= 1;
        if (usbPresent(lv)) flags |= 2;
        if (store.stats.cycle_valid != 0) flags |= 4;
        var m: [22]u8 = undefined;
        std.mem.writeInt(u16, m[0..2], char_handle, .little);
        m[2] = MSG_STATUS;
        m[3] = VERSION;
        std.mem.writeInt(u16, m[4..6], b.mv, .little);
        m[6] = battery.percent(b.mv);
        m[7] = flags;
        m[8] = active;
        m[9] = 0;
        for (keymaps.present, 0..) |p, i| {
            if (p) m[9] |= @as(u8, 1) << @intCast(i);
        }
        std.mem.writeInt(u16, m[10..12], b.raw, .little);
        std.mem.writeInt(u16, m[12..14], battery.cal_lo, .little);
        std.mem.writeInt(u16, m[14..16], battery.cal_hi, .little);
        std.mem.writeInt(u16, m[16..18], @truncate(minutes), .little);
        std.mem.writeInt(u16, m[18..20], runtime.remainingMin(m[6]), .little);
        std.mem.writeInt(u16, m[20..22], store.stats.since_full_min, .little);
        cmd(0x09, &m, 50);
        if (last_ack == 0x09 and last_status != 0) linked = false; // nobody is listening
        want_status = false;
    }
};

// ---- image head: entry + exception trampolines at the offsets the bootloader forwards to ----
comptime {
    asm (
        \\ .section .entry, "ax", %progbits
        \\ .syntax unified
        \\ .thumb
        \\ .global _entry
        \\ .type _entry, %function
        \\ .thumb_func
        \\ _entry:
        \\   b _reset
        \\   nop
        \\ .org 0x04
        \\   b _fault
        \\ .org 0x0a
        \\   b _fault
        \\ .org 0x10
        \\   b _fault
        \\ .org 0x16
        \\   b _fault
        \\ .org 0x1c
        \\ .rept 32
        \\   b _fault
        \\   nop
        \\ .endr
        \\ .thumb_func
        \\ _reset:
        \\   ldr r0, =_stack_top
        \\   mov sp, r0
        \\   ldr r0, =zigMain
        \\   bx r0
        \\ .thumb_func
        \\ _fault:
        \\   @ save the exception frame (r0-r3, r12, lr, pc, xpsr + 8 more words) and IPSR
        \\   mov r0, sp
        \\   ldr r1, =0x00029F40
        \\   movs r2, #16
        \\ 1:
        \\   ldr r3, [r0]
        \\   str r3, [r1]
        \\   adds r0, #4
        \\   adds r1, #4
        \\   subs r2, #1
        \\   bne 1b
        \\   mrs r3, ipsr
        \\   str r3, [r1]
        \\   ldr r3, =0x544C4146
        \\   str r3, [r1, #4]
        \\   @ leave handler mode: return to thread mode at zigFault (the bootloader's USB needs
        \\   @ interrupts, which stay blocked if we jump there from inside the fault handler)
        \\   ldr r0, =_stack_top
        \\   mov sp, r0
        \\   sub sp, #32
        \\   ldr r0, =zigFault
        \\   movs r1, #1
        \\   bics r0, r1
        \\   str r0, [sp, #24]
        \\   ldr r0, =0x01000000
        \\   str r0, [sp, #28]
        \\   ldr r0, =0xFFFFFFF9
        \\   bx r0
        \\ .ltorg
    );
}

extern var _data_start: u8;
extern var _data_end: u8;
extern const _data_load: u8;
extern var _bss_start: u8;
extern var _bss_end: u8;

fn initMemory() void {
    const ds: [*]u8 = @ptrCast(&_data_start);
    const dl: [*]const u8 = @ptrCast(&_data_load);
    const n = @intFromPtr(&_data_end) - @intFromPtr(&_data_start);
    for (0..n) |i| ds[i] = dl[i];
    const bs: [*]u8 = @ptrCast(&_bss_start);
    const m = @intFromPtr(&_bss_end) - @intFromPtr(&_bss_start);
    for (0..m) |i| bs[i] = 0;
}

// ---- packet log: header at 0x28000, entries (dir, type, op, len u16, data[<=64]) from +0x20 ----
const LOG: u32 = 0x0002_8000;
const LOG_DATA: u32 = LOG + 0x20;
const LOG_SIZE: u32 = 0x1E00; // the bootloader can only read RAM 0x28000..0x29FFF back
fn lw(off: u32) *volatile u32 {
    return @ptrFromInt(LOG + off);
}
fn logInit() void {
    lw(4).* = 0x474F_4C5A; // "ZLOG"
    lw(8).* = 0; // bytes used
    lw(12).* = 0; // entries
    lw(16).* = 0; // dropped
    lw(20).* = 0; // last stage / reason
    lw(24).* = 0; // connected
}
fn logPkt(dir: u8, t: u8, op: u8, data: []const u8) void {
    const keep: u32 = @min(data.len, 64);
    const off = lw(8).*;
    if (off + 5 + keep > LOG_SIZE) {
        lw(16).* += 1;
        return;
    }
    const d: [*]volatile u8 = @ptrFromInt(LOG_DATA + off);
    d[0] = dir;
    d[1] = t;
    d[2] = op;
    d[3] = @truncate(data.len);
    d[4] = @truncate(data.len >> 8);
    for (0..keep) |i| d[5 + i] = data[i];
    lw(8).* = off + 5 + keep;
    lw(12).* += 1;
}

// ---- constants captured from the stock firmware on this pad ----
const op04_payload = [14]u8{ 0x38, 0x30, 0x45, 0x4C, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
const ble_addr = [6]u8{ 0xA3, 0x5E, 0xE8, 0xD8, 0x17, 0xE4 };
const default_bt_addr = [6]u8{ 0xB2, 0x1E, 0xF0, 0xD8, 0x17, 0xE4 };
const cod_keyboard = [3]u8{ 0x40, 0x25, 0x00 };
const a1_payload = [8]u8{ 0x7F, 0xFD, 0x89, 0xFA, 0x98, 0x1D, 0x59, 0x87 };
const gatt_service = [17]u8{ 0x10, 0xFB, 0x34, 0x9B, 0x5F, 0x80, 0x00, 0x00, 0x80, 0x00, 0x10, 0x00, 0x00, 0x10, 0xFF, 0x00, 0x00 };
const gatt_char = [20]u8{ 0x18, 0x10, 0xFB, 0x34, 0x9B, 0x5F, 0x80, 0x00, 0x00, 0x80, 0x00, 0x10, 0x00, 0x00, 0x13, 0xFF, 0x00, 0x00, 0x01, 0x00 };
const sdp_keyboard = @embedFile("blobs/sdp_keyboard.bin");
const name = "8BitDo Zero 2 gamepad";

// ---- BT link ----
var connected = false;
var last_ack: u16 = 0xFFFF;
/// Set when the BT core handed us a new link key / key table that is not in flash yet.
var record_dirty = false;
var table_dirty = false;
var dirty_ms: u32 = 0;

var last_handle: u16 = 0;
var last_status: u8 = 0;

fn handle(ev: *const bt.Event) void {
    logPkt('R', 2, ev.op, ev.payload());
    switch (ev.op) {
        0x06 => if (ev.len >= 1) {
            last_ack = ev.data[0];
            last_status = if (ev.len >= 2) ev.data[1] else 0;
        },
        0x02 => ble.linked = true, // LE central connected
        0x05 => ble.linked = false, // LE central gone
        0x08 => ble.onWrite(ev.payload()),
        0xB2 => connected = true, // HID channel up (after pairing / reconnect)
        0x09 => connected = false, // standby: no link (also the first event after start)
        0x29 => if (ev.len >= 2) { // handle of the GATT service / characteristic just added
            last_handle = @as(u16, ev.data[0]) | @as(u16, ev.data[1]) << 8;
        },
        0xB5 => if (ev.len == store.RECORD_SIZE) { // paired: own addr, peer addr, link key
            @memcpy(store.record(), ev.data[0..store.RECORD_SIZE]);
            record_dirty = true;
            dirty_ms = 0;
        },
        0x0D => if (ev.len == store.TABLE_SIZE) { // the core's key table changed
            @memcpy(&store.key_table, ev.data[0..store.TABLE_SIZE]);
            table_dirty = true;
            dirty_ms = 0;
        },
        else => {},
    }
    lw(24).* = @intFromBool(connected);
}

fn pump() void {
    var ev: bt.Event = .{};
    while (bt.poll(&ev)) handle(&ev);
}

fn waitAck(op: u8, ms: u32) void {
    last_ack = 0xFFFF;
    var t: u32 = 0;
    while (t < ms and last_ack != op) : (t += 1) {
        pump();
        hw.rom_delay_ms(1);
    }
}

/// Send a command (8-bit length) and wait up to `ms` for its 0x06 acknowledge.
fn cmd(op: u8, data: []const u8, ms: u32) void {
    var t: u32 = 0;
    while (!bt.send(op, data)) : (t += 1) {
        if (t > 100) return;
        pump();
        hw.rom_delay_ms(1);
    }
    logPkt('T', 1, op, data);
    waitAck(op, ms);
}

/// Same for the 16-bit-length data channel (SDP record).
fn cmdData(op: u8, data: []const u8, ms: u32) void {
    var t: u32 = 0;
    while (!bt.sendData(op, data)) : (t += 1) {
        if (t > 100) return;
        pump();
        hw.rom_delay_ms(1);
    }
    logPkt('D', 1, op, data);
    waitAck(op, ms);
}

fn reconnect() void {
    if (!store.paired()) return;
    const rec = store.record();
    var p: [24]u8 = undefined;
    @memcpy(p[0..6], rec[6..12]);
    p[6] = 0xC0; // 0x12C0, as the stock firmware sends
    p[7] = 0x12;
    @memcpy(p[8..24], rec[12..28]);
    cmd(0xB1, &p, 200);
}

/// Write a new pairing to flash (stock 0x0101ffc8 / 0x0101ffac). Red flash if it fails.
fn savePairing() void {
    var status: [2]u8 = .{ 0xFF, 0xFF };
    if (record_dirty) status[0] = @intFromBool(store.saveRecords());
    if (table_dirty) status[1] = @intFromBool(store.saveKeyTable());
    record_dirty = false;
    table_dirty = false;
    logPkt('S', 0, 0, &status);
    if (status[0] == 0 or status[1] == 0) {
        leds(true, false, false);
        hw.rom_delay_ms(1000);
        leds(false, false, false);
    }
}

/// Stock keyboard-mode configuration sequence (0x0101a5c0 .. 0x0101a6d2 + 0x0101fd72).
fn configure(visibility: u8) void {
    const own: []const u8 = if (store.paired()) store.record()[0..6] else &default_bt_addr;
    cmd(0x04, &op04_payload, 300);
    cmd(0x01, &ble_addr, 300);
    cmd(0x00, own, 300);
    cmd(0x0C, &[_]u8{1}, 300);
    cmd(0x15, &cod_keyboard, 300);
    cmd(0x39, &[_]u8{ 0xC8, 0x00 }, 300);
    cmd(0x79, &[_]u8{ 0x00, 0x04 }, 300);
    cmdData(0xA0, sdp_keyboard, 500);
    cmd(0xA1, &a1_payload, 300);
    cmd(0xA2, &[_]u8{ 0, 0, 0 }, 300);
    var nm: [31]u8 = @splat(0);
    @memcpy(nm[0..name.len], name);
    cmd(0x03, &nm, 300);
    // stock: zero the table if any entry index byte is > 5
    const tbl: []const u8 = &store.key_table;
    var ok = true;
    for ([_]usize{ 0, 0x22, 0x44, 0x66, 0x88 }) |i| {
        if (tbl[i] > 5) ok = false;
    }
    const zeros: [170]u8 = @splat(0);
    cmd(0x26, if (ok) tbl else &zeros, 300);
    cmd(0x02, &[_]u8{visibility}, 300);
    cmd(0x76, &[_]u8{}, 300);
    cmd(0x77, &gatt_service, 100);
    cmd(0x78, &gatt_char, 100);
    ble.char_handle = last_handle;
    cmd(0x42, &[_]u8{2}, 300);
    cmd(0x02, &[_]u8{visibility}, 300);
}

/// Wait one tick. With `power.cpu_sleep` the core sleeps until SysTick fires (interrupts stay
/// masked: a pending SysTick still ends WFI on ARMv6-M, and nothing is dispatched).
fn tickWait() void {
    const ms: u32 = TICK_MS;
    if (!power.cpu_sleep) {
        hw.rom_delay_ms(ms);
        return;
    }
    const reload: u32 = hw.HCLK_HZ / 1000 * ms - 1;
    hw.reg32(hw.SYST_RVR).* = reload;
    hw.reg32(hw.SYST_CVR).* = 0;
    hw.reg32(hw.SYST_CSR).* = 7; // enable, tick interrupt, core clock
    while (true) {
        asm volatile ("wfi");
        stats().wakeups +%= 1;
        if (hw.reg32(hw.SYST_CSR).* & (1 << 16) != 0) break; // COUNTFLAG: the tick elapsed
    }
    hw.reg32(hw.SYST_CSR).* = 0;
    hw.reg32(hw.SCB_ICSR).* = 1 << 25; // PENDSTCLR
    stats().ticks +%= 1;
}

/// Sleep statistics at 0x29F00 (read with tools/peek.py in update mode): if `wakeups` is about
/// equal to `ticks` the core really sleeps a whole tick; a much larger count means WFI returns
/// early and the loop is spinning.
const Stats = extern struct { magic: u32, ticks: u32, wakeups: u32 };
fn stats() *volatile Stats {
    return @ptrFromInt(0x0002_9F00);
}

// ---- LEDs, buttons ----
fn leds(r: bool, g: bool, b: bool) void {
    hw.pinCfg(hw.PIN_LED[0], if (r) hw.CFG_OUT_HIGH else hw.CFG_OUT_LOW);
    hw.pinCfg(hw.PIN_LED[1], if (g) hw.CFG_OUT_HIGH else hw.CFG_OUT_LOW);
    hw.pinCfg(hw.PIN_LED[2], if (b) hw.CFG_OUT_HIGH else hw.CFG_OUT_LOW);
}

/// Key map in use: slot number (keymaps.zig).
var active: u8 = 0;

/// The LED in the active key map's colour.
fn ledMode(on: bool) void {
    const c = keymaps.led(active);
    leds(on and c[0], on and c[1], on and c[2]);
}

/// Pick the key map: a boot button held right now wins and is remembered, otherwise the one
/// stored last. Returns the buttons to ignore until they are released.
fn selectKeymap() u32 {
    const btn = hw.buttons(hw.pins());
    const stored = store.keymap();
    held_layer = @splat(0);
    active = if (stored < keymaps.MAX and keymaps.present[stored]) stored else 0;
    for (0..keymaps.MAX) |i| {
        if (!keymaps.present[i] or btn & hw.bit(keymaps.boot(i)) == 0) continue;
        active = @intCast(i);
        if (stored != active) logPkt('K', 0, active, &[_]u8{@intFromBool(store.setKeymap(active))});
        return hw.bit(keymaps.boot(i));
    }
    return 0;
}

fn usbPresent(levels: u64) bool {
    return levels & (@as(u64, 1) << hw.PIN_USB_SENSE) != 0;
}

/// Layer each held button was pressed in: 0 = not held, 1 = base, 2 + i = shift layer i of the
/// active key map, NO_KEYS = sends nothing (a shift button, or two shift buttons were held).
/// It is fixed when the button goes down and kept until the button is released.
var held_layer: [32]u8 = @splat(0);
const NO_KEYS: u8 = 0xFF;

/// Keyboard report for the buttons held now.
fn report(btn: u32) [8]u8 {
    var shifts: u32 = 0;
    var now: u8 = 1; // layer for buttons that go down in this scan
    for (0..keymaps.shiftLayers(active)) |i| {
        const sb = hw.bit(keymaps.shiftButton(active, i));
        shifts |= sb;
        if (btn & sb != 0) now = if (now == 1) @intCast(2 + i) else NO_KEYS;
    }
    for (&held_layer, 0..) |*h, b| {
        const m = @as(u32, 1) << @intCast(b);
        if (btn & m == 0) {
            h.* = 0;
        } else if (h.* == 0) {
            h.* = if (shifts & m != 0) NO_KEYS else now;
        }
    }
    var r: [8]u8 = @splat(0);
    var n: usize = 2;
    for (keymaps.order, 0..) |b, i| {
        const h = held_layer[@intFromEnum(b)];
        if (h == 0 or h == NO_KEYS or h > keymaps.LAYERS) continue;
        const e = keymaps.entry(active, h - 1, i);
        r[0] |= e[0];
        for (e[1..]) |k| {
            if (k == 0 or n >= 8) continue;
            if (std.mem.indexOfScalar(u8, r[2..n], k) == null) {
                r[n] = k;
                n += 1;
            }
        }
    }
    return r;
}

// ---- leaving the application ----
/// Runs in thread mode after the fault handler returned here; the frame is at 0x29F40.
export fn zigFault() callconv(.c) noreturn {
    asm volatile ("cpsid i");
    for (0..10) |_| { // fast red strobe: a CPU fault happened
        leds(true, false, false);
        hw.rom_delay_ms(60);
        leds(false, false, false);
        hw.rom_delay_ms(60);
    }
    updateMode(0xFA);
}

fn updateMode(reason: u32) noreturn {
    lw(20).* = reason;
    logPkt('U', 0, @truncate(reason), &[_]u8{});
    for (0..4) |_| { // yellow strobe: about to jump into the bootloader
        leds(true, true, false);
        hw.rom_delay_ms(80);
        leds(false, false, false);
        hw.rom_delay_ms(80);
    }
    hw.enterUpdateMode();
}

/// Power off like the stock firmware (0x01020c60): stop the radio and drive the power-hold pin
/// low. On battery the supply drops once START (the power key) is released. Returns only when
/// USB power keeps the chip alive.
fn powerOff() void {
    const zeros = [10]u8{ 0xA1, 0x01, 0, 0, 0, 0, 0, 0, 0, 0 };
    _ = bt.sendData(0xB0, &zeros);
    logPkt('P', 0, 0, &[_]u8{});
    for (0..3) |_| {
        leds(true, false, false);
        hw.rom_delay_ms(120);
        leds(false, false, false);
        hw.rom_delay_ms(120);
    }
    var released: u32 = 0;
    while (released < 20) { // 100 ms of continuous release
        if (hw.buttons(hw.pins()) & hw.bit(.start) == 0) released += 1 else released = 0;
        hw.rom_delay_ms(5);
    }
    disconnect();
    bt.halt();
    connected = false;
    runtime.flush();
    hw.pinCfg(hw.PIN_POWER_HOLD, hw.CFG_OUT_LOW);
    hw.rom_delay_ms(300);
}

/// USB power, pad "off": no radio. Red = charging, green = full. Returns when START is pressed
/// (SELECT held with it: update mode). Unplugging USB removes power because the hold pin is low.
fn chargingLoop() void {
    hw.pinCfg(hw.PIN_POWER_HOLD, hw.CFG_OUT_LOW);
    var held: u32 = 0;
    var n: u32 = 0;
    while (true) : (n += 1) {
        const charging = hw.reg32(hw.SYSCTRL_STATUS).* & (1 << 28) != 0;
        leds(charging, !charging, false);
        if (n % 50 == 0) { // once a second: full after 5 s without charging
            runtime.onUsb(charging, 5);
            runtime.flush();
        }
        const btn = hw.buttons(hw.pins());
        if (btn & hw.bit(.start) != 0) held += 1 else held = 0;
        if (held >= 5) { // 100 ms
            hw.pinCfg(hw.PIN_POWER_HOLD, hw.CFG_OUT_HIGH);
            leds(false, false, false);
            var t: u32 = 0; // SELECT+START within 1 s: update mode instead of starting
            while (t < UPDATE_HOLD_MS) : (t += 20) {
                const b = hw.buttons(hw.pins());
                if (b & hw.bit(.start) == 0) return;
                if (b & hw.bit(.select) == 0) {
                    if (t >= 300) return;
                } 
                hw.rom_delay_ms(20);
            }
            if (hw.buttons(hw.pins()) & hw.bit(.select) != 0) updateMode(2);
            return;
        }
        hw.rom_delay_ms(20);
    }
}

/// Ask the BT core to drop the link (0x11) so the host notices at once instead of after its
/// supervision timeout, and wait for the core's standby event.
fn disconnect() void {
    if (!connected) return;
    cmd(0x11, &[_]u8{}, 300);
    var t: u32 = 0;
    while (connected and t < 500) : (t += 5) {
        pump();
        hw.rom_delay_ms(5);
    }
}

const SessionEnd = enum { off, pair, link_on, link_off };

/// One powered-on session: bring the radio up, reconnect (or, with `pairing`, wait to be found
/// by a new host), serve buttons. Returns `.pair` when pairing mode was requested and `.off`
/// after a power-off when USB power keeps the chip running; `.link_on` / `.link_off` when the
/// session has to be started again with / without the app link.
fn runSession(pairing_request: bool, app_link: bool) SessionEnd {
    var pairing = pairing_request or !store.paired();
    var ignore = selectKeymap();
    ledMode(true);
    var stage: u32 = 0;
    const res = bt.init(&stage);
    lw(20).* = 0x100 | stage;
    leds(false, false, false);
    if (res != .ok) { // radio did not start: red for 2 s, then off
        leds(true, false, false);
        hw.rom_delay_ms(2000);
        powerOff();
        return .off;
    }
    connected = false;
    ble.advertising = app_link;
    ble.linked = false;
    ble.want_status = false;
    ble.read_slot = ble.NONE;
    ble.commit_slot = ble.NONE;
    ble.reset_slot = ble.NONE;
    ble.activate_slot = ble.NONE;
    record_dirty = false;
    table_dirty = false;
    pump();
    configure(if (app_link) 2 | ble.ADVERTISE else 2);
    // 0x02: bit 0 = discoverable, bit 1 = connectable
    battery.init();
    var visibility: u8 = if (app_link) 2 | ble.ADVERTISE else 2; // what configure() left
    if (!pairing) reconnect();

    var select_ms: u32 = 0;
    var combo_ms: u32 = 0;
    var start_ms: u32 = 0;
    var start_released = false;
    var last_report: [8]u8 = @splat(0);
    var prev_btn: u32 = 0;
    var stable: u32 = 0;
    var ms: u32 = 0;
    var idle_ms: u32 = 0;
    var next_retry: u32 = RECONNECT_EVERY_MS;
    var retries: u32 = 0;
    var link_ms: u32 = 0;
    var link_armed = false;
    var unlinked_ms: u32 = 0;
    while (true) : (ms +%= TICK_MS) {
        pump();

        if (connected) pairing = false;
        // 0x02: bit 0 = discoverable, bit 1 = connectable, bit 2 = start LE advertising
        var want: u8 = if (pairing) 3 else if (connected and power.scan_off_when_connected) 0 else 2;
        if (ble.advertising) want |= ble.ADVERTISE;
        if (want != visibility) {
            visibility = want;
            cmd(0x02, &[_]u8{want}, 100);
        }
        if (ms % 60_000 == 0 and ms != 0) { // battery runtime bookkeeping, once a minute
            if (usbPresent(hw.pins())) {
                runtime.onUsb(hw.reg32(hw.SYSCTRL_STATUS).* & (1 << 28) != 0, 2);
            } else {
                runtime.minuteOnBattery();
            }
        }
        if (ble.linked and (ble.want_status or ms % ble.STATUS_EVERY_MS == 0)) ble.sendStatus(ms / 60_000);
        if (ble.linked) ble.service();

        if (record_dirty or table_dirty) {
            dirty_ms += TICK_MS;
            if (dirty_ms >= SAVE_DELAY_MS) savePairing();
        }

        const raw = hw.buttons(hw.pins());
        if (raw == prev_btn) stable += 1 else stable = 0;
        prev_btn = raw;
        if (raw != 0) idle_ms = 0 else idle_ms += TICK_MS;
        // App link: L + R held (after having been released once in this session) switches it;
        // it also ends by itself when the app stays away.
        const lr = hw.bit(.l) | hw.bit(.r);
        if (raw & lr == 0) link_armed = true;
        if (raw == lr and link_armed) link_ms += TICK_MS else link_ms = 0;
        if (ble.linked or !ble.advertising) unlinked_ms = 0 else unlinked_ms += TICK_MS;
        const toggle = link_ms >= ble.LINK_HOLD_MS;
        if (toggle or (unlinked_ms >= ble.UNLINKED_OFF_MS and idle_ms >= ble.IDLE_MS)) {
            if (record_dirty or table_dirty) savePairing();
            if (toggle) {
                const blinks: usize = if (ble.advertising) 1 else 2;
                for (0..blinks) |_| { // white blink: x2 = app link on, x1 = off
                    leds(true, true, true);
                    hw.rom_delay_ms(100);
                    leds(false, false, false);
                    hw.rom_delay_ms(100);
                }
            }
            disconnect();
            return if (ble.advertising) .link_off else .link_on;
        }
        ignore &= raw; // the key map's boot button sends nothing until it has been released
        if (stable >= 1) { // same on two scans
            const r = report(raw & ~ignore);
            if (!std.mem.eql(u8, &r, &last_report)) {
                var pkt: [10]u8 = undefined;
                pkt[0] = 0xA1;
                pkt[1] = 0x01;
                @memcpy(pkt[2..10], &r);
                if (bt.sendData(0xB0, &pkt)) {
                    logPkt('D', 1, 0xB0, &pkt);
                    last_report = r;
                }
            }
        }

        if (!connected and ms >= next_retry) {
            if (retries >= RECONNECT_TRIES) {
                powerOff();
                return .off;
            }
            if (!pairing) reconnect();
            retries += 1;
            next_retry = ms + RECONNECT_EVERY_MS;
        }
        if (connected) retries = 0;

        // LED in the key map's colour: short blink every 1.5 s while connecting, fast blink in
        // pairing mode, off when connected
        const blink = if (pairing) (ms % 300) < 150 else (ms % 1500) < 60;
        ledMode(!connected and blink);

        if (raw == hw.bit(.select)) {
            select_ms += TICK_MS;
            if (select_ms >= PAIRING_HOLD_MS and !pairing) {
                if (record_dirty or table_dirty) savePairing();
                return .pair;
            }
        } else select_ms = 0;

        const combo = hw.bit(.select) | hw.bit(.start);
        if ((raw & combo) == combo) {
            combo_ms += TICK_MS;
            if (combo_ms >= UPDATE_HOLD_MS) updateMode(2);
        } else combo_ms = 0;

        if (raw & hw.bit(.start) == 0) {
            start_released = true;
            start_ms = 0;
        } else if (start_released and raw == hw.bit(.start)) {
            start_ms += TICK_MS;
        } else start_ms = 0;

        if (start_ms >= POWER_OFF_HOLD_MS or idle_ms >= IDLE_OFF_MS) {
            if (record_dirty or table_dirty) savePairing();
            powerOff();
            return .off;
        }

        tickWait();
    }
}

export fn zigMain() callconv(.c) noreturn {
    asm volatile ("cpsid i");
    initMemory();
    logInit();
    stats().* = .{ .magic = 0x5441_5453, .ticks = 0, .wakeups = 0 }; // "STAT"

    hw.pinCfg(hw.PIN_POWER_HOLD, hw.CFG_OUT_HIGH);
    const hc = hw.reg32(hw.SYSCTRL_HCLK_CON);
    hc.* = (hc.* & ~@as(u32, 0xF)) | hw.HCLK_SEL; // 24 MHz like stock
    // nothing may wake the core except our own tick: no NVIC interrupt enabled or pending
    hw.reg32(0xE000E180).* = 0xFFFF_FFFF;
    hw.reg32(0xE000E280).* = 0xFFFF_FFFF;
    if (power.gate_clocks) hw.reg32(hw.SYSCTRL_CLK_CLS).* |= power.gated;
    for (hw.button_pins) |bp| hw.pinCfg(bp.pin, hw.CFG_INPUT_PULLUP);
    hw.pinCfg(hw.PIN_USB_SENSE, hw.CFG_INPUT);
    leds(false, false, false);
    hw.rom_delay_ms(20); // inputs read 0 right after configuration
    const loaded = store.load();
    runtime.load();
    keymaps.load();
    logPkt('L', 0, @intFromBool(loaded), store.record()[0..12]);

    // Started by USB power alone (START not held): charge, do not start the radio.
    const lv = hw.pins();
    var charge_only = usbPresent(lv) and hw.buttons(lv) & hw.bit(.start) == 0;
    var pair = false;
    var app_link = false;
    while (true) {
        if (charge_only) chargingLoop();
        hw.pinCfg(hw.PIN_POWER_HOLD, hw.CFG_OUT_HIGH);
        const end = runSession(pair, app_link);
        pair = end == .pair;
        charge_only = end == .off; // still powered after power-off: USB is connected
        switch (end) {
            .link_on => app_link = true,
            .link_off, .off => app_link = false,
            .pair => {},
        }
    }
}
