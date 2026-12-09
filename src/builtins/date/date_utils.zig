//! Date/time math helpers for the `Date` builtin.
//!
//! UTC conversions match the JS `Date.UTC(...)` constructor and the
//! `getUTC*` family of getters. Local-time conversions apply the system
//! default time zone (ICU, honoring `TZ`) at each instant, including DST.
//!
//! The conversion from days-since-epoch to (year, month, day) uses Howard
//! Hinnant's `civil_from_days` algorithm (public domain, ISO C++ proposal
//! based). The reverse direction (`days_from_civil`) is also Hinnant's.

const std = @import("std");

/// Number of milliseconds in one day.
pub const MS_PER_DAY: i64 = 86_400_000;

/// Number of milliseconds in one hour.
pub const MS_PER_HOUR: i64 = 3_600_000;

/// Number of milliseconds in one minute.
pub const MS_PER_MINUTE: i64 = 60_000;

/// Day-of-week names (index 0 = Sunday, matching JS `getDay()`).
pub const DAY_NAMES = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };

/// Month names (index 0 = January, matching JS `getMonth()`).
pub const MONTH_NAMES = [_][]const u8{
    "Jan", "Feb", "Mar", "Apr", "May", "Jun",
    "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
};

/// Local-time date components. Use `partsFromTimestampLocal` to compute
/// these from a UTC timestamp by applying the system's local timezone offset.
pub const LocalParts = struct {
    year: i32,
    month: u8, // 0-11
    day: u8, // 1-31
    weekday: u8, // 0-6 (Sun=0)
    hour: u8, // 0-23
    minute: u8, // 0-59
    second: u8, // 0-59
    millisecond: u16, // 0-999
    timezone_offset_minutes: i32, // minutes west of UTC (positive = behind UTC)
};

extern fn lou_tz_offset_ms(epoch_ms: i64, out_ms: *i64, out_is_dst: ?*c_int) c_int;
extern fn lou_tz_display_name(epoch_ms: i64, out_len: *i32) ?[*]u8;

/// Local-minus-UTC offset in milliseconds (east positive) of the system
/// default time zone at an instant, DST included. Falls back to 0 (UTC)
/// when ICU has no usable zone, matching the previous stub behavior.
pub fn offsetEastMsAt(ts_ms: i64) i64 {
    var out: i64 = 0;
    if (lou_tz_offset_ms(ts_ms, &out, null) == 1) return out;
    return 0;
}

/// Localized zone display name at an instant (malloc'd by the C shim;
/// the caller owns the slice and must free it with `std.c.free`).
pub fn tzDisplayName(ts_ms: i64) ?[]u8 {
    var len: i32 = 0;
    const raw = lou_tz_display_name(ts_ms, &len) orelse return null;
    if (len <= 0) {
        std.c.free(raw);
        return null;
    }
    return raw[0..@intCast(len)];
}

/// Minutes west of UTC at an instant (positive behind UTC), truncating
/// any seconds — the value JS `getTimezoneOffset()` returns.
pub fn timezoneOffsetMinutesAt(ts_ms: i64) i32 {
    return @intCast(@divTrunc(-offsetEastMsAt(ts_ms), @as(i64, 60_000)));
}

/// Split a Unix-epoch millisecond timestamp into local date/time parts,
/// applying the system zone offset at that instant (DST-aware).
pub fn partsFromTimestampLocal(ts_ms: i64) LocalParts {
    const offset_east_ms = offsetEastMsAt(ts_ms);
    const utc = partsFromTimestamp(ts_ms + offset_east_ms);
    return .{
        .year = utc.year,
        .month = utc.month,
        .day = utc.day,
        .weekday = utc.weekday,
        .hour = utc.hour,
        .minute = utc.minute,
        .second = utc.second,
        .millisecond = utc.millisecond,
        .timezone_offset_minutes = @intCast(@divTrunc(-offset_east_ms, @as(i64, 60_000))),
    };
}

/// Build a timestamp from local-time parts (for setters and constructor
/// with `(year, month, ...)` arguments). The components are interpreted in
/// the system's local timezone. Mirrors JS two-digit year extension
/// (`0–99` map to `1900–1999`).
///
/// DST resolution follows the ECMAScript LocalTimeToUTC policy (as
/// implemented by V8): an ambiguous wall time (fall-back) resolves to
/// the earlier instant (the DST occurrence), and a nonexistent wall
/// time (spring-forward gap) resolves with the post-transition offset,
/// shifting the result past the gap. Both fall out of collecting the
/// candidate instants from the offsets in effect around the wall time
/// (±26h probes span any single transition): keep the candidates that
/// round-trip to the requested wall time and take the earliest; when
/// none round-trips (gap), take the latest candidate.
pub fn timestampFromLocalParts(year: i64, month: u8, day: u8, hour: u8, minute: u8, second: u8, millisecond: u16) i64 {
    const wall_as_utc = timestampFromParts(year, month, day, hour, minute, second, millisecond);
    const want = partsFromTimestamp(wall_as_utc);
    const window: i64 = 26 * MS_PER_HOUR;
    const probes = [_]i64{ wall_as_utc, wall_as_utc - window, wall_as_utc + window };
    var best_valid: ?i64 = null;
    var best_any: ?i64 = null;
    for (probes) |probe| {
        const cand = wall_as_utc - offsetEastMsAt(probe);
        if (best_any == null or cand > best_any.?) best_any = cand;
        const got = partsFromTimestamp(cand + offsetEastMsAt(cand));
        if (want.year == got.year and want.month == got.month and want.day == got.day and
            want.hour == got.hour and want.minute == got.minute and want.second == got.second and
            want.millisecond == got.millisecond)
        {
            if (best_valid == null or cand < best_valid.?) best_valid = cand;
        }
    }
    return best_valid orelse best_any orelse wall_as_utc;
}

/// Split a Unix-epoch millisecond timestamp into UTC date/time parts.
pub fn partsFromTimestamp(ts_ms: i64) LocalParts {
    // Work in whole days to avoid floating-point wobble.
    const days = @divFloor(ts_ms, MS_PER_DAY);
    const ms_in_day = ts_ms - days * MS_PER_DAY;

    const hour: i64 = @divFloor(ms_in_day, MS_PER_HOUR);
    const minute: i64 = @divFloor(ms_in_day - hour * MS_PER_HOUR, MS_PER_MINUTE);
    const second: i64 = @divFloor(ms_in_day - hour * MS_PER_HOUR - minute * MS_PER_MINUTE, 1000);
    const ms: i64 = ms_in_day - hour * MS_PER_HOUR - minute * MS_PER_MINUTE - second * 1000;

    const civil = civilFromDays(days);
    return .{
        .year = civil.year,
        .month = @intCast(civil.month - 1), // JS month is 0-indexed
        .day = @intCast(civil.day),
        .weekday = @intCast(@mod(days + 4, 7)), // 1970-01-01 was Thursday (4)
        .hour = @intCast(hour),
        .minute = @intCast(minute),
        .second = @intCast(second),
        .millisecond = @intCast(ms),
        .timezone_offset_minutes = 0,
    };
}

/// Build a timestamp from UTC parts (for setters and constructor with
/// (year, month, ...) arguments). Mirrors JS two-digit year extension
/// (`0–99` map to `1900–1999`).
pub fn timestampFromParts(year: i64, month: u8, day: u8, hour: u8, minute: u8, second: u8, millisecond: u16) i64 {
    const adjusted_year: i64 = if (year >= 0 and year <= 99) year + 1900 else year;
    const days = daysFromCivil(adjusted_year, month + 1, day); // convert from JS 0-based to civil 1-based
    return days * MS_PER_DAY +
        @as(i64, hour) * MS_PER_HOUR +
        @as(i64, minute) * MS_PER_MINUTE +
        @as(i64, second) * 1000 +
        @as(i64, millisecond);
}

const IsoParts = struct {
    ts_as_utc: i64,
    has_time: bool,
    has_z: bool,
};

/// Parse a subset of ISO 8601 strings (`YYYY-MM-DDTHH:MM:SS[.sss][Z]`).
/// Returns null if the input doesn't match the supported shape. The
/// components are interpreted as UTC (used by Temporal civil times).
pub fn parseIsoDate(s: []const u8) ?i64 {
    const p = parseIsoParts(s) orelse return null;
    return p.ts_as_utc;
}

/// Like `parseIsoDate`, but follows ECMAScript `Date` parsing for
/// zone-less date-times: a time component without `Z` is local time,
/// while a date-only string stays UTC midnight.
pub fn parseDateString(s: []const u8) ?i64 {
    const p = parseIsoParts(s) orelse return null;
    if (p.has_time and !p.has_z) {
        const wall = partsFromTimestamp(p.ts_as_utc);
        return timestampFromLocalParts(wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second, wall.millisecond);
    }
    return p.ts_as_utc;
}

fn parseIsoParts(s: []const u8) ?IsoParts {
    // Accept "YYYY-MM-DD" and "YYYY-MM-DDTHH:MM:SS" / "YYYY-MM-DDTHH:MM:SS.sss",
    // both with optional trailing "Z".
    var has_time = false;
    var has_z = false;
    var i: usize = 0;
    const year = parseIntNS(s, &i, 4) orelse return null;
    if (i >= s.len or s[i] != '-') return null;
    i += 1;
    const month = parseIntNS(s, &i, 2) orelse return null;
    if (i >= s.len or s[i] != '-') return null;
    i += 1;
    const day = parseIntNS(s, &i, 2) orelse return null;

    var hour: u8 = 0;
    var minute: u8 = 0;
    var second: u8 = 0;
    var millisecond: u16 = 0;

    if (i < s.len and s[i] == 'T') {
        has_time = true;
        i += 1;
        hour = @intCast(parseIntNS(s, &i, 2) orelse return null);
        if (i >= s.len or s[i] != ':') return null;
        i += 1;
        minute = @intCast(parseIntNS(s, &i, 2) orelse return null);
        if (i >= s.len or s[i] != ':') return null;
        i += 1;
        second = @intCast(parseIntNS(s, &i, 2) orelse return null);
        if (i < s.len and s[i] == '.') {
            i += 1;
            // Read up to 3 digits of fractional seconds.
            var frac_buf: [3]u8 = .{ '0', '0', '0' };
            var frac_n: usize = 0;
            while (i < s.len and frac_n < 3 and s[i] >= '0' and s[i] <= '9') : ({
                frac_n += 1;
                i += 1;
            }) {
                frac_buf[frac_n] = s[i];
            }
            millisecond = parseU16(frac_buf[0..3]) orelse return null;
        }
    }
    // Optional trailing 'Z' (UTC).
    if (i < s.len and s[i] == 'Z') {
        has_z = true;
        i += 1;
    }
    // Skip trailing whitespace if any.
    while (i < s.len and s[i] == ' ') i += 1;
    if (i != s.len) return null;

    if (month < 1 or month > 12) return null;
    if (day < 1 or day > 31) return null;
    if (hour > 23 or minute > 59 or second > 59) return null;

    return .{
        .ts_as_utc = timestampFromParts(year, @intCast(month - 1), @intCast(day), hour, minute, second, millisecond),
        .has_time = has_time,
        .has_z = has_z,
    };
}

// --- internals ---

fn parseIntNS(s: []const u8, i: *usize, max_digits: usize) ?i64 {
    if (i.* >= s.len) return null;
    var neg = false;
    if (s[i.*] == '-') {
        neg = true;
        i.* += 1;
    } else if (s[i.*] == '+') {
        i.* += 1;
    }
    var value: i64 = 0;
    var n: usize = 0;
    while (i.* < s.len and n < max_digits and s[i.*] >= '0' and s[i.*] <= '9') : (n += 1) {
        value = value * 10 + (@as(i64, s[i.*]) - '0');
        i.* += 1;
    }
    if (n == 0) return null;
    return if (neg) -value else value;
}

fn parseU8(s: []const u8) ?u8 {
    if (s.len == 0) return null;
    var value: u32 = 0;
    for (s) |c| {
        if (c < '0' or c > '9') return null;
        value = value * 10 + (@as(u32, c) - '0');
    }
    if (value > 255) return null;
    return @intCast(value);
}

fn parseU16(s: []const u8) ?u16 {
    if (s.len == 0) return null;
    var value: u32 = 0;
    for (s) |c| {
        if (c < '0' or c > '9') return null;
        value = value * 10 + (@as(u32, c) - '0');
    }
    if (value > 65535) return null;
    return @intCast(value);
}

pub const CivilDate = struct {
    year: i32,
    month: u8, // 1-12
    day: u8, // 1-31
};

/// Howard Hinnant's `civil_from_days` (z = days since 1970-01-01).
pub fn civilFromDays(z: i64) CivilDate {
    // Shift epoch from 1970-01-01 to 0000-03-01.
    const z2 = z + 719468;
    const era = @divFloor(z2, 146097);
    const doe = z2 - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const y: i64 = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d: i64 = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m_raw: i64 = if (mp < 10) mp + 3 else mp - 9;
    const y_final: i64 = if (m_raw <= 2) y + 1 else y;
    return .{
        .year = @intCast(y_final),
        .month = @intCast(m_raw),
        .day = @intCast(d),
    };
}

/// Howard Hinnant's `days_from_civil`. `m` is 1-based (1=Jan, 12=Dec).
pub fn daysFromCivil(y: i64, m: u8, d: u8) i64 {
    const y_adj: i64 = if (m <= 2) y - 1 else y;
    const era: i64 = @divFloor(y_adj, 400);
    const yoe: i64 = y_adj - era * 400;
    const m_adj: u8 = if (m <= 2) m + 9 else m - 3;
    const doy: i64 = @divFloor(153 * @as(i64, m_adj) + 2, 5) + @as(i64, d) - 1;
    const doe: i64 = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

test "partsFromTimestamp - epoch" {
    const p = partsFromTimestamp(0);
    try std.testing.expectEqual(@as(i32, 1970), p.year);
    try std.testing.expectEqual(@as(u8, 0), p.month);
    try std.testing.expectEqual(@as(u8, 1), p.day);
    try std.testing.expectEqual(@as(u8, 0), p.hour);
    try std.testing.expectEqual(@as(u8, 0), p.minute);
    try std.testing.expectEqual(@as(u8, 0), p.second);
    try std.testing.expectEqual(@as(u8, 4), p.weekday); // Thursday
}

test "partsFromTimestamp - known date" {
    // 2024-01-15T09:50:00.000Z = 1705312200000
    const p = partsFromTimestamp(1705312200000);
    try std.testing.expectEqual(@as(i32, 2024), p.year);
    try std.testing.expectEqual(@as(u8, 0), p.month);
    try std.testing.expectEqual(@as(u8, 15), p.day);
    try std.testing.expectEqual(@as(u8, 9), p.hour);
    try std.testing.expectEqual(@as(u8, 50), p.minute);
    try std.testing.expectEqual(@as(u8, 0), p.second);
    try std.testing.expectEqual(@as(u8, 1), p.weekday); // Monday
}

test "parseIsoDate - date only" {
    const ts = parseIsoDate("2024-01-15").?;
    try std.testing.expectEqual(@as(i64, 1705276800000), ts); // 2024-01-15T00:00:00Z
}

test "parseIsoDate - full" {
    const ts = parseIsoDate("2024-01-15T09:50:00Z").?;
    try std.testing.expectEqual(@as(i64, 1705312200000), ts);
}

test "parseIsoDate - fractional seconds" {
    const ts = parseIsoDate("2024-01-15T10:30:00.500Z").?;
    try std.testing.expectEqual(@as(i64, 1705314600500), ts);
}

test "timestampFromParts roundtrip" {
    const ts = timestampFromParts(2024, 0, 15, 10, 30, 0, 0);
    const p = partsFromTimestamp(ts);
    try std.testing.expectEqual(@as(i32, 2024), p.year);
    try std.testing.expectEqual(@as(u8, 0), p.month);
    try std.testing.expectEqual(@as(u8, 15), p.day);
}

test "two-digit year extension" {
    // Year 50 → 1950 (JS legacy)
    const ts = timestampFromParts(50, 0, 1, 0, 0, 0, 0);
    const p = partsFromTimestamp(ts);
    try std.testing.expectEqual(@as(i32, 1950), p.year);
}
