//! Battery voltage through the ADC, the way the stock firmware measures it (1.08: ADC init
//! 0x0101879c, sample 0x01018580, voltage 0x010185c0, battery 0x01022844).
//!
//! The ADC registers are in the BT core's address space, so the BT core must be running. Channel 0
//! sees the battery through a divider: battery mV = pin mV * 3.7. The chip's OTP holds two
//! calibration points (raw reading at 500 mV and at 1000 mV).

const hw = @import("hw.zig");

const ADC_CTRL0: u32 = 0xC8970;
const ADC_CTRL1: u32 = 0xC8971; // [6:4] mode (0 = GPIO pin), 0x8C = enable bits
const ADC_CTRL2: u32 = 0xC8972;
const ADC_CTRL3: u32 = 0xC8973; // [2:0] channel
const ADC_RDATA: u32 = 0xF850E; // 10-bit result in [10:1]
const CHANNEL_BATTERY: u8 = 0;

// mask ROM: OTP access used by the stock firmware for the calibration block at 0x12C
const rom_otp_on: *const fn () callconv(.c) void = @ptrFromInt(0x442D);
const rom_otp_off: *const fn () callconv(.c) void = @ptrFromInt(0x4481);
const rom_otp_read: *const fn (u32, [*]u8, u32) callconv(.c) u32 = @ptrFromInt(0x449D);
const OTP_ADC_CAL: u32 = 0x12C;

pub const Reading = struct {
    /// Battery voltage in mV, 0 when the calibration is not usable.
    mv: u16 = 0,
    /// Averaged ADC value as the stock firmware uses it (register & 0x7FE).
    raw: u16 = 0,
};

/// ADC value at 500 mV and at 1000 mV.
pub var cal_lo: u16 = 0;
pub var cal_hi: u16 = 0;

/// Call after the BT core has started.
pub fn init() void {
    hw.reg8(ADC_CTRL1).* = 0x8C;
    hw.reg8(ADC_CTRL0).* = 0x7F;
    hw.reg8(ADC_CTRL2).* = 0xAA;
    hw.reg8(ADC_CTRL3).* = 0x30 | CHANNEL_BATTERY;
    var cal: [16]u8 = @splat(0);
    rom_otp_on();
    _ = rom_otp_read(OTP_ADC_CAL, &cal, cal.len);
    rom_otp_off();
    cal_lo = @as(u16, cal[2]) | @as(u16, cal[3]) << 8;
    cal_hi = @as(u16, cal[8]) | @as(u16, cal[9]) << 8;
    hw.rom_delay_us(100);
}

fn sample() u16 {
    hw.reg8(ADC_CTRL0).* = 0x7F;
    hw.reg8(ADC_CTRL2).* = 0xAA;
    hw.reg8(ADC_CTRL3).* = 0x30 | CHANNEL_BATTERY;
    hw.rom_delay_us(100);
    return hw.reg16(ADC_RDATA).* & 0x7FE;
}

pub fn read() Reading {
    var sum: u32 = 0;
    for (0..8) |_| sum += sample();
    const raw: u16 = @intCast(sum / 8);
    var r: Reading = .{ .raw = raw };
    // calibration sanity: two distinct points in range, reading not far below the lower one
    if (cal_hi > cal_lo + 50 and cal_hi <= 0x7FE and raw + 400 > cal_lo) {
        const pin_mv = @divTrunc((@as(i32, raw) - cal_lo) * 500, @as(i32, cal_hi - cal_lo)) + 500;
        if (pin_mv > 0 and pin_mv < 2000) r.mv = @intCast(@divTrunc(pin_mv * 37, 10));
    }
    return r;
}

/// Rough state of charge of a single Li-ion cell at rest, from its voltage.
pub fn percent(mv: u16) u8 {
    const curve = [_][2]u16{
        .{ 4180, 100 }, .{ 4060, 90 }, .{ 3980, 80 }, .{ 3920, 70 }, .{ 3870, 60 }, .{ 3820, 50 },
        .{ 3790, 40 },  .{ 3770, 30 }, .{ 3740, 20 }, .{ 3680, 10 }, .{ 3450, 5 },  .{ 3300, 0 },
    };
    if (mv >= curve[0][0]) return 100;
    for (curve[1..], 1..) |p, i| {
        if (mv >= p[0]) {
            const hi = curve[i - 1];
            return @intCast(p[1] + (@as(u32, mv - p[0]) * (hi[1] - p[1])) / (hi[0] - p[0]));
        }
    }
    return 0;
}
