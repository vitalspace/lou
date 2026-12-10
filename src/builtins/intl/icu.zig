const std = @import("std");
const Types = @import("../../types/types.zig");
const base_icu = @import("../icu.zig");

pub const native_available = base_icu.native_available;

const CResult = extern struct {
    text: ?[*]u8,
    text_len: i32,
    types: ?[*]i32,
    starts: ?[*]i32,
    ends: ?[*]i32,
    count: i32,
};

extern fn lou_icu_number_open(locale: [*:0]const u8, skeleton: [*:0]const u8, status: *i32) ?*anyopaque;
extern fn lou_icu_number_format(handle: ?*anyopaque, value: f64, status: *i32) ?*CResult;
extern fn lou_icu_date_open(
    locale: [*:0]const u8,
    timezone: ?[*:0]const u8,
    skeleton: ?[*:0]const u8,
    date_style: i32,
    time_style: i32,
    status: *i32,
) ?*anyopaque;
extern fn lou_icu_date_format(handle: ?*anyopaque, epoch_ms: f64, status: *i32) ?*CResult;
extern fn lou_icu_date_interval_open(
    locale: [*:0]const u8,
    timezone: ?[*:0]const u8,
    skeleton: ?[*:0]const u8,
    date_style: i32,
    time_style: i32,
    status: *i32,
) ?*anyopaque;
extern fn lou_icu_date_interval_format(handle: ?*anyopaque, from_ms: f64, to_ms: f64, status: *i32) ?*CResult;
extern fn lou_icu_formatter_close(handle: ?*anyopaque) void;
extern fn lou_icu_result_free(result: ?*CResult) void;
extern fn lou_icu_timezone_offset(timezone: [*:0]const u8, epoch_ms: f64, status: *i32) i32;
extern fn lou_icu_timezone_name(timezone: [*:0]const u8, epoch_ms: f64, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_default_timezone(out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_canonicalize_locale(locale: [*:0]const u8, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_relative_open(locale: [*:0]const u8, style: i32, status: *i32) ?*anyopaque;
extern fn lou_icu_relative_format(handle: ?*anyopaque, value: f64, unit: i32, numeric_auto: i32, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_list_open(locale: [*:0]const u8, type_: i32, width: i32, status: *i32) ?*anyopaque;
extern fn lou_icu_list_format(handle: ?*anyopaque, items: [*]const [*:0]const u8, lens: [*]const i32, count: i32, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_list_format_parts(handle: ?*anyopaque, items: [*]const [*:0]const u8, lens: [*]const i32, count: i32, status: *i32) ?*CResult;
extern fn lou_icu_display_name(code: [*:0]const u8, in_locale: [*:0]const u8, kind: i32, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_maximize_locale(locale: [*:0]const u8, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_date_hour_cycle(locale: [*:0]const u8) i32;
extern fn lou_icu_best_pattern(locale: [*:0]const u8, skeleton: [*:0]const u8, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_currency_fraction_digits(code: [*:0]const u8) i32;
extern fn lou_icu_currency_plural_name(code: [*:0]const u8, locale: [*:0]const u8, plural_count: [*:0]const u8, out_len: *i32, status: *i32) ?[*]u8;

pub const Result = struct {
    text: []u8,
    types: []i32,
    starts: []i32,
    ends: []i32,

    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        allocator.free(self.text);
        if (self.types.len > 0) allocator.free(self.types);
        if (self.starts.len > 0) allocator.free(self.starts);
        if (self.ends.len > 0) allocator.free(self.ends);
        self.* = undefined;
    }
};

pub const Handle = struct {
    ptr: *anyopaque,
};

fn closeHandle(ptr: *anyopaque) void {
    lou_icu_formatter_close(ptr);
}

/// Allocator.dupeZ was removed in Zig 0.17; local equivalent.
fn dupeZ(allocator: std.mem.Allocator, bytes: []const u8) ![:0]u8 {
    const out = try allocator.allocSentinel(u8, bytes.len, 0);
    @memcpy(out, bytes);
    return out;
}

/// Dupe a BCP47 tag as an ICU locale ID (`en-US` -> `en_US`): the ICU
/// C API locale parameters expect underscore IDs (hyphenated tags fall
/// back to the root locale).
fn dupeLocaleId(allocator: std.mem.Allocator, locale: []const u8) ![:0]u8 {
    const out = try allocator.allocSentinel(u8, locale.len, 0);
    for (locale, 0..) |c, i| out[i] = if (c == '-') '_' else c;
    return out;
}

pub fn registerHandle(env: *Types.Environment, handle: Handle) !void {
    const root = env.root();
    try root.intl_handles.append(root.allocator, .{ .ptr = handle.ptr, .close = closeHandle });
}

fn checkStatus(status: i32) !void {
    // ICU warnings are negative; positive codes are failures.
    if (status > 0) return error.IntlFormatError;
}

pub fn openNumber(
    allocator: std.mem.Allocator,
    locale: []const u8,
    skeleton: []const u8,
) !Handle {
    if (!native_available) return error.IntlUnavailable;
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    const sk = try dupeZ(allocator, skeleton);
    defer allocator.free(sk);
    var status: i32 = 0;
    const ptr = lou_icu_number_open(loc.ptr, sk.ptr, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return .{ .ptr = ptr };
}

pub fn openDate(
    allocator: std.mem.Allocator,
    locale: []const u8,
    timezone: []const u8,
    skeleton: ?[]const u8,
    date_style: i32,
    time_style: i32,
) !Handle {
    if (!native_available) return error.IntlUnavailable;
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    const tz = try dupeZ(allocator, timezone);
    defer allocator.free(tz);
    var sk_z: ?[:0]u8 = null;
    if (skeleton) |sk| sk_z = try dupeZ(allocator, sk);
    defer if (sk_z) |sk| allocator.free(sk);
    var status: i32 = 0;
    const ptr = lou_icu_date_open(
        loc.ptr,
        tz.ptr,
        if (sk_z) |sk| sk.ptr else null,
        date_style,
        time_style,
        &status,
    ) orelse return error.IntlFormatError;
    try checkStatus(status);
    return .{ .ptr = ptr };
}

fn copyResult(allocator: std.mem.Allocator, raw: *CResult) !Result {
    defer lou_icu_result_free(raw);
    const text_ptr = raw.text orelse return error.IntlFormatError;
    const text_len: usize = @intCast(@max(raw.text_len, 0));
    const count: usize = @intCast(@max(raw.count, 0));

    const text = try allocator.dupe(u8, text_ptr[0..text_len]);
    errdefer allocator.free(text);
    const types: []i32 = if (count > 0) try allocator.dupe(i32, raw.types.?[0..count]) else try allocator.alloc(i32, 0);
    errdefer if (types.len > 0) allocator.free(types);
    const starts: []i32 = if (count > 0) try allocator.dupe(i32, raw.starts.?[0..count]) else try allocator.alloc(i32, 0);
    errdefer if (starts.len > 0) allocator.free(starts);
    const ends: []i32 = if (count > 0) try allocator.dupe(i32, raw.ends.?[0..count]) else try allocator.alloc(i32, 0);
    errdefer if (ends.len > 0) allocator.free(ends);
    return .{ .text = text, .types = types, .starts = starts, .ends = ends };
}

pub fn formatNumber(allocator: std.mem.Allocator, handle: Handle, value: f64) !Result {
    if (!native_available) return error.IntlUnavailable;
    var status: i32 = 0;
    const raw = lou_icu_number_format(handle.ptr, value, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return copyResult(allocator, raw);
}

pub fn formatDate(allocator: std.mem.Allocator, handle: Handle, epoch_ms: f64) !Result {
    if (!native_available) return error.IntlUnavailable;
    var status: i32 = 0;
    const raw = lou_icu_date_format(handle.ptr, epoch_ms, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return copyResult(allocator, raw);
}

/// Open a date-interval formatter (CLDR range patterns), format one
/// range, and close it. Skeleton and style modes mirror `formatDateOnce`.
pub fn formatDateIntervalOnce(allocator: std.mem.Allocator, locale: []const u8, timezone: []const u8, skeleton: ?[]const u8, date_style: i32, time_style: i32, from_ms: f64, to_ms: f64) !Result {
    if (!native_available) return error.IntlUnavailable;
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    const tz = try dupeZ(allocator, timezone);
    defer allocator.free(tz);
    var sk_z: ?[:0]u8 = null;
    if (skeleton) |sk| sk_z = try dupeZ(allocator, sk);
    defer if (sk_z) |sk| allocator.free(sk);
    var status: i32 = 0;
    const ptr = lou_icu_date_interval_open(
        loc.ptr,
        tz.ptr,
        if (sk_z) |sk| sk.ptr else null,
        date_style,
        time_style,
        &status,
    ) orelse return error.IntlFormatError;
    try checkStatus(status);
    const handle = Handle{ .ptr = ptr };
    defer closeHandleNow(handle);
    status = 0;
    const raw = lou_icu_date_interval_format(handle.ptr, from_ms, to_ms, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return copyResult(allocator, raw);
}

fn dupeCZ(allocator: std.mem.Allocator, raw: ?[*]u8, len: i32) ![]u8 {
    const ptr = raw orelse return error.IntlFormatError;
    defer std.c.free(ptr);
    return allocator.dupe(u8, ptr[0..@intCast(@max(len, 0))]);
}

/// style: 0 long, 1 short, 2 narrow.
pub fn openRelative(allocator: std.mem.Allocator, locale: []const u8, style: i32) !Handle {
    if (!native_available) return error.IntlUnavailable;
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    var status: i32 = 0;
    const ptr = lou_icu_relative_open(loc.ptr, style, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return .{ .ptr = ptr };
}

/// unit: 0 year, 1 quarter, 2 month, 3 week, 4 day, 5 hour, 6 minute, 7 second.
pub fn formatRelative(allocator: std.mem.Allocator, handle: Handle, value: f64, unit: i32, numeric_auto: bool) ![]u8 {
    if (!native_available) return error.IntlUnavailable;
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_relative_format(handle.ptr, value, unit, if (numeric_auto) 1 else 0, &len, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return dupeCZ(allocator, raw, len);
}

/// type: 0 conjunction, 1 disjunction, 2 unit. width: 0 wide, 1 short, 2 narrow.
pub fn openList(allocator: std.mem.Allocator, locale: []const u8, type_: i32, width: i32) !Handle {
    if (!native_available) return error.IntlUnavailable;
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    var status: i32 = 0;
    const ptr = lou_icu_list_open(loc.ptr, type_, width, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return .{ .ptr = ptr };
}

const ItemArrays = struct {
    /// Owned NUL-terminated copy of each item (len = item.len + 1).
    allocs: [][]u8,
    ptrs: [][*:0]const u8,
    lens: []i32,

    fn deinit(self: *ItemArrays, allocator: std.mem.Allocator) void {
        for (self.allocs) |a| allocator.free(a);
        allocator.free(self.allocs);
        allocator.free(self.ptrs);
        allocator.free(self.lens);
    }
};

fn itemArrays(allocator: std.mem.Allocator, items: []const []const u8) !ItemArrays {
    var arr = ItemArrays{
        .allocs = try allocator.alloc([]u8, items.len),
        .ptrs = try allocator.alloc([*:0]const u8, items.len),
        .lens = try allocator.alloc(i32, items.len),
    };
    errdefer arr.deinit(allocator);
    for (items, 0..) |item, i| {
        const mem = try allocator.alloc(u8, item.len + 1);
        @memcpy(mem[0..item.len], item);
        mem[item.len] = 0;
        arr.allocs[i] = mem;
        arr.ptrs[i] = @ptrCast(mem.ptr);
        arr.lens[i] = @intCast(item.len);
    }
    return arr;
}

pub fn closeHandleNow(handle: Handle) void {
    lou_icu_formatter_close(handle.ptr);
}

/// Open, format one relative value, and close. style: 0 long, 1 short, 2 narrow.
pub fn formatRelativeOnce(allocator: std.mem.Allocator, locale: []const u8, style: i32, value: f64, unit: i32, numeric_auto: bool) ![]u8 {
    const handle = try openRelative(allocator, locale, style);
    defer closeHandleNow(handle);
    return formatRelative(allocator, handle, value, unit, numeric_auto);
}

/// Open, format one list, and close. type: 0 conjunction, 1 disjunction,
/// 2 unit. width: 0 wide, 1 short, 2 narrow.
pub fn formatListOnce(allocator: std.mem.Allocator, locale: []const u8, type_: i32, width: i32, items: []const []const u8) ![]u8 {
    const handle = try openList(allocator, locale, type_, width);
    defer closeHandleNow(handle);
    return formatList(allocator, handle, items);
}

pub fn formatList(allocator: std.mem.Allocator, handle: Handle, items: []const []const u8) ![]u8 {
    if (!native_available) return error.IntlUnavailable;
    var arr = try itemArrays(allocator, items);
    defer arr.deinit(allocator);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_list_format(handle.ptr, arr.ptrs.ptr, arr.lens.ptr, @intCast(items.len), &len, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return dupeCZ(allocator, raw, len);
}

/// Like formatList, but also returns field parts (0 = literal, 1 = element)
/// with UChar offsets into Result.text's UTF-16 form — callers that sliced
/// the UTF-8 text must map offsets themselves (see ListFormat.formatToParts
/// in intl.zig, which converts via UTF-16 indices).
pub fn formatListParts(allocator: std.mem.Allocator, locale: []const u8, type_: i32, width: i32, items: []const []const u8) !Result {
    if (!native_available) return error.IntlUnavailable;
    const handle = try openList(allocator, locale, type_, width);
    defer closeHandleNow(handle);
    var arr = try itemArrays(allocator, items);
    defer arr.deinit(allocator);
    var status: i32 = 0;
    const raw = lou_icu_list_format_parts(handle.ptr, arr.ptrs.ptr, arr.lens.ptr, @intCast(items.len), &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return copyResult(allocator, raw);
}

/// kind: 0 region, 1 language, 2 script, 3 currency, 4 full locale name.
pub fn displayName(allocator: std.mem.Allocator, code: []const u8, in_locale: []const u8, kind: i32) ![]u8 {
    if (!native_available) return error.IntlUnavailable;
    const c = try dupeZ(allocator, code);
    defer allocator.free(c);
    const loc = try dupeZ(allocator, in_locale);
    defer allocator.free(loc);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_display_name(c.ptr, loc.ptr, kind, &len, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return dupeCZ(allocator, raw, len);
}

pub fn maximizeLocale(allocator: std.mem.Allocator, locale: []const u8) ![]u8 {
    if (!native_available) return allocator.dupe(u8, locale);
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_maximize_locale(loc.ptr, &len, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return dupeCZ(allocator, raw, len);
}

/// Open a date formatter, format one instant, and close it.
pub fn formatDateOnce(allocator: std.mem.Allocator, locale: []const u8, timezone: []const u8, skeleton: ?[]const u8, date_style: i32, time_style: i32, epoch_ms: f64) !Result {
    const handle = try openDate(allocator, locale, timezone, skeleton, date_style, time_style);
    defer closeHandleNow(handle);
    return formatDate(allocator, handle, epoch_ms);
}

/// Open a number formatter from a skeleton, format one value, close it.
pub fn formatNumberOnce(allocator: std.mem.Allocator, locale: []const u8, skeleton: []const u8, value: f64) !Result {
    if (!native_available) return error.IntlUnavailable;
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    const sk = try dupeZ(allocator, skeleton);
    defer allocator.free(sk);
    var status: i32 = 0;
    const ptr = lou_icu_number_open(loc.ptr, sk.ptr, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    const handle = Handle{ .ptr = ptr };
    defer closeHandleNow(handle);
    return formatNumber(allocator, handle, value);
}

/// Default fraction digits for a currency code (2 when ICU unavailable).
pub fn currencyFractionDigits(allocator: std.mem.Allocator, code: []const u8) i32 {
    if (!native_available) return 2;
    const c = dupeZ(allocator, code) catch return 2;
    defer allocator.free(c);
    return lou_icu_currency_fraction_digits(c.ptr);
}

/// Pluralized currency name ("US dollar" / "US dollars").
pub fn currencyPluralName(allocator: std.mem.Allocator, code: []const u8, locale: []const u8, plural_count: []const u8) ![]u8 {
    if (!native_available) return error.IntlUnavailable;
    const c = try dupeZ(allocator, code);
    defer allocator.free(c);
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    const pc = try dupeZ(allocator, plural_count);
    defer allocator.free(pc);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_currency_plural_name(c.ptr, loc.ptr, pc.ptr, &len, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return dupeCZ(allocator, raw, len);
}

/// Best-fit ICU pattern for a skeleton in a locale.
pub fn bestPattern(allocator: std.mem.Allocator, locale: []const u8, skeleton: []const u8) ![]u8 {
    if (!native_available) return error.IntlUnavailable;
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    const sk = try dupeZ(allocator, skeleton);
    defer allocator.free(sk);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_best_pattern(loc.ptr, sk.ptr, &len, &status) orelse return error.IntlFormatError;
    try checkStatus(status);
    return dupeCZ(allocator, raw, len);
}

/// Hour cycle for a locale: 0=h11, 1=h12, 2=h23, 3=h24, -1=unknown.
pub fn dateHourCycle(allocator: std.mem.Allocator, locale: []const u8) i32 {
    if (!native_available) return -1;
    const loc = dupeLocaleId(allocator, locale) catch return -1;
    defer allocator.free(loc);
    return lou_icu_date_hour_cycle(loc.ptr);
}

pub fn timezoneOffsetMinutes(timezone: []const u8, epoch_ms: f64) !i32 {
    if (!native_available) return error.IntlUnavailable;
    var stack: [128]u8 = undefined;
    const zone = if (timezone.len < stack.len) blk: {
        @memcpy(stack[0..timezone.len], timezone);
        stack[timezone.len] = 0;
        break :blk stack[0..timezone.len :0];
    } else blk: {
        const allocator = std.heap.c_allocator;
        const z = try dupeZ(allocator, timezone);
        defer allocator.free(z);
        break :blk z;
    };
    var status: i32 = 0;
    const minutes = lou_icu_timezone_offset(zone.ptr, epoch_ms, &status);
    try checkStatus(status);
    return minutes;
}

pub fn timezoneName(allocator: std.mem.Allocator, timezone: []const u8, epoch_ms: f64) ![]u8 {
    if (!native_available) return error.IntlUnavailable;
    const zone = try dupeZ(allocator, timezone);
    defer allocator.free(zone);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_timezone_name(zone.ptr, epoch_ms, &len, &status) orelse return error.IntlFormatError;
    defer std.c.free(raw);
    try checkStatus(status);
    return allocator.dupe(u8, raw[0..@intCast(@max(len, 0))]);
}

pub fn defaultTimezone(allocator: std.mem.Allocator) ![]u8 {
    if (!native_available) return allocator.dupe(u8, "UTC");
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_default_timezone(&len, &status) orelse return error.IntlFormatError;
    defer std.c.free(raw);
    try checkStatus(status);
    return allocator.dupe(u8, raw[0..@intCast(@max(len, 0))]);
}

pub fn canonicalizeLocale(allocator: std.mem.Allocator, locale: []const u8) ![]u8 {
    if (!native_available) {
        var out = try allocator.alloc(u8, locale.len);
        for (locale, 0..) |ch, i| out[i] = if (ch == '_') '-' else std.ascii.toLower(ch);
        return out;
    }
    const loc = try dupeLocaleId(allocator, locale);
    defer allocator.free(loc);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_canonicalize_locale(loc.ptr, &len, &status) orelse return error.IntlFormatError;
    defer std.c.free(raw);
    try checkStatus(status);
    return allocator.dupe(u8, raw[0..@intCast(@max(len, 0))]);
}
