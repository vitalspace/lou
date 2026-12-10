//! Minimal Temporal API (Stage 3) for Lou.
//!
//! The implementation is deliberately UTC-only: Lou Date is UTC-only and the
//! system boundary is represented by `Temporal.Now`. Calendar arithmetic uses
//! the ISO 8601 proleptic Gregorian calendar and the same Hinnant civil-date
//! helpers as the Date builtin.

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = @import("../evaluator.zig").Environment;
const dateUtils = @import("date/date_utils.zig");
const throwError = @import("error.zig").throwError;

const Value = Types.Value;
const BuiltinResult = Types.BuiltinResult;
const DAY_MS: i64 = 86_400_000;
const DAY_NS: i64 = 86_400_000_000_000;

const DurationFields = struct {
    years: i64 = 0,
    months: i64 = 0,
    weeks: i64 = 0,
    days: i64 = 0,
    hours: i64 = 0,
    minutes: i64 = 0,
    seconds: i64 = 0,
    milliseconds: i64 = 0,
    microseconds: i64 = 0,
    nanoseconds: i64 = 0,

    fn negated(self: DurationFields) DurationFields {
        return .{
            .years = -self.years,
            .months = -self.months,
            .weeks = -self.weeks,
            .days = -self.days,
            .hours = -self.hours,
            .minutes = -self.minutes,
            .seconds = -self.seconds,
            .milliseconds = -self.milliseconds,
            .microseconds = -self.microseconds,
            .nanoseconds = -self.nanoseconds,
        };
    }

    fn isZero(self: DurationFields) bool {
        return self.years == 0 and self.months == 0 and self.weeks == 0 and self.days == 0 and
            self.hours == 0 and self.minutes == 0 and self.seconds == 0 and
            self.milliseconds == 0 and self.microseconds == 0 and self.nanoseconds == 0;
    }
};

fn fail(env: *Environment, subtype: []const u8, message: []const u8) BuiltinResult {
    _ = throwError(env, subtype, .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn makeObject(env: *Environment, tag: []const u8) !*Ast.ObjectValue {
    const obj = try Ast.ObjectValue.init(env.allocator);
    errdefer obj.deinit();
    obj.prototype = env.getBuiltinPrototype(tag);
    try env.objects.append(env.allocator, obj);
    try obj.slotSet("@@type", .{ .string = tag });
    return obj;
}

fn putInt(obj: *Ast.ObjectValue, name: []const u8, value: i64) !void {
    try obj.properties.put(name, .{ .integer = value });
}

fn putString(obj: *Ast.ObjectValue, name: []const u8, value: []const u8) !void {
    try obj.properties.put(name, .{ .string = value });
}

fn allocString(env: *Environment, comptime fmt: []const u8, args: anytype) ![]const u8 {
    var buf: [512]u8 = undefined;
    const formatted = try std.fmt.bufPrint(&buf, fmt, args);
    const text = try env.allocator.dupe(u8, formatted);
    try env.owned_strings.append(env.allocator, text);
    return text;
}

fn asInt(value: Value, default: i64) i64 {
    return switch (value) {
        .integer => |i| i,
        .float => |f| if (std.math.isNan(f) or std.math.isInf(f)) default else @intFromFloat(@trunc(f)),
        .boolean => |b| if (b) 1 else 0,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch default,
        else => default,
    };
}

fn argInt(args: []const Value, index: usize, default: i64) i64 {
    if (index >= args.len) return default;
    return asInt(args[index], default);
}

fn propInt(obj: *const Ast.ObjectValue, name: []const u8, default: i64) i64 {
    const value = obj.slotGet(name) orelse obj.properties.get(name) orelse return default;
    return asInt(value, default);
}

fn propString(obj: *const Ast.ObjectValue, name: []const u8, default: []const u8) []const u8 {
    const value = obj.slotGet(name) orelse obj.properties.get(name) orelse return default;
    return switch (value) {
        .string => |s| s,
        else => default,
    };
}

fn isLeapYear(year: i64) bool {
    return (@mod(year, 4) == 0 and @mod(year, 100) != 0) or @mod(year, 400) == 0;
}

fn daysInMonthOf(year: i64, month: i64) i64 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeapYear(year)) 29 else 28,
        else => 0,
    };
}

fn daysInYearOf(year: i64) i64 {
    return if (isLeapYear(year)) 366 else 365;
}

fn validDate(year: i64, month: i64, day: i64) bool {
    if (month < 1 or month > 12 or day < 1) return false;
    return day <= daysInMonthOf(year, month);
}

fn dateDays(year: i64, month: i64, day: i64) i64 {
    return dateUtils.daysFromCivil(year, @intCast(month), @intCast(day));
}

fn isoDayOfWeek(days: i64) i64 {
    // 1970-01-01 was a Thursday (ISO day 4).
    return @mod(days + 3, 7) + 1;
}

fn isoDayOfYear(year: i64, month: i64, day: i64) i64 {
    return dateDays(year, month, day) - dateDays(year, 1, 1) + 1;
}

fn isoWeekOfYear(year: i64, month: i64, day: i64) i64 {
    const days = dateDays(year, month, day);
    const doy = isoDayOfYear(year, month, day);
    const dow = isoDayOfWeek(days);
    var week = @divFloor(doy - dow + 10, 7);
    if (week < 1) {
        return isoWeekOfYear(year - 1, 12, 31);
    }
    const weeks_in_year = @divFloor(isoDayOfYear(year, 12, 31) - isoDayOfWeek(dateDays(year, 12, 31)) + 10, 7);
    if (week > weeks_in_year) week = 1;
    return week;
}

fn monthCode(month: i64) []const u8 {
    return switch (month) {
        1 => "M01",
        2 => "M02",
        3 => "M03",
        4 => "M04",
        5 => "M05",
        6 => "M06",
        7 => "M07",
        8 => "M08",
        9 => "M09",
        10 => "M10",
        11 => "M11",
        else => "M12",
    };
}

fn createPlainDate(env: *Environment, year: i64, month: i64, day: i64) !Value {
    if (!validDate(year, month, day)) return error.InvalidDate;
    const obj = try makeObject(env, "Temporal.PlainDate");
    try putInt(obj, "year", year);
    try putInt(obj, "month", month);
    try putInt(obj, "day", day);
    const days = dateDays(year, month, day);
    try putInt(obj, "dayOfWeek", isoDayOfWeek(days));
    try putInt(obj, "dayOfYear", isoDayOfYear(year, month, day));
    try putInt(obj, "weekOfYear", isoWeekOfYear(year, month, day));
    try putInt(obj, "daysInMonth", daysInMonthOf(year, month));
    try putInt(obj, "daysInYear", daysInYearOf(year));
    try putInt(obj, "monthsInYear", 12);
    try obj.properties.put("inLeapYear", .{ .boolean = isLeapYear(year) });
    try putString(obj, "monthCode", monthCode(month));
    try putString(obj, "calendar", "iso8601");
    try putString(obj, "era", if (year <= 0) "bce" else "ce");
    try putInt(obj, "eraYear", if (year <= 0) 1 - year else year);
    try putInt(obj, "@@days", days);
    return .{ .js_object = obj };
}

fn durationFromValue(value: Value) DurationFields {
    if (value != .js_object) return .{};
    const obj = value.js_object;
    return .{
        .years = propInt(obj, "years", 0),
        .months = propInt(obj, "months", 0),
        .weeks = propInt(obj, "weeks", 0),
        .days = propInt(obj, "days", 0),
        .hours = propInt(obj, "hours", 0),
        .minutes = propInt(obj, "minutes", 0),
        .seconds = propInt(obj, "seconds", 0),
        .milliseconds = propInt(obj, "milliseconds", 0),
        .microseconds = propInt(obj, "microseconds", 0),
        .nanoseconds = propInt(obj, "nanoseconds", 0),
    };
}

fn createDuration(env: *Environment, d: DurationFields) !Value {
    const obj = try makeObject(env, "Temporal.Duration");
    try putInt(obj, "years", d.years);
    try putInt(obj, "months", d.months);
    try putInt(obj, "weeks", d.weeks);
    try putInt(obj, "days", d.days);
    try putInt(obj, "hours", d.hours);
    try putInt(obj, "minutes", d.minutes);
    try putInt(obj, "seconds", d.seconds);
    try putInt(obj, "milliseconds", d.milliseconds);
    try putInt(obj, "microseconds", d.microseconds);
    try putInt(obj, "nanoseconds", d.nanoseconds);
    var sign: i64 = 0;
    const fields = [_]i64{ d.years, d.months, d.weeks, d.days, d.hours, d.minutes, d.seconds, d.milliseconds, d.microseconds, d.nanoseconds };
    for (fields) |field| {
        if (field != 0) {
            sign = if (field < 0) -1 else 1;
            break;
        }
    }
    try putInt(obj, "sign", sign);
    try obj.properties.put("blank", .{ .boolean = d.isZero() });
    return .{ .js_object = obj };
}

fn addMonthsToDate(year: i64, month: i64, day: i64, delta_months: i64) struct { year: i64, month: i64, day: i64 } {
    const total = year * 12 + (month - 1) + delta_months;
    const new_year = @divFloor(total, 12);
    const new_month = @mod(total, 12) + 1;
    const new_day = @min(day, daysInMonthOf(new_year, new_month));
    return .{ .year = new_year, .month = new_month, .day = new_day };
}

fn dateAdd(year: i64, month: i64, day: i64, d: DurationFields) struct { year: i64, month: i64, day: i64 } {
    const shifted = addMonthsToDate(year, month, day, d.years * 12 + d.months);
    const time_ns = d.hours * 3_600_000_000_000 + d.minutes * 60_000_000_000 + d.seconds * 1_000_000_000 + d.milliseconds * 1_000_000 + d.microseconds * 1_000 + d.nanoseconds;
    const total_days = dateDays(shifted.year, shifted.month, shifted.day) + d.weeks * 7 + d.days + @divFloor(time_ns, DAY_NS);
    const civil = dateUtils.civilFromDays(total_days);
    return .{ .year = civil.year, .month = civil.month, .day = civil.day };
}

fn dateDifferenceDays(a: *const Ast.ObjectValue, b: *const Ast.ObjectValue) i64 {
    return propInt(b, "@@days", 0) - propInt(a, "@@days", 0);
}

fn plainDateCtor(args: []const Value, env: *Environment) BuiltinResult {
    const year = argInt(args, 0, 0);
    const month = argInt(args, 1, 1);
    const day = argInt(args, 2, 1);
    const value = createPlainDate(env, year, month, day) catch return fail(env, "RangeError", "invalid ISO date");
    return .{ .value = value };
}

fn plainDateFrom(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return fail(env, "TypeError", "missing argument");
    const value = args[0];
    if (value == .js_object) {
        const obj = value.js_object;
        const tag = propString(obj, "@@type", "");
        if (std.mem.eql(u8, tag, "Temporal.PlainDate")) return .{ .value = value };
        const year = propInt(obj, "year", 0);
        const month = propInt(obj, "month", 1);
        const day = propInt(obj, "day", 1);
        const date = createPlainDate(env, year, month, day) catch return fail(env, "RangeError", "invalid ISO date");
        return .{ .value = date };
    }
    if (value == .string) {
        const ms = dateUtils.parseIsoDate(value.string) orelse return fail(env, "RangeError", "invalid ISO date");
        const parts = dateUtils.partsFromTimestamp(ms);
        const date = createPlainDate(env, parts.year, @as(i64, parts.month) + 1, parts.day) catch return fail(env, "RangeError", "invalid ISO date");
        return .{ .value = date };
    }
    return fail(env, "TypeError", "invalid PlainDate argument");
}

fn padDigits(value: i64, buf: []u8, width: usize) []const u8 {
    var v: u64 = if (value < 0) @intCast(-value) else @intCast(value);
    var i = width;
    while (i > 0) {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(v % 10));
        v /= 10;
    }
    return buf[0..width];
}

fn formatYear(year: i64, buf: []u8) ![]const u8 {
    if (year >= 0 and year <= 9999) {
        var v: u64 = @intCast(year);
        var i: usize = 4;
        while (i > 0) {
            i -= 1;
            buf[i] = '0' + @as(u8, @intCast(v % 10));
            v /= 10;
        }
        return buf[0..4];
    }
    var v: u64 = if (year < 0) @intCast(-year) else @intCast(year);
    var i: usize = 7;
    while (i > 1) {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(v % 10));
        v /= 10;
    }
    buf[0] = if (year < 0) '-' else '+';
    return buf[0..7];
}

fn formatDate(env: *Environment, year: i64, month: i64, day: i64) ![]const u8 {
    var ybuf: [16]u8 = undefined;
    var mbuf: [2]u8 = undefined;
    var dbuf: [2]u8 = undefined;
    const y = try formatYear(year, &ybuf);
    const m = padDigits(month, &mbuf, 2);
    const d = padDigits(day, &dbuf, 2);
    return allocString(env, "{s}-{s}-{s}", .{ y, m, d });
}

fn formatTime(env: *Environment, time_ns: i64) ![]const u8 {
    const total = @mod(time_ns, DAY_NS);
    const hour = @divFloor(total, 3_600_000_000_000);
    const minute = @divFloor(@mod(total, 3_600_000_000_000), 60_000_000_000);
    const second = @divFloor(@mod(total, 60_000_000_000), 1_000_000_000);
    const fraction = @mod(total, 1_000_000_000);
    var hbuf: [2]u8 = undefined;
    var mbuf: [2]u8 = undefined;
    var sbuf: [2]u8 = undefined;
    const h = padDigits(hour, &hbuf, 2);
    const m = padDigits(minute, &mbuf, 2);
    const s = padDigits(second, &sbuf, 2);
    if (fraction == 0) return allocString(env, "{s}:{s}:{s}", .{ h, m, s });
    var fbuf: [9]u8 = undefined;
    const f = padDigits(fraction, &fbuf, 9);
    var len: usize = 9;
    while (len > 0 and f[len - 1] == '0') len -= 1;
    return allocString(env, "{s}:{s}:{s}.{s}", .{ h, m, s, f[0..len] });
}

fn timeParts(time_ns: i64) struct { hour: i64, minute: i64, second: i64, millisecond: i64, microsecond: i64, nanosecond: i64 } {
    const total = @mod(time_ns, DAY_NS);
    return .{
        .hour = @divFloor(total, 3_600_000_000_000),
        .minute = @divFloor(@mod(total, 3_600_000_000_000), 60_000_000_000),
        .second = @divFloor(@mod(total, 60_000_000_000), 1_000_000_000),
        .millisecond = @divFloor(@mod(total, 1_000_000_000), 1_000_000),
        .microsecond = @divFloor(@mod(total, 1_000_000), 1_000),
        .nanosecond = @mod(total, 1_000),
    };
}

fn timeNsFromValue(obj: *const Ast.ObjectValue) i64 {
    return propInt(obj, "@@time_ns", 0);
}

fn validTime(hour: i64, minute: i64, second: i64, millisecond: i64, microsecond: i64, nanosecond: i64) bool {
    return hour >= 0 and hour <= 23 and minute >= 0 and minute <= 59 and second >= 0 and second <= 59 and
        millisecond >= 0 and millisecond <= 999 and microsecond >= 0 and microsecond <= 999 and
        nanosecond >= 0 and nanosecond <= 999;
}

fn createPlainTime(env: *Environment, hour: i64, minute: i64, second: i64, millisecond: i64, microsecond: i64, nanosecond: i64) !Value {
    if (!validTime(hour, minute, second, millisecond, microsecond, nanosecond)) return error.InvalidTime;
    const obj = try makeObject(env, "Temporal.PlainTime");
    try putInt(obj, "hour", hour);
    try putInt(obj, "minute", minute);
    try putInt(obj, "second", second);
    try putInt(obj, "millisecond", millisecond);
    try putInt(obj, "microsecond", microsecond);
    try putInt(obj, "nanosecond", nanosecond);
    const ns = hour * 3_600_000_000_000 + minute * 60_000_000_000 + second * 1_000_000_000 + millisecond * 1_000_000 + microsecond * 1_000 + nanosecond;
    try putInt(obj, "@@time_ns", ns);
    return .{ .js_object = obj };
}

fn createPlainDateTime(env: *Environment, year: i64, month: i64, day: i64, time_ns: i64) !Value {
    if (!validDate(year, month, day)) return error.InvalidDate;
    const t = timeParts(time_ns);
    if (!validTime(t.hour, t.minute, t.second, t.millisecond, t.microsecond, t.nanosecond)) return error.InvalidTime;
    const obj = try makeObject(env, "Temporal.PlainDateTime");
    try putInt(obj, "year", year);
    try putInt(obj, "month", month);
    try putInt(obj, "day", day);
    try putInt(obj, "hour", t.hour);
    try putInt(obj, "minute", t.minute);
    try putInt(obj, "second", t.second);
    try putInt(obj, "millisecond", t.millisecond);
    try putInt(obj, "microsecond", t.microsecond);
    try putInt(obj, "nanosecond", t.nanosecond);
    const days = dateDays(year, month, day);
    try putInt(obj, "dayOfWeek", isoDayOfWeek(days));
    try putInt(obj, "dayOfYear", isoDayOfYear(year, month, day));
    try putInt(obj, "weekOfYear", isoWeekOfYear(year, month, day));
    try putInt(obj, "daysInMonth", daysInMonthOf(year, month));
    try putInt(obj, "daysInYear", daysInYearOf(year));
    try putInt(obj, "monthsInYear", 12);
    try obj.properties.put("inLeapYear", .{ .boolean = isLeapYear(year) });
    try putString(obj, "monthCode", monthCode(month));
    try putString(obj, "calendar", "iso8601");
    try putInt(obj, "@@time_ns", @mod(time_ns, DAY_NS));
    try putInt(obj, "@@days", days);
    return .{ .js_object = obj };
}

fn appendFmt(out: *std.ArrayList(u8), allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
    var buf: [128]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, fmt, args);
    try out.appendSlice(allocator, text);
}

fn formatDuration(env: *Environment, d: DurationFields) ![]const u8 {
    if (d.isZero()) return try allocString(env, "PT0S", .{});
    const negative = d.years < 0 or d.months < 0 or d.weeks < 0 or d.days < 0 or d.hours < 0 or
        d.minutes < 0 or d.seconds < 0 or d.milliseconds < 0 or d.microseconds < 0 or d.nanoseconds < 0;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(env.allocator);
    if (negative) try out.append(env.allocator, '-');
    try out.append(env.allocator, 'P');
    if (d.years != 0) try appendFmt(&out, env.allocator, "{d}Y", .{if (d.years < 0) -d.years else d.years});
    if (d.months != 0) try appendFmt(&out, env.allocator, "{d}M", .{if (d.months < 0) -d.months else d.months});
    if (d.weeks != 0) try appendFmt(&out, env.allocator, "{d}W", .{if (d.weeks < 0) -d.weeks else d.weeks});
    if (d.days != 0) try appendFmt(&out, env.allocator, "{d}D", .{if (d.days < 0) -d.days else d.days});
    const has_time = d.hours != 0 or d.minutes != 0 or d.seconds != 0 or d.milliseconds != 0 or d.microseconds != 0 or d.nanoseconds != 0;
    if (has_time) {
        try out.append(env.allocator, 'T');
        if (d.hours != 0) try appendFmt(&out, env.allocator, "{d}H", .{if (d.hours < 0) -d.hours else d.hours});
        if (d.minutes != 0) try appendFmt(&out, env.allocator, "{d}M", .{if (d.minutes < 0) -d.minutes else d.minutes});
        const ms = if (d.milliseconds < 0) -d.milliseconds else d.milliseconds;
        const us = if (d.microseconds < 0) -d.microseconds else d.microseconds;
        const ns = if (d.nanoseconds < 0) -d.nanoseconds else d.nanoseconds;
        const fraction = ms * 1_000_000 + us * 1_000 + ns;
        const secs = if (d.seconds < 0) -d.seconds else d.seconds;
        if (secs != 0 or fraction != 0) {
            if (fraction == 0) {
                try appendFmt(&out, env.allocator, "{d}S", .{secs});
            } else {
                var fbuf: [9]u8 = undefined;
                const f = padDigits(fraction, &fbuf, 9);
                var len: usize = 9;
                while (len > 0 and f[len - 1] == '0') len -= 1;
                try appendFmt(&out, env.allocator, "{d}.{s}S", .{ secs, f[0..len] });
            }
        }
    }
    const text = try env.allocator.dupe(u8, out.items);
    try env.owned_strings.append(env.allocator, text);
    return text;
}

fn plainDateToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const obj = args[0].js_object;
    const text = formatDate(env, propInt(obj, "year", 0), propInt(obj, "month", 1), propInt(obj, "day", 1)) catch return fail(env, "RangeError", "invalid date");
    return .{ .value = .{ .string = text } };
}

fn plainDateEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = args[0].js_object;
    const b = args[1].js_object;
    const same = propInt(a, "year", 0) == propInt(b, "year", 0) and propInt(a, "month", 0) == propInt(b, "month", 0) and propInt(a, "day", 0) == propInt(b, "day", 0);
    return .{ .value = .{ .boolean = same } };
}

fn plainDateCompare(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = propInt(args[0].js_object, "@@days", 0);
    const b = propInt(args[1].js_object, "@@days", 0);
    return .{ .value = .{ .integer = if (a < b) -1 else if (a > b) 1 else 0 } };
}

fn plainDateAdd(args: []const Value, env: *Environment, subtract: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const obj = args[0].js_object;
    var d = durationFromValue(args[1]);
    if (subtract) d = d.negated();
    const result = dateAdd(propInt(obj, "year", 0), propInt(obj, "month", 1), propInt(obj, "day", 1), d);
    const value = createPlainDate(env, result.year, result.month, result.day) catch return fail(env, "RangeError", "invalid date");
    return .{ .value = value };
}

fn plainDateAddFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateAdd(args, env, false);
}

fn plainDateSubtractFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateAdd(args, env, true);
}

fn largestUnit(args: []const Value) []const u8 {
    if (args.len >= 3 and args[2] == .js_object) {
        return propString(args[2].js_object, "largestUnit", "auto");
    }
    return "auto";
}

fn plainDateUntil(args: []const Value, env: *Environment, since: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = args[0].js_object;
    const b = args[1].js_object;
    var ay = propInt(a, "year", 0);
    var am = propInt(a, "month", 1);
    var ad = propInt(a, "day", 1);
    const by = propInt(b, "year", 0);
    const bm = propInt(b, "month", 1);
    const bd = propInt(b, "day", 1);
    if (since) {
        ay = by;
        am = bm;
        ad = bd;
    }
    const unit = largestUnit(args);
    var years: i64 = 0;
    var months: i64 = 0;
    if (std.mem.eql(u8, unit, "year")) {
        var candidate = by - ay;
        var shifted = addMonthsToDate(ay, am, ad, candidate * 12);
        if (dateDays(shifted.year, shifted.month, shifted.day) > dateDays(by, bm, bd)) {
            candidate -= 1;
            shifted = addMonthsToDate(ay, am, ad, candidate * 12);
        }
        years = candidate;
        ay = shifted.year;
        am = shifted.month;
        ad = shifted.day;
    }
    if (std.mem.eql(u8, unit, "year") or std.mem.eql(u8, unit, "month")) {
        var candidate = (by - ay) * 12 + (bm - am);
        var shifted = addMonthsToDate(ay, am, ad, candidate);
        if (dateDays(shifted.year, shifted.month, shifted.day) > dateDays(by, bm, bd)) {
            candidate -= 1;
            shifted = addMonthsToDate(ay, am, ad, candidate);
        }
        months = candidate;
        ay = shifted.year;
        am = shifted.month;
        ad = shifted.day;
    }
    const days = dateDays(by, bm, bd) - dateDays(ay, am, ad);
    var d = DurationFields{ .years = years, .months = months, .days = days };
    if (since) d = d.negated();
    const value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn plainDateUntilFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateUntil(args, env, false);
}

fn plainDateSinceFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateUntil(args, env, true);
}

fn plainDateWith(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const obj = args[0].js_object;
    const fields = args[1].js_object;
    const year = propInt(fields, "year", propInt(obj, "year", 0));
    const month = propInt(fields, "month", propInt(obj, "month", 1));
    const day = propInt(fields, "day", propInt(obj, "day", 1));
    const value = createPlainDate(env, year, month, day) catch return fail(env, "RangeError", "invalid date");
    return .{ .value = value };
}

fn plainDateGetISOFields(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const obj = args[0].js_object;
    const out = makeObject(env, "Object") catch return fail(env, "RangeError", "out of memory");
    putInt(out, "isoYear", propInt(obj, "year", 0)) catch {};
    putInt(out, "isoMonth", propInt(obj, "month", 1)) catch {};
    putInt(out, "isoDay", propInt(obj, "day", 1)) catch {};
    return .{ .value = .{ .js_object = out } };
}

fn parseTimeString(text: []const u8) ?i64 {
    if (text.len < 5) return null;
    const hour = std.fmt.parseInt(i64, text[0..2], 10) catch return null;
    if (text[2] != ':') return null;
    const minute = std.fmt.parseInt(i64, text[3..5], 10) catch return null;
    var second: i64 = 0;
    var fraction: i64 = 0;
    if (text.len >= 8 and text[5] == ':') {
        second = std.fmt.parseInt(i64, text[6..8], 10) catch return null;
        if (text.len > 8 and text[8] == '.') {
            var i: usize = 9;
            var value: i64 = 0;
            while (i < text.len and text[i] >= '0' and text[i] <= '9') : (i += 1) {
                if (i - 9 < 9) {
                    value = value * 10 + (text[i] - '0');
                }
            }
            const used = @min(i - 9, 9);
            var pad: usize = used;
            while (pad < 9) : (pad += 1) value *= 10;
            fraction = value;
        }
    }
    if (!validTime(hour, minute, second, 0, 0, 0)) return null;
    return hour * 3_600_000_000_000 + minute * 60_000_000_000 + second * 1_000_000_000 + fraction;
}

fn plainTimeCtor(args: []const Value, env: *Environment) BuiltinResult {
    const value = createPlainTime(env, argInt(args, 0, 0), argInt(args, 1, 0), argInt(args, 2, 0), argInt(args, 3, 0), argInt(args, 4, 0), argInt(args, 5, 0)) catch return fail(env, "RangeError", "invalid ISO time");
    return .{ .value = value };
}

fn plainTimeFrom(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return fail(env, "TypeError", "missing argument");
    const value = args[0];
    if (value == .js_object) {
        const obj = value.js_object;
        if (std.mem.eql(u8, propString(obj, "@@type", ""), "Temporal.PlainTime")) return .{ .value = value };
        const time = createPlainTime(env, propInt(obj, "hour", 0), propInt(obj, "minute", 0), propInt(obj, "second", 0), propInt(obj, "millisecond", 0), propInt(obj, "microsecond", 0), propInt(obj, "nanosecond", 0)) catch return fail(env, "RangeError", "invalid ISO time");
        return .{ .value = time };
    }
    if (value == .string) {
        const ns = parseTimeString(value.string) orelse return fail(env, "RangeError", "invalid ISO time");
        const t = timeParts(ns);
        const time = createPlainTime(env, t.hour, t.minute, t.second, t.millisecond, t.microsecond, t.nanosecond) catch return fail(env, "RangeError", "invalid ISO time");
        return .{ .value = time };
    }
    return fail(env, "TypeError", "invalid PlainTime argument");
}

fn plainTimeToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const text = formatTime(env, timeNsFromValue(args[0].js_object)) catch return fail(env, "RangeError", "invalid time");
    return .{ .value = .{ .string = text } };
}

fn plainTimeAdd(args: []const Value, env: *Environment, subtract: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return fail(env, "TypeError", "invalid arguments");
    var d = durationFromValue(args[1]);
    if (subtract) d = d.negated();
    const delta = d.hours * 3_600_000_000_000 + d.minutes * 60_000_000_000 + d.seconds * 1_000_000_000 + d.milliseconds * 1_000_000 + d.microseconds * 1_000 + d.nanoseconds;
    const total = @mod(timeNsFromValue(args[0].js_object) + delta, DAY_NS);
    const t = timeParts(total);
    const value = createPlainTime(env, t.hour, t.minute, t.second, t.millisecond, t.microsecond, t.nanosecond) catch return fail(env, "RangeError", "invalid time");
    return .{ .value = value };
}

fn plainTimeAddFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainTimeAdd(args, env, false);
}

fn plainTimeSubtractFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainTimeAdd(args, env, true);
}

fn durationFromNs(ns: i64) DurationFields {
    var rest = ns;
    const sign: i64 = if (rest < 0) -1 else 1;
    if (rest < 0) rest = -rest;
    const hours = @divFloor(rest, 3_600_000_000_000);
    rest = @mod(rest, 3_600_000_000_000);
    const minutes = @divFloor(rest, 60_000_000_000);
    rest = @mod(rest, 60_000_000_000);
    const seconds = @divFloor(rest, 1_000_000_000);
    rest = @mod(rest, 1_000_000_000);
    return .{
        .hours = hours * sign,
        .minutes = minutes * sign,
        .seconds = seconds * sign,
        .milliseconds = @divFloor(rest, 1_000_000) * sign,
        .microseconds = @divFloor(@mod(rest, 1_000_000), 1_000) * sign,
        .nanoseconds = @mod(rest, 1_000) * sign,
    };
}

fn plainTimeUntil(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const delta = timeNsFromValue(args[1].js_object) - timeNsFromValue(args[0].js_object);
    const value = createDuration(env, durationFromNs(delta)) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn plainTimeSince(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const delta = timeNsFromValue(args[0].js_object) - timeNsFromValue(args[1].js_object);
    const value = createDuration(env, durationFromNs(delta)) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn plainTimeEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    return .{ .value = .{ .boolean = timeNsFromValue(args[0].js_object) == timeNsFromValue(args[1].js_object) } };
}

fn plainTimeCompare(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = timeNsFromValue(args[0].js_object);
    const b = timeNsFromValue(args[1].js_object);
    return .{ .value = .{ .integer = if (a < b) -1 else if (a > b) 1 else 0 } };
}

fn plainTimeWith(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const obj = args[0].js_object;
    const fields = args[1].js_object;
    const ns = timeNsFromValue(obj);
    const t = timeParts(ns);
    const value = createPlainTime(env, propInt(fields, "hour", t.hour), propInt(fields, "minute", t.minute), propInt(fields, "second", t.second), propInt(fields, "millisecond", t.millisecond), propInt(fields, "microsecond", t.microsecond), propInt(fields, "nanosecond", t.nanosecond)) catch return fail(env, "RangeError", "invalid time");
    return .{ .value = value };
}

fn parseDateTimeString(text: []const u8) ?struct { year: i64, month: i64, day: i64, time_ns: i64 } {
    const t_index = std.mem.indexOfScalar(u8, text, 'T') orelse {
        const ms = dateUtils.parseIsoDate(text) orelse return null;
        const p = dateUtils.partsFromTimestamp(ms);
        return .{ .year = p.year, .month = @as(i64, p.month) + 1, .day = p.day, .time_ns = 0 };
    };
    const ms = dateUtils.parseIsoDate(text[0..t_index]) orelse return null;
    const p = dateUtils.partsFromTimestamp(ms);
    const time_ns = parseTimeString(text[t_index + 1 ..]) orelse return null;
    return .{ .year = p.year, .month = @as(i64, p.month) + 1, .day = p.day, .time_ns = time_ns };
}

fn plainDateTimeCtor(args: []const Value, env: *Environment) BuiltinResult {
    const time_ns = argInt(args, 3, 0) * 3_600_000_000_000 + argInt(args, 4, 0) * 60_000_000_000 + argInt(args, 5, 0) * 1_000_000_000 + argInt(args, 6, 0) * 1_000_000 + argInt(args, 7, 0) * 1_000 + argInt(args, 8, 0);
    const value = createPlainDateTime(env, argInt(args, 0, 0), argInt(args, 1, 1), argInt(args, 2, 1), time_ns) catch return fail(env, "RangeError", "invalid ISO date/time");
    return .{ .value = value };
}

fn plainDateTimeFrom(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return fail(env, "TypeError", "missing argument");
    const value = args[0];
    if (value == .js_object) {
        const obj = value.js_object;
        if (std.mem.eql(u8, propString(obj, "@@type", ""), "Temporal.PlainDateTime")) return .{ .value = value };
        const time_ns = propInt(obj, "hour", 0) * 3_600_000_000_000 + propInt(obj, "minute", 0) * 60_000_000_000 + propInt(obj, "second", 0) * 1_000_000_000 + propInt(obj, "millisecond", 0) * 1_000_000 + propInt(obj, "microsecond", 0) * 1_000 + propInt(obj, "nanosecond", 0);
        const dt = createPlainDateTime(env, propInt(obj, "year", 0), propInt(obj, "month", 1), propInt(obj, "day", 1), time_ns) catch return fail(env, "RangeError", "invalid ISO date/time");
        return .{ .value = dt };
    }
    if (value == .string) {
        const parsed = parseDateTimeString(value.string) orelse return fail(env, "RangeError", "invalid ISO date/time");
        const dt = createPlainDateTime(env, parsed.year, parsed.month, parsed.day, parsed.time_ns) catch return fail(env, "RangeError", "invalid ISO date/time");
        return .{ .value = dt };
    }
    return fail(env, "TypeError", "invalid PlainDateTime argument");
}

fn plainDateTimeToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const obj = args[0].js_object;
    const date = formatDate(env, propInt(obj, "year", 0), propInt(obj, "month", 1), propInt(obj, "day", 1)) catch return fail(env, "RangeError", "invalid date");
    const time = formatTime(env, timeNsFromValue(obj)) catch return fail(env, "RangeError", "invalid time");
    const text = allocString(env, "{s}T{s}", .{ date, time }) catch return fail(env, "RangeError", "out of memory");
    return .{ .value = .{ .string = text } };
}

fn plainDateTimeAdd(args: []const Value, env: *Environment, subtract: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const obj = args[0].js_object;
    var d = durationFromValue(args[1]);
    if (subtract) d = d.negated();
    const shifted = dateAdd(propInt(obj, "year", 0), propInt(obj, "month", 1), propInt(obj, "day", 1), d);
    const time_delta = d.hours * 3_600_000_000_000 + d.minutes * 60_000_000_000 + d.seconds * 1_000_000_000 + d.milliseconds * 1_000_000 + d.microseconds * 1_000 + d.nanoseconds;
    const total_time = timeNsFromValue(obj) + time_delta;
    const carry = @divFloor(total_time, DAY_NS);
    const normalized = @mod(total_time, DAY_NS);
    const civil = dateUtils.civilFromDays(dateDays(shifted.year, shifted.month, shifted.day) + carry);
    const value = createPlainDateTime(env, civil.year, civil.month, civil.day, normalized) catch return fail(env, "RangeError", "invalid date/time");
    return .{ .value = value };
}

fn plainDateTimeAddFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateTimeAdd(args, env, false);
}

fn plainDateTimeSubtractFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateTimeAdd(args, env, true);
}

fn plainDateTimeToPlainDate(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const obj = args[0].js_object;
    const value = createPlainDate(env, propInt(obj, "year", 0), propInt(obj, "month", 1), propInt(obj, "day", 1)) catch return fail(env, "RangeError", "invalid date");
    return .{ .value = value };
}

fn plainDateTimeToPlainTime(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const t = timeParts(timeNsFromValue(args[0].js_object));
    const value = createPlainTime(env, t.hour, t.minute, t.second, t.millisecond, t.microsecond, t.nanosecond) catch return fail(env, "RangeError", "invalid time");
    return .{ .value = value };
}

fn plainDateTimeUntil(args: []const Value, env: *Environment, since: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = args[0].js_object;
    const b = args[1].js_object;
    const a_ns = propInt(a, "@@days", 0) * DAY_NS + timeNsFromValue(a);
    const b_ns = propInt(b, "@@days", 0) * DAY_NS + timeNsFromValue(b);
    var delta = b_ns - a_ns;
    if (since) delta = -delta;
    const days = @divFloor(delta, DAY_NS);
    const rest = @mod(delta, DAY_NS);
    var d = durationFromNs(rest);
    d.days = days;
    const value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn plainDateTimeUntilFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateTimeUntil(args, env, false);
}

fn plainDateTimeSinceFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainDateTimeUntil(args, env, true);
}

fn plainDateTimeEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = args[0].js_object;
    const b = args[1].js_object;
    const same = propInt(a, "@@days", 0) == propInt(b, "@@days", 0) and timeNsFromValue(a) == timeNsFromValue(b);
    return .{ .value = .{ .boolean = same } };
}

fn plainDateTimeCompare(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = args[0].js_object;
    const b = args[1].js_object;
    const a_ns = propInt(a, "@@days", 0) * DAY_NS + timeNsFromValue(a);
    const b_ns = propInt(b, "@@days", 0) * DAY_NS + timeNsFromValue(b);
    return .{ .value = .{ .integer = if (a_ns < b_ns) -1 else if (a_ns > b_ns) 1 else 0 } };
}

fn plainDateTimeWith(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const obj = args[0].js_object;
    const fields = args[1].js_object;
    const t = timeParts(timeNsFromValue(obj));
    const time_ns = propInt(fields, "hour", t.hour) * 3_600_000_000_000 + propInt(fields, "minute", t.minute) * 60_000_000_000 + propInt(fields, "second", t.second) * 1_000_000_000 + propInt(fields, "millisecond", t.millisecond) * 1_000_000 + propInt(fields, "microsecond", t.microsecond) * 1_000 + propInt(fields, "nanosecond", t.nanosecond);
    const value = createPlainDateTime(env, propInt(fields, "year", propInt(obj, "year", 0)), propInt(fields, "month", propInt(obj, "month", 1)), propInt(fields, "day", propInt(obj, "day", 1)), time_ns) catch return fail(env, "RangeError", "invalid date/time");
    return .{ .value = value };
}

fn durationCtor(args: []const Value, env: *Environment) BuiltinResult {
    const d = DurationFields{
        .years = argInt(args, 0, 0),
        .months = argInt(args, 1, 0),
        .weeks = argInt(args, 2, 0),
        .days = argInt(args, 3, 0),
        .hours = argInt(args, 4, 0),
        .minutes = argInt(args, 5, 0),
        .seconds = argInt(args, 6, 0),
        .milliseconds = argInt(args, 7, 0),
        .microseconds = argInt(args, 8, 0),
        .nanoseconds = argInt(args, 9, 0),
    };
    const value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn durationFrom(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return fail(env, "TypeError", "missing argument");
    const value = args[0];
    if (value == .js_object) {
        if (std.mem.eql(u8, propString(value.js_object, "@@type", ""), "Temporal.Duration")) return .{ .value = value };
        const d = durationFromValue(value);
        return .{ .value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration") };
    }
    if (value == .string) {
        const d = parseDurationString(value.string) orelse return fail(env, "RangeError", "invalid duration");
        return .{ .value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration") };
    }
    return fail(env, "TypeError", "invalid Duration argument");
}

fn parseDurationString(text: []const u8) ?DurationFields {
    if (text.len < 2 or (text[0] != 'P' and text[0] != '-' and text[0] != '+')) return null;
    var i: usize = 0;
    var sign: i64 = 1;
    if (text[i] == '-') {
        sign = -1;
        i += 1;
    } else if (text[i] == '+') i += 1;
    if (i >= text.len or text[i] != 'P') return null;
    i += 1;
    var d = DurationFields{};
    var in_time = false;
    var number: i64 = 0;
    var has_number = false;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c >= '0' and c <= '9') {
            number = number * 10 + (c - '0');
            has_number = true;
            continue;
        }
        if (c == 'T') {
            in_time = true;
            has_number = false;
            continue;
        }
        if (!has_number) return null;
        switch (c) {
            'Y' => d.years = number * sign,
            'M' => {
                if (in_time) d.minutes = number * sign else d.months = number * sign;
            },
            'W' => d.weeks = number * sign,
            'D' => d.days = number * sign,
            'H' => d.hours = number * sign,
            'S' => d.seconds = number * sign,
            else => return null,
        }
        number = 0;
        has_number = false;
    }
    return d;
}

fn durationToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const text = formatDuration(env, durationFromValue(args[0])) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = .{ .string = text } };
}

fn durationNegated(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const value = createDuration(env, durationFromValue(args[0]).negated()) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn durationAbs(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    var d = durationFromValue(args[0]);
    if (d.years < 0) d.years = -d.years;
    if (d.months < 0) d.months = -d.months;
    if (d.weeks < 0) d.weeks = -d.weeks;
    if (d.days < 0) d.days = -d.days;
    if (d.hours < 0) d.hours = -d.hours;
    if (d.minutes < 0) d.minutes = -d.minutes;
    if (d.seconds < 0) d.seconds = -d.seconds;
    if (d.milliseconds < 0) d.milliseconds = -d.milliseconds;
    if (d.microseconds < 0) d.microseconds = -d.microseconds;
    if (d.nanoseconds < 0) d.nanoseconds = -d.nanoseconds;
    const value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn durationAdd(args: []const Value, env: *Environment, subtract: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = durationFromValue(args[0]);
    var b = durationFromValue(args[1]);
    if (subtract) b = b.negated();
    const value = createDuration(env, .{
        .years = a.years + b.years,
        .months = a.months + b.months,
        .weeks = a.weeks + b.weeks,
        .days = a.days + b.days,
        .hours = a.hours + b.hours,
        .minutes = a.minutes + b.minutes,
        .seconds = a.seconds + b.seconds,
        .milliseconds = a.milliseconds + b.milliseconds,
        .microseconds = a.microseconds + b.microseconds,
        .nanoseconds = a.nanoseconds + b.nanoseconds,
    }) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn durationAddFn(args: []const Value, env: *Environment) BuiltinResult {
    return durationAdd(args, env, false);
}

fn durationSubtractFn(args: []const Value, env: *Environment) BuiltinResult {
    return durationAdd(args, env, true);
}

fn durationWith(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const base = durationFromValue(args[0]);
    const fields = args[1].js_object;
    const value = createDuration(env, .{
        .years = propInt(fields, "years", base.years),
        .months = propInt(fields, "months", base.months),
        .weeks = propInt(fields, "weeks", base.weeks),
        .days = propInt(fields, "days", base.days),
        .hours = propInt(fields, "hours", base.hours),
        .minutes = propInt(fields, "minutes", base.minutes),
        .seconds = propInt(fields, "seconds", base.seconds),
        .milliseconds = propInt(fields, "milliseconds", base.milliseconds),
        .microseconds = propInt(fields, "microseconds", base.microseconds),
        .nanoseconds = propInt(fields, "nanoseconds", base.nanoseconds),
    }) catch return fail(env, "RangeError", "invalid duration");
    return .{ .value = value };
}

fn parseInstantMs(text_in: []const u8) ?i64 {
    var text = text_in;
    if (text.len > 0 and text[text.len - 1] == 'Z') text = text[0 .. text.len - 1];
    var offset_minutes: i64 = 0;
    var cut = text.len;
    var i: usize = text.len;
    while (i > 10) {
        i -= 1;
        if (text[i] == '+' or text[i] == '-') {
            if (i >= 10 and text[i - 1] != 'T') {
                const sign: i64 = if (text[i] == '-') -1 else 1;
                const hh = std.fmt.parseInt(i64, text[i + 1 .. @min(i + 3, text.len)], 10) catch return null;
                var mm: i64 = 0;
                if (i + 4 <= text.len and text[i + 3] == ':') mm = std.fmt.parseInt(i64, text[i + 4 .. @min(i + 6, text.len)], 10) catch 0;
                offset_minutes = sign * (hh * 60 + mm);
                cut = i;
                break;
            }
        }
    }
    const core = text[0..cut];
    const ms = dateUtils.parseIsoDate(core) orelse return null;
    return ms - offset_minutes * 60_000;
}

fn createInstant(env: *Environment, ms: i64) !Value {
    const obj = try makeObject(env, "Temporal.Instant");
    try putInt(obj, "@@epoch_ms", ms);
    try putInt(obj, "epochMilliseconds", ms);
    return .{ .js_object = obj };
}

fn formatInstant(env: *Environment, ms: i64) ![]const u8 {
    const parts = dateUtils.partsFromTimestamp(ms);
    const date = try formatDate(env, parts.year, @as(i64, parts.month) + 1, parts.day);
    const time = try formatTime(env, @mod(ms, DAY_MS) * 1_000_000);
    return allocString(env, "{s}T{s}Z", .{ date, time });
}

fn instantCtor(args: []const Value, env: *Environment) BuiltinResult {
    _ = args;
    return fail(env, "TypeError", "Temporal.Instant has no public constructor, use Instant.from()");
}

fn instantFrom(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return fail(env, "TypeError", "missing argument");
    if (args[0] == .js_object) {
        if (std.mem.eql(u8, propString(args[0].js_object, "@@type", ""), "Temporal.Instant")) return .{ .value = args[0] };
    }
    if (args[0] == .string) {
        const ms = parseInstantMs(args[0].string) orelse return fail(env, "RangeError", "invalid ISO instant");
        return .{ .value = createInstant(env, ms) catch return fail(env, "RangeError", "out of memory") };
    }
    return fail(env, "TypeError", "invalid Instant argument");
}

fn instantFromEpochMilliseconds(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .integer) return fail(env, "TypeError", "epochMilliseconds must be an integer");
    return .{ .value = createInstant(env, args[0].integer) catch return fail(env, "RangeError", "out of memory") };
}

fn instantToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const text = formatInstant(env, propInt(args[0].js_object, "@@epoch_ms", 0)) catch return fail(env, "RangeError", "invalid instant");
    return .{ .value = .{ .string = text } };
}

fn durationToMs(d: DurationFields) i64 {
    return d.days * DAY_MS + d.weeks * 7 * DAY_MS + d.hours * 3_600_000 + d.minutes * 60_000 + d.seconds * 1_000 + d.milliseconds;
}

fn instantAdd(args: []const Value, env: *Environment, subtract: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return fail(env, "TypeError", "invalid arguments");
    var d = durationFromValue(args[1]);
    if (subtract) d = d.negated();
    const ms = propInt(args[0].js_object, "@@epoch_ms", 0) + durationToMs(d);
    return .{ .value = createInstant(env, ms) catch return fail(env, "RangeError", "out of memory") };
}

fn instantAddFn(args: []const Value, env: *Environment) BuiltinResult {
    return instantAdd(args, env, false);
}
fn instantSubtractFn(args: []const Value, env: *Environment) BuiltinResult {
    return instantAdd(args, env, true);
}

fn instantUntil(args: []const Value, env: *Environment, since: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    var delta = propInt(args[1].js_object, "@@epoch_ms", 0) - propInt(args[0].js_object, "@@epoch_ms", 0);
    if (since) delta = -delta;
    const days = @divFloor(delta, DAY_MS);
    const rest = @mod(delta, DAY_MS);
    const d = DurationFields{ .days = days, .hours = @divFloor(rest, 3_600_000), .minutes = @divFloor(@mod(rest, 3_600_000), 60_000), .seconds = @divFloor(@mod(rest, 60_000), 1_000), .milliseconds = @mod(rest, 1_000) };
    return .{ .value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration") };
}

fn instantUntilFn(args: []const Value, env: *Environment) BuiltinResult {
    return instantUntil(args, env, false);
}
fn instantSinceFn(args: []const Value, env: *Environment) BuiltinResult {
    return instantUntil(args, env, true);
}

fn instantEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    return .{ .value = .{ .boolean = propInt(args[0].js_object, "@@epoch_ms", 0) == propInt(args[1].js_object, "@@epoch_ms", 0) } };
}

fn instantCompare(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = propInt(args[0].js_object, "@@epoch_ms", 0);
    const b = propInt(args[1].js_object, "@@epoch_ms", 0);
    return .{ .value = .{ .integer = if (a < b) -1 else if (a > b) 1 else 0 } };
}

fn createZonedDateTime(env: *Environment, ms: i64, tz: []const u8) !Value {
    const parts = dateUtils.partsFromTimestamp(ms);
    const obj = try makeObject(env, "Temporal.ZonedDateTime");
    try putInt(obj, "@@epoch_ms", ms);
    try putInt(obj, "epochMilliseconds", ms);
    try putInt(obj, "year", parts.year);
    try putInt(obj, "month", @as(i64, parts.month) + 1);
    try putInt(obj, "day", parts.day);
    try putInt(obj, "hour", parts.hour);
    try putInt(obj, "minute", parts.minute);
    try putInt(obj, "second", parts.second);
    try putInt(obj, "millisecond", parts.millisecond);
    try putInt(obj, "microsecond", 0);
    try putInt(obj, "nanosecond", 0);
    try putString(obj, "timeZoneId", tz);
    try putString(obj, "timezone", tz);
    try putString(obj, "calendar", "iso8601");
    try putString(obj, "offset", "+00:00");
    return .{ .js_object = obj };
}

fn zonedToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const obj = args[0].js_object;
    const ms = propInt(obj, "@@epoch_ms", 0);
    const parts = dateUtils.partsFromTimestamp(ms);
    const date = formatDate(env, parts.year, @as(i64, parts.month) + 1, parts.day) catch return fail(env, "RangeError", "invalid date");
    const time = formatTime(env, @mod(ms, DAY_MS) * 1_000_000) catch return fail(env, "RangeError", "invalid time");
    const tz = propString(obj, "timeZoneId", "UTC");
    const text = allocString(env, "{s}T{s}+00:00[{s}]", .{ date, time, tz }) catch return fail(env, "RangeError", "out of memory");
    return .{ .value = .{ .string = text } };
}

fn zonedToInstant(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    return .{ .value = createInstant(env, propInt(args[0].js_object, "@@epoch_ms", 0)) catch return fail(env, "RangeError", "out of memory") };
}

fn zonedAdd(args: []const Value, env: *Environment, subtract: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return fail(env, "TypeError", "invalid arguments");
    var d = durationFromValue(args[1]);
    if (subtract) d = d.negated();
    return .{ .value = createZonedDateTime(env, propInt(args[0].js_object, "@@epoch_ms", 0) + durationToMs(d), propString(args[0].js_object, "timeZoneId", "UTC")) catch return fail(env, "RangeError", "out of memory") };
}

fn zonedAddFn(args: []const Value, env: *Environment) BuiltinResult {
    return zonedAdd(args, env, false);
}
fn zonedSubtractFn(args: []const Value, env: *Environment) BuiltinResult {
    return zonedAdd(args, env, true);
}

fn createPlainYearMonth(env: *Environment, year: i64, month: i64) !Value {
    if (month < 1 or month > 12) return error.InvalidDate;
    const obj = try makeObject(env, "Temporal.PlainYearMonth");
    try putInt(obj, "year", year);
    try putInt(obj, "month", month);
    try putInt(obj, "daysInMonth", daysInMonthOf(year, month));
    try putInt(obj, "daysInYear", daysInYearOf(year));
    try putInt(obj, "monthsInYear", 12);
    try obj.properties.put("inLeapYear", .{ .boolean = isLeapYear(year) });
    try putString(obj, "monthCode", monthCode(month));
    try putString(obj, "calendar", "iso8601");
    return .{ .js_object = obj };
}

fn plainYearMonthCtor(args: []const Value, env: *Environment) BuiltinResult {
    return .{ .value = createPlainYearMonth(env, argInt(args, 0, 0), argInt(args, 1, 1)) catch return fail(env, "RangeError", "invalid ISO year-month") };
}

fn plainYearMonthFrom(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return fail(env, "TypeError", "missing argument");
    if (args[0] == .js_object) {
        const obj = args[0].js_object;
        if (std.mem.eql(u8, propString(obj, "@@type", ""), "Temporal.PlainYearMonth")) return .{ .value = args[0] };
        return .{ .value = createPlainYearMonth(env, propInt(obj, "year", 0), propInt(obj, "month", 1)) catch return fail(env, "RangeError", "invalid ISO year-month") };
    }
    if (args[0] == .string) {
        const text = args[0].string;
        const dash = std.mem.indexOfScalar(u8, text, '-') orelse return fail(env, "RangeError", "invalid ISO year-month");
        const year = std.fmt.parseInt(i64, text[0..dash], 10) catch return fail(env, "RangeError", "invalid ISO year-month");
        const month = std.fmt.parseInt(i64, text[dash + 1 ..], 10) catch return fail(env, "RangeError", "invalid ISO year-month");
        return .{ .value = createPlainYearMonth(env, year, month) catch return fail(env, "RangeError", "invalid ISO year-month") };
    }
    return fail(env, "TypeError", "invalid PlainYearMonth argument");
}

fn plainYearMonthToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const obj = args[0].js_object;
    var ybuf: [16]u8 = undefined;
    const y = formatYear(propInt(obj, "year", 0), &ybuf) catch return fail(env, "RangeError", "invalid year");
    var mbuf: [2]u8 = undefined;
    const m = padDigits(propInt(obj, "month", 1), &mbuf, 2);
    const text = allocString(env, "{s}-{s}", .{ y, m }) catch return fail(env, "RangeError", "out of memory");
    return .{ .value = .{ .string = text } };
}

fn plainYearMonthAdd(args: []const Value, env: *Environment, subtract: bool) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return fail(env, "TypeError", "invalid arguments");
    var d = durationFromValue(args[1]);
    if (subtract) d = d.negated();
    const shifted = addMonthsToDate(propInt(args[0].js_object, "year", 0), propInt(args[0].js_object, "month", 1), 1, d.years * 12 + d.months);
    return .{ .value = createPlainYearMonth(env, shifted.year, shifted.month) catch return fail(env, "RangeError", "invalid year-month") };
}

fn plainYearMonthAddFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainYearMonthAdd(args, env, false);
}
fn plainYearMonthSubtractFn(args: []const Value, env: *Environment) BuiltinResult {
    return plainYearMonthAdd(args, env, true);
}

fn plainYearMonthUntil(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const months = (propInt(args[1].js_object, "year", 0) - propInt(args[0].js_object, "year", 0)) * 12 + (propInt(args[1].js_object, "month", 1) - propInt(args[0].js_object, "month", 1));
    const d = DurationFields{ .years = @divTrunc(months, 12), .months = @mod(months, 12) };
    return .{ .value = createDuration(env, d) catch return fail(env, "RangeError", "invalid duration") };
}

fn plainYearMonthEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const same = propInt(args[0].js_object, "year", 0) == propInt(args[1].js_object, "year", 0) and propInt(args[0].js_object, "month", 0) == propInt(args[1].js_object, "month", 0);
    return .{ .value = .{ .boolean = same } };
}

fn plainYearMonthCompare(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const a = propInt(args[0].js_object, "year", 0) * 12 + propInt(args[0].js_object, "month", 0);
    const b = propInt(args[1].js_object, "year", 0) * 12 + propInt(args[1].js_object, "month", 0);
    return .{ .value = .{ .integer = if (a < b) -1 else if (a > b) 1 else 0 } };
}

fn plainYearMonthToPlainDate(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    return .{ .value = createPlainDate(env, propInt(args[0].js_object, "year", 0), propInt(args[0].js_object, "month", 1), propInt(args[1].js_object, "day", 1)) catch return fail(env, "RangeError", "invalid date") };
}

fn createPlainMonthDay(env: *Environment, month: i64, day: i64) !Value {
    if (month < 1 or month > 12 or day < 1 or day > daysInMonthOf(1972, month)) return error.InvalidDate;
    const obj = try makeObject(env, "Temporal.PlainMonthDay");
    try putInt(obj, "month", month);
    try putInt(obj, "day", day);
    try putString(obj, "monthCode", monthCode(month));
    try putString(obj, "calendar", "iso8601");
    return .{ .js_object = obj };
}

fn plainMonthDayCtor(args: []const Value, env: *Environment) BuiltinResult {
    return .{ .value = createPlainMonthDay(env, argInt(args, 0, 1), argInt(args, 1, 1)) catch return fail(env, "RangeError", "invalid ISO month-day") };
}

fn plainMonthDayFrom(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return fail(env, "TypeError", "missing argument");
    if (args[0] == .js_object) {
        const obj = args[0].js_object;
        if (std.mem.eql(u8, propString(obj, "@@type", ""), "Temporal.PlainMonthDay")) return .{ .value = args[0] };
        return .{ .value = createPlainMonthDay(env, propInt(obj, "month", 1), propInt(obj, "day", 1)) catch return fail(env, "RangeError", "invalid ISO month-day") };
    }
    if (args[0] == .string) {
        var text = args[0].string;
        if (std.mem.startsWith(u8, text, "--")) text = text[2..];
        const dash = std.mem.indexOfScalar(u8, text, '-') orelse return fail(env, "RangeError", "invalid ISO month-day");
        const month = std.fmt.parseInt(i64, text[0..dash], 10) catch return fail(env, "RangeError", "invalid ISO month-day");
        const day = std.fmt.parseInt(i64, text[dash + 1 ..], 10) catch return fail(env, "RangeError", "invalid ISO month-day");
        return .{ .value = createPlainMonthDay(env, month, day) catch return fail(env, "RangeError", "invalid ISO month-day") };
    }
    return fail(env, "TypeError", "invalid PlainMonthDay argument");
}

fn plainMonthDayToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    var mbuf: [2]u8 = undefined;
    var dbuf: [2]u8 = undefined;
    const m = padDigits(propInt(args[0].js_object, "month", 1), &mbuf, 2);
    const d = padDigits(propInt(args[0].js_object, "day", 1), &dbuf, 2);
    const text = allocString(env, "{s}-{s}", .{ m, d }) catch return fail(env, "RangeError", "out of memory");
    return .{ .value = .{ .string = text } };
}

fn plainMonthDayEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const same = propInt(args[0].js_object, "month", 0) == propInt(args[1].js_object, "month", 0) and propInt(args[0].js_object, "day", 0) == propInt(args[1].js_object, "day", 0);
    return .{ .value = .{ .boolean = same } };
}

fn plainMonthDayToPlainDate(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    return .{ .value = createPlainDate(env, propInt(args[1].js_object, "year", 1972), propInt(args[0].js_object, "month", 1), propInt(args[0].js_object, "day", 1)) catch return fail(env, "RangeError", "invalid date") };
}

fn zonedEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const same = propInt(args[0].js_object, "@@epoch_ms", 0) == propInt(args[1].js_object, "@@epoch_ms", 0) and std.mem.eql(u8, propString(args[0].js_object, "timeZoneId", "UTC"), propString(args[1].js_object, "timeZoneId", "UTC"));
    return .{ .value = .{ .boolean = same } };
}

fn instantToZonedDateTimeISO(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    const tz = if (args.len > 1 and args[1] == .string) args[1].string else "UTC";
    return .{ .value = createZonedDateTime(env, propInt(args[0].js_object, "@@epoch_ms", 0), tz) catch return fail(env, "RangeError", "out of memory") };
}

fn nowMs() i64 {
    return @import("date/constructor.zig").currentTimeMs();
}

fn nowPlainDateISO(args: []const Value, env: *Environment) BuiltinResult {
    _ = args;
    const parts = dateUtils.partsFromTimestamp(nowMs());
    return .{ .value = createPlainDate(env, parts.year, @as(i64, parts.month) + 1, parts.day) catch return fail(env, "RangeError", "invalid date") };
}

fn nowPlainTimeISO(args: []const Value, env: *Environment) BuiltinResult {
    _ = args;
    const ms = nowMs();
    const t = timeParts(@mod(ms, DAY_MS) * 1_000_000);
    return .{ .value = createPlainTime(env, t.hour, t.minute, t.second, t.millisecond, t.microsecond, t.nanosecond) catch return fail(env, "RangeError", "invalid time") };
}

fn nowPlainDateTimeISO(args: []const Value, env: *Environment) BuiltinResult {
    _ = args;
    const ms = nowMs();
    const parts = dateUtils.partsFromTimestamp(ms);
    return .{ .value = createPlainDateTime(env, parts.year, @as(i64, parts.month) + 1, parts.day, @mod(ms, DAY_MS) * 1_000_000) catch return fail(env, "RangeError", "invalid date/time") };
}

fn nowInstant(args: []const Value, env: *Environment) BuiltinResult {
    _ = args;
    return .{ .value = createInstant(env, nowMs()) catch return fail(env, "RangeError", "out of memory") };
}

fn nowZonedDateTimeISO(args: []const Value, env: *Environment) BuiltinResult {
    const tz = if (args.len > 0 and args[0] == .string) args[0].string else "UTC";
    return .{ .value = createZonedDateTime(env, nowMs(), tz) catch return fail(env, "RangeError", "out of memory") };
}

fn nowTimeZoneId(args: []const Value, env: *Environment) BuiltinResult {
    _ = args;
    _ = env;
    return .{ .value = .{ .string = "UTC" } };
}

fn calendarCtor(args: []const Value, env: *Environment) BuiltinResult {
    const id = if (args.len > 0 and args[0] == .string) args[0].string else "iso8601";
    const obj = makeObject(env, "Temporal.Calendar") catch return fail(env, "RangeError", "out of memory");
    putString(obj, "id", id) catch {};
    return .{ .value = .{ .js_object = obj } };
}

fn calendarToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    return .{ .value = .{ .string = propString(args[0].js_object, "id", "iso8601") } };
}

fn calendarEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    return .{ .value = .{ .boolean = std.mem.eql(u8, propString(args[0].js_object, "id", "iso8601"), propString(args[1].js_object, "id", "iso8601")) } };
}

fn timeZoneCtor(args: []const Value, env: *Environment) BuiltinResult {
    const id = if (args.len > 0 and args[0] == .string) args[0].string else "UTC";
    const obj = makeObject(env, "Temporal.TimeZone") catch return fail(env, "RangeError", "out of memory");
    putString(obj, "id", id) catch {};
    return .{ .value = .{ .js_object = obj } };
}

fn timeZoneToString(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return fail(env, "TypeError", "invalid receiver");
    return .{ .value = .{ .string = propString(args[0].js_object, "id", "UTC") } };
}

fn timeZoneEquals(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    return .{ .value = .{ .boolean = std.mem.eql(u8, propString(args[0].js_object, "id", "UTC"), propString(args[1].js_object, "id", "UTC")) } };
}

pub const PLAIN_DATE_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.PlainDate",
    .methods = &.{
        .{ .name = "constructor", .func = plainDateCtor },
        .{ .name = "from", .func = plainDateFrom },
        .{ .name = "compare", .func = plainDateCompare },
        .{ .name = "toString", .func = plainDateToString },
        .{ .name = "add", .func = plainDateAddFn },
        .{ .name = "subtract", .func = plainDateSubtractFn },
        .{ .name = "until", .func = plainDateUntilFn },
        .{ .name = "since", .func = plainDateSinceFn },
        .{ .name = "equals", .func = plainDateEquals },
        .{ .name = "with", .func = plainDateWith },
        .{ .name = "getISOFields", .func = plainDateGetISOFields },
    },
};

pub const PLAIN_TIME_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.PlainTime",
    .methods = &.{
        .{ .name = "constructor", .func = plainTimeCtor },
        .{ .name = "from", .func = plainTimeFrom },
        .{ .name = "compare", .func = plainTimeCompare },
        .{ .name = "toString", .func = plainTimeToString },
        .{ .name = "add", .func = plainTimeAddFn },
        .{ .name = "subtract", .func = plainTimeSubtractFn },
        .{ .name = "until", .func = plainTimeUntil },
        .{ .name = "since", .func = plainTimeSince },
        .{ .name = "equals", .func = plainTimeEquals },
        .{ .name = "with", .func = plainTimeWith },
    },
};

pub const PLAIN_DATE_TIME_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.PlainDateTime",
    .methods = &.{
        .{ .name = "constructor", .func = plainDateTimeCtor },
        .{ .name = "from", .func = plainDateTimeFrom },
        .{ .name = "compare", .func = plainDateTimeCompare },
        .{ .name = "toString", .func = plainDateTimeToString },
        .{ .name = "add", .func = plainDateTimeAddFn },
        .{ .name = "subtract", .func = plainDateTimeSubtractFn },
        .{ .name = "until", .func = plainDateTimeUntilFn },
        .{ .name = "since", .func = plainDateTimeSinceFn },
        .{ .name = "equals", .func = plainDateTimeEquals },
        .{ .name = "with", .func = plainDateTimeWith },
        .{ .name = "toPlainDate", .func = plainDateTimeToPlainDate },
        .{ .name = "toPlainTime", .func = plainDateTimeToPlainTime },
    },
};

pub const PLAIN_YEAR_MONTH_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.PlainYearMonth",
    .methods = &.{
        .{ .name = "constructor", .func = plainYearMonthCtor },
        .{ .name = "from", .func = plainYearMonthFrom },
        .{ .name = "compare", .func = plainYearMonthCompare },
        .{ .name = "toString", .func = plainYearMonthToString },
        .{ .name = "add", .func = plainYearMonthAddFn },
        .{ .name = "subtract", .func = plainYearMonthSubtractFn },
        .{ .name = "until", .func = plainYearMonthUntil },
        .{ .name = "equals", .func = plainYearMonthEquals },
        .{ .name = "toPlainDate", .func = plainYearMonthToPlainDate },
    },
};

pub const PLAIN_MONTH_DAY_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.PlainMonthDay",
    .methods = &.{
        .{ .name = "constructor", .func = plainMonthDayCtor },
        .{ .name = "from", .func = plainMonthDayFrom },
        .{ .name = "toString", .func = plainMonthDayToString },
        .{ .name = "equals", .func = plainMonthDayEquals },
        .{ .name = "toPlainDate", .func = plainMonthDayToPlainDate },
    },
};

pub const DURATION_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.Duration",
    .methods = &.{
        .{ .name = "constructor", .func = durationCtor },
        .{ .name = "from", .func = durationFrom },
        .{ .name = "toString", .func = durationToString },
        .{ .name = "negated", .func = durationNegated },
        .{ .name = "abs", .func = durationAbs },
        .{ .name = "add", .func = durationAddFn },
        .{ .name = "subtract", .func = durationSubtractFn },
        .{ .name = "with", .func = durationWith },
        .{ .name = "total", .func = durationTotal },
    },
};

pub const INSTANT_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.Instant",
    .methods = &.{
        .{ .name = "from", .func = instantFrom },
        .{ .name = "fromEpochMilliseconds", .func = instantFromEpochMilliseconds },
        .{ .name = "compare", .func = instantCompare },
        .{ .name = "toString", .func = instantToString },
        .{ .name = "add", .func = instantAddFn },
        .{ .name = "subtract", .func = instantSubtractFn },
        .{ .name = "until", .func = instantUntilFn },
        .{ .name = "since", .func = instantSinceFn },
        .{ .name = "equals", .func = instantEquals },
        .{ .name = "toZonedDateTimeISO", .func = instantToZonedDateTimeISO },
    },
};

pub const ZONED_DATE_TIME_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.ZonedDateTime",
    .methods = &.{
        .{ .name = "toString", .func = zonedToString },
        .{ .name = "toInstant", .func = zonedToInstant },
        .{ .name = "add", .func = zonedAddFn },
        .{ .name = "subtract", .func = zonedSubtractFn },
        .{ .name = "equals", .func = zonedEquals },
    },
};

pub const CALENDAR_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.Calendar",
    .methods = &.{
        .{ .name = "constructor", .func = calendarCtor },
        .{ .name = "toString", .func = calendarToString },
        .{ .name = "equals", .func = calendarEquals },
    },
};

pub const TIME_ZONE_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.TimeZone",
    .methods = &.{
        .{ .name = "constructor", .func = timeZoneCtor },
        .{ .name = "toString", .func = timeZoneToString },
        .{ .name = "equals", .func = timeZoneEquals },
    },
};

pub const testing = std.testing;

test "Temporal PlainDate constructor, properties and add" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();

    const created = plainDateCtor(&.{ .{ .integer = 2024 }, .{ .integer = 1 }, .{ .integer = 31 } }, &env);
    try testing.expect(created.value == .js_object);
    const date = created.value.js_object;
    try testing.expectEqual(@as(i64, 2024), propInt(date, "year", 0));
    try testing.expectEqual(@as(i64, 31), propInt(date, "day", 0));
    try testing.expectEqual(@as(i64, 31), propInt(date, "daysInMonth", 0));

    const amount = try makeObject(&env, "Object");
    try putInt(amount, "months", 1);
    const added = plainDateAdd(&.{ created.value, .{ .js_object = amount } }, &env, false);
    try testing.expect(added.value == .js_object);
    try testing.expectEqual(@as(i64, 2), propInt(added.value.js_object, "month", 0));
    try testing.expectEqual(@as(i64, 29), propInt(added.value.js_object, "day", 0));
}

test "Temporal Duration formatting and sign" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();

    const d = DurationFields{ .years = 1, .months = 2, .days = 3, .hours = 4, .minutes = 5, .seconds = 6, .milliseconds = 7 };
    const text = try formatDuration(&env, d);
    try testing.expectEqualStrings("P1Y2M3DT4H5M6.007S", text);
    const negative = try formatDuration(&env, d.negated());
    try testing.expectEqualStrings("-P1Y2M3DT4H5M6.007S", negative);
}

test "Temporal Instant ISO parsing" {
    try testing.expectEqual(@as(i64, 1705312200000), parseInstantMs("2024-01-15T09:50:00Z") orelse return error.InvalidInstant);
    try testing.expectEqual(@as(i64, 1705312200000), parseInstantMs("2024-01-15T14:50:00+05:00") orelse return error.InvalidInstant);
    try testing.expect(parseInstantMs("not-a-date") == null);
}

pub const NOW_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal.Now",
    .methods = &.{
        .{ .name = "plainDateISO", .func = nowPlainDateISO },
        .{ .name = "plainTimeISO", .func = nowPlainTimeISO },
        .{ .name = "plainDateTimeISO", .func = nowPlainDateTimeISO },
        .{ .name = "instant", .func = nowInstant },
        .{ .name = "zonedDateTimeISO", .func = nowZonedDateTimeISO },
        .{ .name = "timeZoneId", .func = nowTimeZoneId },
    },
};

pub const TEMPORAL_OBJECT = Types.BuiltinObjectImpl{
    .name = "Temporal",
    .methods = &.{},
    .properties = &.{
        .{ .name = "PlainDate", .value = .{ .object = @ptrCast(&PLAIN_DATE_OBJECT) } },
        .{ .name = "PlainTime", .value = .{ .object = @ptrCast(&PLAIN_TIME_OBJECT) } },
        .{ .name = "PlainDateTime", .value = .{ .object = @ptrCast(&PLAIN_DATE_TIME_OBJECT) } },
        .{ .name = "PlainYearMonth", .value = .{ .object = @ptrCast(&PLAIN_YEAR_MONTH_OBJECT) } },
        .{ .name = "PlainMonthDay", .value = .{ .object = @ptrCast(&PLAIN_MONTH_DAY_OBJECT) } },
        .{ .name = "Duration", .value = .{ .object = @ptrCast(&DURATION_OBJECT) } },
        .{ .name = "Instant", .value = .{ .object = @ptrCast(&INSTANT_OBJECT) } },
        .{ .name = "ZonedDateTime", .value = .{ .object = @ptrCast(&ZONED_DATE_TIME_OBJECT) } },
        .{ .name = "Calendar", .value = .{ .object = @ptrCast(&CALENDAR_OBJECT) } },
        .{ .name = "TimeZone", .value = .{ .object = @ptrCast(&TIME_ZONE_OBJECT) } },
        .{ .name = "Now", .value = .{ .object = @ptrCast(&NOW_OBJECT) } },
    },
};

fn durationTotal(args: []const Value, env: *Environment) BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return fail(env, "TypeError", "invalid arguments");
    const d = durationFromValue(args[0]);
    const unit = propString(args[1].js_object, "unit", "day");
    if ((d.years != 0 or d.months != 0) and !std.mem.eql(u8, unit, "year") and !std.mem.eql(u8, unit, "month")) {
        return fail(env, "RangeError", "Cannot total years or months without relativeTo");
    }
    const time_ns = d.hours * 3_600_000_000_000 + d.minutes * 60_000_000_000 + d.seconds * 1_000_000_000 + d.milliseconds * 1_000_000 + d.microseconds * 1_000 + d.nanoseconds;
    const total_days = @as(f64, @floatFromInt(d.days + d.weeks * 7)) + @as(f64, @floatFromInt(time_ns)) / @as(f64, @floatFromInt(DAY_NS));
    const total = if (std.mem.eql(u8, unit, "day")) total_days else if (std.mem.eql(u8, unit, "week")) total_days / 7.0 else if (std.mem.eql(u8, unit, "hour")) total_days * 24.0 else if (std.mem.eql(u8, unit, "minute")) total_days * 1440.0 else if (std.mem.eql(u8, unit, "second")) total_days * 86400.0 else if (std.mem.eql(u8, unit, "millisecond")) total_days * 86_400_000.0 else if (std.mem.eql(u8, unit, "microsecond")) total_days * 86_400_000_000.0 else if (std.mem.eql(u8, unit, "nanosecond")) total_days * 86_400_000_000_000.0 else total_days;
    return .{ .value = .{ .float = total } };
}
