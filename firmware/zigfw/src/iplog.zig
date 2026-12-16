//! IPC logger hooks spliced into the STOCK firmware 1.08 (tools/instrument.py).
//!
//! Linked at 0x01029E00 (just past the stock image). Fixed jump table at the start:
//!   +0x0 hook_tx    replaces `bl 0x0101eb50` at 0x010202ea (command send, 8-bit len)
//!   +0x4 hook_tx16  replaces `bl 0x0101ec38` at 0x01020338 (data send, 16-bit len)
//!   +0x8 hook_rx    replaces `bl 0x0101e9d0` at 0x01018e10 (receive one packet)
//!   +0xc hook_kbd   replaces `bl 0x0101e2fc` at 0x0101f3f2 / 0x0101f588 (keyboard report)
//! Packets {u8 type, u8 op, u16 len, u8 *data} are appended to a log at 0x28000.
//! L+R+SELECT in keyboard mode jumps into the bootloader's update mode without a power cycle
//! (USB plugging switches the stock firmware to wired mode and unplugging powers it off, which
//! would lose RAM); then plug USB in and read the log with tools/iplog_dump.py.

const LOG: u32 = 0x0002_8000;
const LOG_DATA: u32 = LOG + 0x20;
const LOG_SIZE: u32 = 0x3FE0;
const MAGIC: u32 = 0x474F_4C5A; // "ZLOG"

// header: +0 clobbered by bootloader, +4 magic, +8 write offset, +12 packets, +16 dropped,
//         +20 usb previous state, +24 ticks
fn w(off: u32) *volatile u32 {
    return @ptrFromInt(LOG + off);
}
fn b(addr: u32) *volatile u8 {
    return @ptrFromInt(addr);
}

fn usbNow() u32 {
    const port1: *volatile u16 = @ptrFromInt(0xF873E);
    return (port1.* >> 6) & 1; // GPIO22
}

fn ensureInit() void {
    if (w(4).* != MAGIC) {
        w(4).* = MAGIC;
        w(8).* = 0;
        w(12).* = 0;
        w(16).* = 0;
        w(20).* = usbNow();
        w(24).* = 0;
    }
}

fn enterUpdate() noreturn {
    asm volatile ("cpsid i");
    @as(*volatile u32, @ptrFromInt(0xE000E180)).* = 0xFFFF_FFFF;
    const hc: *volatile u32 = @ptrFromInt(0xF8560);
    hc.* &= ~@as(u32, 0xF); // bootloader runs at 96 MHz
    // The stock app gates the USB clock off (CLK_CLS bit 6) in keyboard mode; the bootloader,
    // entered by a jump, does not turn it back on.
    const cls: *volatile u32 = @ptrFromInt(0xF856C);
    cls.* &= ~@as(u32, 1 << 6);
    @as(*volatile u32, @ptrFromInt(0x2FFF0)).* = 0x5A5A_A5A5;
    @as(*volatile u32, @ptrFromInt(0xF8564)).* = 2;
    asm volatile ("bx %[t]"
        :
        : [t] "r" (@as(u32, 0x01000201)),
    );
    unreachable;
}

export fn iplogKbd(buttons: u32) callconv(.c) void {
    ensureInit();
    w(24).* +%= 1;
    const combo: u32 = 0x400 | 0x800 | 0x08; // L + R + SELECT (stock button mask bits)
    if (buttons & combo == combo) enterUpdate();
}

export fn iplogPacket(pkt: [*]const u8, dir: u32) callconv(.c) void {
    // RX is polled from an interrupt while TX runs in the main loop: keep each append atomic.
    var primask: u32 = undefined;
    asm volatile ("mrs %[p], primask\n cpsid i"
        : [p] "=r" (primask),
    );
    defer asm volatile ("msr primask, %[p]"
        :
        : [p] "r" (primask),
    );
    ensureInit();
    const len: u32 = @as(u32, pkt[2]) | (@as(u32, pkt[3]) << 8);
    const data: u32 = @as(u32, pkt[4]) | (@as(u32, pkt[5]) << 8) | (@as(u32, pkt[6]) << 16) | (@as(u32, pkt[7]) << 24);
    const keep: u32 = @min(len, 64);
    const off = w(8).*;
    if (off + 5 + keep > LOG_SIZE) {
        w(16).* += 1;
        return;
    }
    const dst = LOG_DATA + off;
    b(dst + 0).* = @truncate(dir);
    b(dst + 1).* = pkt[0];
    b(dst + 2).* = pkt[1];
    b(dst + 3).* = @truncate(len);
    b(dst + 4).* = @truncate(len >> 8);
    var i: u32 = 0;
    while (i < keep) : (i += 1) b(dst + 5 + i).* = @as(*const u8, @ptrFromInt(data + i)).*;
    w(8).* = off + 5 + keep;
    w(12).* += 1;
}

comptime {
    asm (
        \\ .section .entry, "ax", %progbits
        \\ .syntax unified
        \\ .thumb
        \\ .global _iplog_table
        \\ _iplog_table:
        \\   b hook_tx
        \\   nop
        \\   b hook_tx16
        \\   nop
        \\   b hook_rx
        \\   nop
        \\   b hook_kbd
        \\   nop
        \\
        \\ .thumb_func
        \\ hook_tx:
        \\   push {r0, r1, r2, r3, lr}
        \\   movs r1, #0x54
        \\   bl iplogPacket
        \\   ldr r0, [sp, #16]
        \\   mov lr, r0
        \\   ldr r0, =0x0101eb51
        \\   str r0, [sp, #16]
        \\   pop {r0, r1, r2, r3, pc}
        \\
        \\ .thumb_func
        \\ hook_tx16:
        \\   push {r0, r1, r2, r3, lr}
        \\   movs r1, #0x44
        \\   bl iplogPacket
        \\   ldr r0, [sp, #16]
        \\   mov lr, r0
        \\   ldr r0, =0x0101ec39
        \\   str r0, [sp, #16]
        \\   pop {r0, r1, r2, r3, pc}
        \\
        \\ .thumb_func
        \\ hook_rx:
        \\   push {r4, lr}
        \\   mov r4, r0
        \\   ldr r3, =0x0101e9d1
        \\   blx r3
        \\   cmp r0, #1
        \\   bne 1f
        \\   push {r0, r1}
        \\   mov r0, r4
        \\   movs r1, #0x52
        \\   bl iplogPacket
        \\   pop {r0, r1}
        \\ 1:
        \\   pop {r4, pc}
        \\
        \\ .thumb_func
        \\ hook_kbd:
        \\   push {r0, r1, r2, r3, lr}
        \\   bl iplogKbd
        \\   ldr r0, [sp, #16]
        \\   mov lr, r0
        \\   ldr r0, =0x0101e2fd
        \\   str r0, [sp, #16]
        \\   pop {r0, r1, r2, r3, pc}
        \\
        \\ .ltorg
    );
}
