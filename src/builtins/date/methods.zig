const std = @import("std");
const Types = @import("../../types/types.zig");
const DateUtils = @import("date_utils.zig");

/// Extract the timestamp in ms from a Date `.js_object` value.
/// Returns null if the value is not a Date js_object, or if the Date is Invalid (NaN timestamp).
fn getTimestamp(val: Types.Value) ?i64 {
    if (val != .js_object) return null;
    const tag = val.js_object.slotGet("@@type");
    if (tag == null or tag.? != .string or !std.mem.eql(u8, tag.?.string, "Date")) return null;
    const ts = val.js_object.slotGet("@@timestampMs") orelse return null;
    return switch (ts) {
        .float => |f| if (std.math.isNan(f)) null else @as(i64, @intFromFloat(f)),
        .integer => |i| i,
        else => null,
    };
}

/// Store a timestamp in ms into a Date `.js_object` value.
fn setTimestamp(val: Types.Value, ms: i64) void {
    if (val == .js_object) {
        val.js_object.slotSet("@@timestampMs", .{ .float = @as(f64, @floatFromInt(ms)) }) catch {};
    }
}

/// Validate that args[0] is a Date js_object. Returns the timestamp or null.
fn requireDate(args: []Types.Value) ?i64 {
    if (args.len < 1) return null;
    return getTimestamp(args[0]);
}

/// `Date.prototype.getTime()` → timestamp in ms.
pub fn DateGetTime(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .float = @as(f64, @floatFromInt(ts)) } };
}

/// `Date.prototype.valueOf()` → timestamp in ms (same as getTime).
pub fn DateValueOf(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return DateGetTime(args, env);
}

/// `Date.prototype.getFullYear()` → local-time year.
pub fn DateGetFullYear(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.year } };
}

/// `Date.prototype.getMonth()` → local-time month, 0-11.
pub fn DateGetMonth(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.month } };
}

/// `Date.prototype.getDate()` → local-time day of month, 1-31.
pub fn DateGetDate(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.day } };
}

/// `Date.prototype.getDay()` → local-time day of week, 0 (Sun) - 6 (Sat).
pub fn DateGetDay(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.weekday } };
}

/// `Date.prototype.getHours()` → local-time hour, 0-23.
pub fn DateGetHours(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.hour } };
}

/// `Date.prototype.getMinutes()` → local-time minute, 0-59.
pub fn DateGetMinutes(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.minute } };
}

/// `Date.prototype.getSeconds()` → local-time second, 0-59.
pub fn DateGetSeconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.second } };
}

/// `Date.prototype.getMilliseconds()` → local-time millisecond, 0-999.
pub fn DateGetMilliseconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.millisecond } };
}

/// `Date.prototype.getUTCFullYear()` → UTC year.
pub fn DateGetUTCFullYear(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.year } };
}

/// `Date.prototype.getUTCMonth()` → UTC month.
pub fn DateGetUTCMonth(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.month } };
}

/// `Date.prototype.getUTCDate()` → UTC day.
pub fn DateGetUTCDate(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.day } };
}

/// `Date.prototype.getUTCDay()` → UTC weekday.
pub fn DateGetUTCDay(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.weekday } };
}

/// `Date.prototype.getUTCHours()` → UTC hours.
pub fn DateGetUTCHours(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.hour } };
}

/// `Date.prototype.getUTCMinutes()` → UTC minutes.
pub fn DateGetUTCMinutes(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.minute } };
}

/// `Date.prototype.getUTCSeconds()` → UTC seconds.
pub fn DateGetUTCSeconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.second } };
}

/// `Date.prototype.getUTCMilliseconds()` → UTC milliseconds.
pub fn DateGetUTCMilliseconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    return .{ .value = .{ .integer = p.millisecond } };
}

/// `Date.prototype.getTimezoneOffset()` → minutes west of UTC at this
/// instant (positive behind UTC), or NaN for an invalid date.
pub fn DateGetTimezoneOffset(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .float = std.math.nan(f64) } };
    return .{ .value = .{ .integer = DateUtils.timezoneOffsetMinutesAt(ts) } };
}

/// `Date.prototype.setUTCFullYear(year, month?, day?)` — UTC variant of
/// `setFullYear`.
pub fn DateSetUTCFullYear(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const year = toI64(args[1]);
    const month: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.month;
    const day: u8 = if (args.len >= 4) @intCast(toI64(args[3])) else p.day;
    const new_ts = DateUtils.timestampFromParts(year, month, day, p.hour, p.minute, p.second, p.millisecond);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setUTCMonth(month, day?)` — UTC variant of `setMonth`.
pub fn DateSetUTCMonth(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const month: u8 = @intCast(toI64(args[1]));
    const day: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.day;
    const new_ts = DateUtils.timestampFromParts(p.year, month, day, p.hour, p.minute, p.second, p.millisecond);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setUTCDate(day)` — UTC variant of `setDate`.
pub fn DateSetUTCDate(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const day: u8 = @intCast(toI64(args[1]));
    const new_ts = DateUtils.timestampFromParts(p.year, p.month, day, p.hour, p.minute, p.second, p.millisecond);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setUTCHours(h, m?, s?, ms?)` — UTC variant of `setHours`.
pub fn DateSetUTCHours(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const hour: u8 = @intCast(toI64(args[1]));
    const minute: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.minute;
    const second: u8 = if (args.len >= 4) @intCast(toI64(args[3])) else p.second;
    const ms: u16 = if (args.len >= 5) @intCast(toI64(args[4])) else p.millisecond;
    const new_ts = DateUtils.timestampFromParts(p.year, p.month, p.day, hour, minute, second, ms);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setUTCMinutes(m, s?, ms?)` — UTC variant of `setMinutes`.
pub fn DateSetUTCMinutes(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const minute: u8 = @intCast(toI64(args[1]));
    const second: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.second;
    const ms: u16 = if (args.len >= 4) @intCast(toI64(args[3])) else p.millisecond;
    const new_ts = DateUtils.timestampFromParts(p.year, p.month, p.day, p.hour, minute, second, ms);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setUTCSeconds(s, ms?)` — UTC variant of `setSeconds`.
pub fn DateSetUTCSeconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const second: u8 = @intCast(toI64(args[1]));
    const ms: u16 = if (args.len >= 3) @intCast(toI64(args[2])) else p.millisecond;
    const new_ts = DateUtils.timestampFromParts(p.year, p.month, p.day, p.hour, p.minute, second, ms);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setUTCMilliseconds(ms)` — UTC variant of
/// `setMilliseconds`.
pub fn DateSetUTCMilliseconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const ms: u16 = @intCast(toI64(args[1]));
    const new_ts = DateUtils.timestampFromParts(p.year, p.month, p.day, p.hour, p.minute, p.second, ms);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setTime(ms)` — replaces the timestamp with `ms`.
pub fn DateSetTime(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const ms: i64 = switch (args[1]) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    };
    setTimestamp(args[0], ms);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(ms)) } };
}

/// `Date.prototype.setFullYear(year, month?, day?)` — replaces the local
/// year (and optionally month and day) keeping the time-of-day intact.
pub fn DateSetFullYear(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const year = toI64(args[1]);
    const month: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.month;
    const day: u8 = if (args.len >= 4) @intCast(toI64(args[3])) else p.day;
    const new_ts = DateUtils.timestampFromLocalParts(year, month, day, p.hour, p.minute, p.second, p.millisecond);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setMonth(month, day?)` — replaces the local month
/// (and optional day).
pub fn DateSetMonth(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const month: u8 = @intCast(toI64(args[1]));
    const day: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.day;
    const new_ts = DateUtils.timestampFromLocalParts(p.year, month, day, p.hour, p.minute, p.second, p.millisecond);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setDate(day)` — replaces the local day of the month.
pub fn DateSetDate(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const day: u8 = @intCast(toI64(args[1]));
    const new_ts = DateUtils.timestampFromLocalParts(p.year, p.month, day, p.hour, p.minute, p.second, p.millisecond);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setHours(h, m?, s?, ms?)` — replaces the local hour
/// (and optional minutes/seconds/ms).
pub fn DateSetHours(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const hour: u8 = @intCast(toI64(args[1]));
    const minute: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.minute;
    const second: u8 = if (args.len >= 4) @intCast(toI64(args[3])) else p.second;
    const ms: u16 = if (args.len >= 5) @intCast(toI64(args[4])) else p.millisecond;
    const new_ts = DateUtils.timestampFromLocalParts(p.year, p.month, p.day, hour, minute, second, ms);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setMinutes(m, s?, ms?)` — replaces the local minute.
pub fn DateSetMinutes(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const minute: u8 = @intCast(toI64(args[1]));
    const second: u8 = if (args.len >= 3) @intCast(toI64(args[2])) else p.second;
    const ms: u16 = if (args.len >= 4) @intCast(toI64(args[3])) else p.millisecond;
    const new_ts = DateUtils.timestampFromLocalParts(p.year, p.month, p.day, p.hour, minute, second, ms);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setSeconds(s, ms?)` — replaces the local second.
pub fn DateSetSeconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const second: u8 = @intCast(toI64(args[1]));
    const new_ts = DateUtils.timestampFromLocalParts(p.year, p.month, p.day, p.hour, p.minute, second, p.millisecond);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

/// `Date.prototype.setMilliseconds(ms)` — replaces the local millisecond.
pub fn DateSetMilliseconds(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const ms: u16 = @intCast(toI64(args[1]));
    const new_ts = DateUtils.timestampFromLocalParts(p.year, p.month, p.day, p.hour, p.minute, p.second, ms);
    setTimestamp(args[0], new_ts);
    return .{ .value = .{ .float = @as(f64, @floatFromInt(new_ts)) } };
}

fn toI64(v: Types.Value) i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    };
}

/// `Date.prototype.toISOString()` — formats as `YYYY-MM-DDTHH:MM:SS.sssZ`.
pub fn DateToISOString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestamp(ts);
    const buf = std.fmt.allocPrint(env.allocator, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        @as(u32, @intCast(p.year)), p.month + 1, p.day, p.hour, p.minute, p.second, p.millisecond,
    }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, buf) catch {};
    return .{ .value = .{ .string = buf } };
}

/// `Date.prototype.toDateString()` — formats as `Day Mon DD YYYY` (local).
pub fn DateToDateString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const buf = std.fmt.allocPrint(env.allocator, "{s} {s} {d:0>2} {d}", .{
        DateUtils.DAY_NAMES[p.weekday],
        DateUtils.MONTH_NAMES[p.month],
        p.day,
        p.year,
    }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, buf) catch {};
    return .{ .value = .{ .string = buf } };
}

/// `Date.prototype.toTimeString()` — formats as
/// `HH:MM:SS GMT±HHMM (Zone Name)` in local time, matching Node/V8.
pub fn DateToTimeString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    const offset_east_ms = DateUtils.offsetEastMsAt(ts);
    const sign: u8 = if (offset_east_ms >= 0) '+' else '-';
    const abs_ms: i64 = if (offset_east_ms >= 0) offset_east_ms else -offset_east_ms;
    // u32 (not i64): Zig's sign-aware zero padding prints "+6" for i64.
    const off_h: u32 = @intCast(@divTrunc(abs_ms, DateUtils.MS_PER_HOUR));
    const off_m: u32 = @intCast(@divTrunc(@mod(abs_ms, DateUtils.MS_PER_HOUR), DateUtils.MS_PER_MINUTE));
    const zone_name = DateUtils.tzDisplayName(ts);
    defer if (zone_name) |name| std.c.free(name.ptr);
    const buf = if (zone_name) |name| std.fmt.allocPrint(env.allocator, "{d:0>2}:{d:0>2}:{d:0>2} GMT{c}{d:0>2}{d:0>2} ({s})", .{
        p.hour, p.minute, p.second, sign, off_h, off_m, name,
    }) catch return .{ .value = .{ .void = {} } } else std.fmt.allocPrint(env.allocator, "{d:0>2}:{d:0>2}:{d:0>2} GMT{c}{d:0>2}{d:0>2}", .{
        p.hour, p.minute, p.second, sign, off_h, off_m,
    }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, buf) catch {};
    return .{ .value = .{ .string = buf } };
}

/// `Date.prototype.toString()` — combined `toDateString() + " " + toTimeString()`.
pub fn DateToString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const ds = DateToDateString(args, env);
    const ts_result = DateToTimeString(args, env);
    if (ds != .value or ts_result != .value) return .{ .value = .{ .void = {} } };
    const buf = std.fmt.allocPrint(env.allocator, "{s} {s}", .{ ds.value.string, ts_result.value.string }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, buf) catch {};
    return .{ .value = .{ .string = buf } };
}

/// `Date.prototype.toLocaleDateString()` — same as `toDateString()` here
/// (no locale awareness).
pub fn DateToLocaleDateString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return DateToDateString(args, env);
}

/// `Date.prototype.toLocaleTimeString()` — same as `toTimeString()` here.
pub fn DateToLocaleTimeString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return DateToTimeString(args, env);
}

/// `Date.prototype.toLocaleString()` — combined, no locale.
pub fn DateToLocaleString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return DateToString(args, env);
}

/// `Date.prototype.toJSON()` — same as `toISOString()`.
pub fn DateToJSON(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return DateToISOString(args, env);
}

/// `Date.prototype.toUTCString()` — `Day Mon DD YYYY HH:MM:SS GMT` in UTC.
pub fn DateToUTCString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const ts = requireDate(args) orelse {
        // Invalid Date still formats (only non-Date receivers are rejected).
        if (args.len > 0 and args[0] == .js_object) {
            const tag = args[0].js_object.slotGet("@@type");
            if (tag != null and tag.?.string.len >= 4 and std.mem.eql(u8, tag.?.string[0..4], "Date")) {
                const buf = env.allocator.dupe(u8, "Invalid Date") catch return .{ .value = .{ .void = {} } };
                env.owned_strings.append(env.allocator, buf) catch {};
                return .{ .value = .{ .string = buf } };
            }
        }
        return .{ .value = .{ .void = {} } };
    };
    const p = DateUtils.partsFromTimestamp(ts);
    const buf = std.fmt.allocPrint(env.allocator, "{s}, {d:0>2} {s} {d} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
        DateUtils.DAY_NAMES[p.weekday],
        p.day,
        DateUtils.MONTH_NAMES[p.month],
        p.year,
        p.hour,
        p.minute,
        p.second,
    }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, buf) catch {};
    return .{ .value = .{ .string = buf } };
}

/// `Date.prototype.getYear()` — local year minus 1900 (legacy).
pub fn DateGetYear(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const ts = requireDate(args) orelse return .{ .value = .{ .void = {} } };
    const p = DateUtils.partsFromTimestampLocal(ts);
    return .{ .value = .{ .integer = p.year - 1900 } };
}

/// `Date.prototype.setYear(year)` — legacy form of setFullYear(year + 1900)
/// for years 0-99 (1900+year), plain year+1900 otherwise per spec
/// (2-digit years map into 1900-1999 only when 0 <= year <= 99).
pub fn DateSetYear(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return DateSetFullYear(args, env);
    const year_num: f64 = switch (args[1]) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => return DateSetFullYear(args, env),
    };
    const y = @trunc(year_num);
    if (std.math.isNan(y) or y < -4.0e15 or y > 4.0e15) return DateSetFullYear(args, env);
    const full_year: i64 = if (y >= 0 and y <= 99) @as(i64, @intFromFloat(y)) + 1900 else @intFromFloat(y);
    var buf: [8]Types.Value = undefined;
    buf[0] = args[0];
    buf[1] = .{ .integer = full_year };
    const extra = @min(args.len - 2, 6);
    for (args[2 .. 2 + extra], 0..) |a, i| buf[2 + i] = a;
    return DateSetFullYear(buf[0 .. 2 + extra], env);
}

test "Date prototype getters" {
    const allocator = std.testing.allocator;
    var env = try @import("../../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    // Create a Date js_object directly
    const date_obj = try Types.ObjectValue.init(allocator);
    env.objects.append(allocator, date_obj) catch {};
    date_obj.slotSet("@@type", .{ .string = "Date" }) catch {};
    date_obj.slotSet("@@timestampMs", .{ .float = @as(f64, @floatFromInt(1705314600000)) }) catch {}; // 2024-01-15T10:30:00Z

    var args = [_]Types.Value{.{ .js_object = date_obj }};

    // Local getters follow the system zone (TZ-dependent): assert them
    // against the same conversion the getters use, and pin the UTC
    // getters (and ISO output) to exact values.
    const local = DateUtils.partsFromTimestampLocal(1705314600000);

    const yr = DateGetFullYear(&args, &env);
    try std.testing.expectEqual(local.year, yr.value.integer);

    const mo = DateGetMonth(&args, &env);
    try std.testing.expectEqual(local.month, @as(u8, @intCast(mo.value.integer)));

    const d = DateGetDate(&args, &env);
    try std.testing.expectEqual(local.day, @as(u8, @intCast(d.value.integer)));

    const h = DateGetHours(&args, &env);
    try std.testing.expectEqual(local.hour, @as(u8, @intCast(h.value.integer)));

    const m = DateGetMinutes(&args, &env);
    try std.testing.expectEqual(local.minute, @as(u8, @intCast(m.value.integer)));

    const utc_yr = DateGetUTCFullYear(&args, &env);
    try std.testing.expectEqual(@as(i32, 2024), utc_yr.value.integer);

    const utc_h = DateGetUTCHours(&args, &env);
    try std.testing.expectEqual(@as(u8, 10), @as(u8, @intCast(utc_h.value.integer)));

    const tzoff = DateGetTimezoneOffset(&args, &env);
    try std.testing.expectEqual(DateUtils.timezoneOffsetMinutesAt(1705314600000), tzoff.value.integer);

    const iso = DateToISOString(&args, &env);
    try std.testing.expectEqualStrings("2024-01-15T10:30:00.000Z", iso.value.string);

    // Round-trip: local components rebuild the original instant.
    try std.testing.expectEqual(@as(i64, 1705314600000), DateUtils.timestampFromLocalParts(local.year, local.month, local.day, local.hour, local.minute, local.second, local.millisecond));
}
