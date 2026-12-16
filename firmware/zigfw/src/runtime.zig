//! Remaining battery time, learned from this pad's own use instead of an assumed current.
//!
//! The pad counts the minutes it has been on (on battery) since the last full charge. Once the
//! level has dropped far enough in such a cycle, minutes / drop gives the time a full battery
//! lasts; remaining time = that time * current level. Charging before the battery was full ends
//! the cycle (the count no longer matches the level) until the next full charge.
//!
//! The numbers live in their own flash sector (store.STATS_ADDR), away from the pairing.

const store = @import("store.zig");
const battery = @import("battery.zig");

/// Learn only when the level fell at least this much since the full charge: the voltage-based
/// level is too coarse for small differences.
const MIN_DROP_PERCENT = 30;
const SAVE_EVERY_MIN = 10;
pub const UNKNOWN: u16 = 0xFFFF;

var dirty = false;
var unsaved_min: u16 = 0;
var full_seen: u8 = 0;

pub fn load() void {
    store.loadStats();
}

/// Write pending changes to flash (power-off, or after a change while charging).
pub fn flush() void {
    if (!dirty and unsaved_min == 0) return;
    _ = store.saveStats();
    dirty = false;
    unsaved_min = 0;
}

/// Call once a minute while the pad is on and runs from the battery. The BT core must be running
/// (battery.read).
pub fn minuteOnBattery() void {
    full_seen = 0;
    const s = &store.stats;
    if (s.since_full_min < UNKNOWN - 1) s.since_full_min += 1;
    unsaved_min += 1;
    const b = battery.read();
    if (b.mv != 0 and s.cycle_valid != 0) {
        const pct = battery.percent(b.mv);
        if (pct <= 100 - MIN_DROP_PERCENT) {
            const total = @as(u32, s.since_full_min) * 100 / (100 - @as(u32, pct));
            s.full_runtime_min = @intCast(@min(total, UNKNOWN - 1));
        }
    }
    if (unsaved_min >= SAVE_EVERY_MIN) flush();
}

/// Call regularly while USB power is present. `charging` = the charger is still charging;
/// after `needed` calls in a row without charging the battery counts as full.
pub fn onUsb(charging: bool, needed: u8) void {
    const s = &store.stats;
    if (charging) {
        full_seen = 0;
        if (s.cycle_valid != 0) { // topped up before empty: the minute count is void
            s.cycle_valid = 0;
            dirty = true;
        }
        return;
    }
    if (full_seen < needed) {
        full_seen += 1;
        return;
    }
    if (s.cycle_valid == 0 or s.since_full_min != 0) { // full: a new cycle starts
        s.cycle_valid = 1;
        s.since_full_min = 0;
        dirty = true;
    }
}

/// Minutes left at this level, UNKNOWN until a cycle has been learned.
pub fn remainingMin(percent: u8) u16 {
    const full = store.stats.full_runtime_min;
    if (full == UNKNOWN) return UNKNOWN;
    return @intCast(@as(u32, full) * percent / 100);
}
