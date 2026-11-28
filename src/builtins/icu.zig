//! Thin ICU-backed Unicode services used by the string builtins.
//!
//! Lou links against the system ICU (`icuuc`/`icui18n`) so normalization,
//! locale-aware case mapping and collation match the Unicode data used by
//! Node and Bun instead of the small Latin-1 fallback tables. The C shim
//! handles ICU's versioned symbol names; this file only speaks a stable,
//! small ABI.

const std = @import("std");
const builtin = @import("builtin");

// A bare `zig test src/main.zig` does not go through build.zig, so the C shim
// and the ICU system libraries are not part of that link. The build/test suite
// links libc (and therefore ICU); the direct test command checks the documented
// fallback contract instead of skipping tests.
pub const native_available = builtin.link_libc;

extern fn lou_icu_normalize(form: c_int, src: [*]const u8, src_len: i32, out_len: *i32) ?[*]u8;
extern fn lou_icu_change_case(upper: c_int, locale: [*:0]const u8, src: [*]const u8, src_len: i32, out_len: *i32) ?[*]u8;
extern fn lou_icu_collate(
    left: [*]const u8,
    left_len: i32,
    right: [*]const u8,
    right_len: i32,
    locale: [*:0]const u8,
    sensitivity: c_int,
    numeric: c_int,
    ignore_punctuation: c_int,
    order: *i32,
) c_int;
extern fn lou_icu_free(ptr: ?[*]u8) void;

pub const NormalizationForm = enum(c_int) { nfc = 0, nfd = 1, nfkc = 2, nfkd = 3 };

pub const Sensitivity = enum(c_int) { base = 0, accent = 1, case = 2, variant = 3 };

pub const CollationOptions = struct {
    sensitivity: ?Sensitivity = null,
    numeric: bool = false,
    ignore_punctuation: bool = false,
};

fn dupeZ(allocator: std.mem.Allocator, text: []const u8) ![:0]u8 {
    const out = try allocator.allocSentinel(u8, text.len, 0);
    @memcpy(out[0..text.len], text);
    return out;
}

/// Copy a malloc-owned ICU result into the caller's allocator and release it.
fn takeResult(allocator: std.mem.Allocator, ptr: ?[*]u8, len: i32) !?[]u8 {
    const raw = ptr orelse return null;
    defer lou_icu_free(raw);
    if (len < 0) return null;
    return try allocator.dupe(u8, raw[0..@intCast(len)]);
}

/// Unicode-normalize `text`. Returns null when ICU rejects the input.
pub fn normalize(allocator: std.mem.Allocator, text: []const u8, form: NormalizationForm) !?[]u8 {
    if (comptime !native_available) return null;
    var out_len: i32 = 0;
    const raw = lou_icu_normalize(@backingInt(form), text.ptr, @intCast(text.len), &out_len);
    return takeResult(allocator, raw, out_len);
}

fn changeCase(allocator: std.mem.Allocator, text: []const u8, locale: []const u8, upper: bool) !?[]u8 {
    if (comptime !native_available) return null;
    const locale_z = try dupeZ(allocator, locale);
    defer allocator.free(locale_z);
    var out_len: i32 = 0;
    const raw = lou_icu_change_case(@intFromBool(upper), locale_z.ptr, text.ptr, @intCast(text.len), &out_len);
    return takeResult(allocator, raw, out_len);
}

/// Locale-aware lower-casing. An empty locale selects ICU's default locale.
pub fn toLowerCase(allocator: std.mem.Allocator, text: []const u8, locale: []const u8) !?[]u8 {
    return changeCase(allocator, text, locale, false);
}

/// Locale-aware upper-casing. An empty locale selects ICU's default locale.
pub fn toUpperCase(allocator: std.mem.Allocator, text: []const u8, locale: []const u8) !?[]u8 {
    return changeCase(allocator, text, locale, true);
}

/// Unicode collation order (-1, 0, 1).
pub fn collate(
    allocator: std.mem.Allocator,
    left: []const u8,
    right: []const u8,
    locale: []const u8,
    options: CollationOptions,
) !?i32 {
    if (comptime !native_available) return null;
    if (std.mem.eql(u8, left, right)) return 0;

    const locale_z = try dupeZ(allocator, locale);
    defer allocator.free(locale_z);
    const sensitivity: c_int = if (options.sensitivity) |value| @backingInt(value) else -1;
    var order: i32 = 0;
    const status = lou_icu_collate(
        left.ptr,
        @intCast(left.len),
        right.ptr,
        @intCast(right.len),
        locale_z.ptr,
        sensitivity,
        @intFromBool(options.numeric),
        @intFromBool(options.ignore_punctuation),
        &order,
    );
    if (status != 0) return null;
    return order;
}

const testing = std.testing;

test "normalize matches canonical equivalence" {
    if (!native_available) {
        try testing.expect((try normalize(testing.allocator, "caf\u{00e9}", .nfc)) == null);
        return;
    }
    const composed = (try normalize(testing.allocator, "caf\u{00e9}", .nfc)).?;
    defer testing.allocator.free(composed);
    const decomposed = (try normalize(testing.allocator, "cafe\u{0301}", .nfc)).?;
    defer testing.allocator.free(decomposed);
    try testing.expectEqualStrings(composed, decomposed);
}

test "normalize expands compatibility characters" {
    if (!native_available) {
        try testing.expect((try normalize(testing.allocator, "\u{fb01}", .nfkd)) == null);
        return;
    }
    const result = (try normalize(testing.allocator, "\u{fb01}", .nfkd)).?;
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("fi", result);
}

test "locale case mapping handles Turkish" {
    if (!native_available) {
        try testing.expect((try toLowerCase(testing.allocator, "I", "tr")) == null);
        return;
    }
    const lower = (try toLowerCase(testing.allocator, "I", "tr")).?;
    defer testing.allocator.free(lower);
    try testing.expectEqualStrings("\u{0131}", lower);

    const upper = (try toUpperCase(testing.allocator, "i", "tr")).?;
    defer testing.allocator.free(upper);
    try testing.expectEqualStrings("\u{0130}", upper);
}

test "collation ignores accents at primary strength" {
    if (!native_available) {
        try testing.expect((try collate(testing.allocator, "cafe", "caf\u{00e9}", "", .{ .sensitivity = .base })) == null);
        return;
    }
    const order = (try collate(testing.allocator, "cafe", "caf\u{00e9}", "", .{ .sensitivity = .base })).?;
    try testing.expectEqual(@as(i32, 0), order);
}
