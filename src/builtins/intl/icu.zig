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
extern fn lou_icu_formatter_close(handle: ?*anyopaque) void;
extern fn lou_icu_result_free(result: ?*CResult) void;
extern fn lou_icu_timezone_offset(timezone: [*:0]const u8, epoch_ms: f64, status: *i32) i32;
extern fn lou_icu_timezone_name(timezone: [*:0]const u8, epoch_ms: f64, out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_default_timezone(out_len: *i32, status: *i32) ?[*]u8;
extern fn lou_icu_canonicalize_locale(locale: [*:0]const u8, out_len: *i32, status: *i32) ?[*]u8;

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
    const loc = try allocator.dupeZ(u8, locale);
    defer allocator.free(loc);
    const sk = try allocator.dupeZ(u8, skeleton);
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
    const loc = try allocator.dupeZ(u8, locale);
    defer allocator.free(loc);
    const tz = try allocator.dupeZ(u8, timezone);
    defer allocator.free(tz);
    var sk_z: ?[:0]u8 = null;
    if (skeleton) |sk| sk_z = try allocator.dupeZ(u8, sk);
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
    const types = if (count > 0) try allocator.dupe(i32, raw.types.?[0..count]) else &[_]i32{};
    errdefer if (types.len > 0) allocator.free(types);
    const starts = if (count > 0) try allocator.dupe(i32, raw.starts.?[0..count]) else &[_]i32{};
    errdefer if (starts.len > 0) allocator.free(starts);
    const ends = if (count > 0) try allocator.dupe(i32, raw.ends.?[0..count]) else &[_]i32{};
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

pub fn timezoneOffsetMinutes(timezone: []const u8, epoch_ms: f64) !i32 {
    if (!native_available) return error.IntlUnavailable;
    var stack: [128]u8 = undefined;
    const zone = if (timezone.len < stack.len) blk: {
        @memcpy(stack[0..timezone.len], timezone);
        stack[timezone.len] = 0;
        break :blk stack[0..timezone.len :0];
    } else blk: {
        const allocator = std.heap.c_allocator;
        const z = try allocator.dupeZ(u8, timezone);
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
    const zone = try allocator.dupeZ(u8, timezone);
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
    const loc = try allocator.dupeZ(u8, locale);
    defer allocator.free(loc);
    var status: i32 = 0;
    var len: i32 = 0;
    const raw = lou_icu_canonicalize_locale(loc.ptr, &len, &status) orelse return error.IntlFormatError;
    defer std.c.free(raw);
    try checkStatus(status);
    return allocator.dupe(u8, raw[0..@intCast(@max(len, 0))]);
}
