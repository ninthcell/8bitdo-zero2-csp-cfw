//! YC3121 registers and Zero 2 board wiring (from the datasheet and the stock firmware 1.08).

pub fn reg8(addr: u32) *volatile u8 {
    return @ptrFromInt(addr);
}
pub fn reg16(addr: u32) *volatile u16 {
    return @ptrFromInt(addr);
}
pub fn reg32(addr: u32) *volatile u32 {
    return @ptrFromInt(addr);
}

// ---- system control ----
pub const SYSCTRL: u32 = 0xF8500;
pub const SYSCTRL_STATUS = SYSCTRL + 0x04; // [28] charging, [30] woken by external power
pub const SYSCTRL_HCLK_CON = SYSCTRL + 0x60; // [3:0] hclk = 192 MHz / (sel + 2)
pub const SYSCTRL_CLK_CLS = SYSCTRL + 0x6C; // clock gate, 1 = off
pub const SYSCTRL_RST_EN = SYSCTRL + 0x74;
pub const SYSCTRL_RESET = SYSCTRL + 0x7C; // write 0x55 = software reset

/// hclk divider used while the application runs: 192 MHz / (6 + 2) = 24 MHz (same as stock).
pub const HCLK_SEL: u32 = 6;
pub const HCLK_HZ: u32 = 192_000_000 / (HCLK_SEL + 2);

// ---- Cortex-M0 system timer / control block ----
pub const SYST_CSR: u32 = 0xE000E010;
pub const SYST_RVR: u32 = 0xE000E014;
pub const SYST_CVR: u32 = 0xE000E018;
pub const SCB_ICSR: u32 = 0xE000ED04;

// ---- low-power domain ----
// Deep sleep (LPM_SLEEP 0xF8420 = 0x5A after setting bit 16 of 0xF8414, mask ROM 0x4d68) is not
// used: on this board the chip wakes again at once, with or without GPIO wake-up pins enabled
// (docs/re-notes.md). The pad is switched off through the power-hold pin instead.

// ---- GPIO ----
// One config byte per pin at GPIO_CFG + n: [5:0] function, [7:6] 00 float, 01 pull-up, 10 pull-down.
// Function 62 = drive low, 63 = drive high, 0 = input.
pub const GPIO_CFG: u32 = 0xF8700;
pub const GPIO_IN: u32 = 0xF873C; // 48 bits, little endian, bit n = level of GPIOn
pub const CFG_INPUT: u8 = 0;
pub const CFG_INPUT_PULLUP: u8 = 0x40;
pub const CFG_OUT_LOW: u8 = 62;
pub const CFG_OUT_HIGH: u8 = 63;

pub fn pinCfg(pin: u6, v: u8) void {
    reg8(GPIO_CFG + pin).* = v;
}

/// Levels of GPIO0..47 (bit n = GPIOn).
pub fn pins() u64 {
    const lo: u64 = reg16(GPIO_IN).*;
    const mid: u64 = reg16(GPIO_IN + 2).*;
    const hi: u64 = reg16(GPIO_IN + 4).*;
    return lo | (mid << 16) | (hi << 32);
}

// ---- board ----
pub const PIN_POWER_HOLD: u6 = 34; // high = keep the battery switch on
pub const PIN_USB_SENSE: u6 = 22; // high = USB power present
pub const PIN_LED = [3]u6{ 3, 2, 35 }; // three LED channels, active low

/// Buttons, active low, in the stock firmware's button-mask bit order.
pub const Button = enum(u5) { start = 0, select = 3, x = 4, y = 5, right = 6, left = 7, down = 8, up = 9, l = 10, r = 11, b = 12, a = 13 };
pub const button_pins = [_]struct { b: Button, pin: u6 }{
    .{ .b = .x, .pin = 0 },      .{ .b = .y, .pin = 1 },     .{ .b = .r, .pin = 5 },
    .{ .b = .a, .pin = 9 },      .{ .b = .b, .pin = 10 },    .{ .b = .down, .pin = 26 },
    .{ .b = .start, .pin = 27 }, .{ .b = .right, .pin = 28 }, .{ .b = .left, .pin = 29 },
    .{ .b = .up, .pin = 30 },    .{ .b = .l, .pin = 33 },    .{ .b = .select, .pin = 36 },
};

pub const button_pin_mask: u64 = blk: {
    var m: u64 = 0;
    for (button_pins) |bp| m |= @as(u64, 1) << bp.pin;
    break :blk m;
};

/// Pressed buttons as a stock-style mask (bit = @intFromEnum(Button)).
pub fn buttons(levels: u64) u32 {
    var m: u32 = 0;
    for (button_pins) |bp| {
        if (levels & (@as(u64, 1) << bp.pin) == 0) m |= @as(u32, 1) << @intFromEnum(bp.b);
    }
    return m;
}

pub fn bit(b: Button) u32 {
    return @as(u32, 1) << @intFromEnum(b);
}

// ---- mask ROM services (addresses used by the stock firmware) ----
pub const rom_delay_ms: *const fn (u32) callconv(.c) void = @ptrFromInt(0x425D);
pub const rom_delay_us: *const fn (u32) callconv(.c) void = @ptrFromInt(0x4239);

/// Software reset (stock 0x0102513c): the chip restarts through the bootloader.
pub fn softReset() noreturn {
    reg32(SYSCTRL_RST_EN).* |= 1;
    reg32(SYSCTRL_RESET).* = 0x55;
    while (true) {}
}

// ---- bootloader ----
pub const MAILBOX: u32 = 0x2FFF0;
pub const MAGIC_USB_UPDATE: u32 = 0x5A5AA5A5;

/// Re-enter the 8BitDo USB bootloader in update mode (stock 0x0101f60c / 0x010180d4).
pub fn enterUpdateMode() noreturn {
    asm volatile ("cpsid i");
    reg32(0xE000E180).* = 0xFFFF_FFFF; // NVIC: disable all IRQs
    // The bootloader runs at hclk sel 0 (96 MHz) and does not set it again: its flash erase/write
    // timing breaks if we leave the clock divided (seen with 24 MHz: writes time out).
    const hc = reg32(SYSCTRL_HCLK_CON);
    hc.* = hc.* & ~@as(u32, 0xF);
    // and it needs the USB clock on (bit 6 of CLK_CLS = 1 means gated off)
    reg32(SYSCTRL_CLK_CLS).* &= ~@as(u32, 1 << 6);
    reg32(MAILBOX).* = MAGIC_USB_UPDATE;
    reg32(0xF8564).* = 2;
    asm volatile (
        \\ bx %[target]
        :
        : [target] "r" (@as(u32, 0x01000201)),
    );
    unreachable;
}
