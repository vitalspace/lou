const std = @import("std");
const Types = @import("../../types/types.zig");
const RegexCache = @import("cache.zig");
const RegexEngine = @import("regex.zig");
const RegExpValue = Types.RegExpValue;

/// Validate flags and pattern eagerly, as the RegExp constructor does:
/// duplicate/unknown flags, `u` and `v` together, and malformed
/// patterns are SyntaxErrors at construction time.
fn validateRegExp(env: *Types.Environment, regexp: *RegExpValue, raw_flags: []const u8) bool {
    var seen: [8]bool = .{ false, false, false, false, false, false, false, false };
    for (raw_flags) |flag| {
        const raw_idx: u8 = switch (flag) {
            'd' => 0,
            'g' => 1,
            'i' => 2,
            'm' => 3,
            's' => 4,
            'u' => 5,
            'v' => 6,
            'y' => 7,
            else => {
                _ = @import("../error.zig").throwError(env, "SyntaxError", .{ .string = "Invalid RegExp flags" });
                return false;
            },
        };
        const idx: usize = raw_idx;
        if (seen[idx]) {
            _ = @import("../error.zig").throwError(env, "SyntaxError", .{ .string = "Duplicate RegExp flags" });
            return false;
        }
        seen[idx] = true;
    }
    if (seen[5] and seen[6]) {
        _ = @import("../error.zig").throwError(env, "SyntaxError", .{ .string = "Invalid RegExp flags: 'u' and 'v' cannot be used together" });
        return false;
    }
    const flags = RegexEngine.Flags{
        .global = regexp.global,
        .ignore_case = regexp.ignore_case,
        .multiline = regexp.multiline,
        .dot_all = regexp.dot_all,
        .unicode = regexp.unicode,
        .unicode_sets = regexp.unicode_sets,
        .sticky = regexp.sticky,
        .has_indices = regexp.has_indices,
    };
    var compiled = RegexEngine.Regex.compile(env.allocator, regexp.pattern, flags) catch {
        _ = @import("../error.zig").throwError(env, "SyntaxError", .{ .string = "Invalid RegExp pattern" });
        return false;
    };
    compiled.deinit();
    return true;
}

fn attachCache(env: *Types.Environment, regexp: *RegExpValue) void {
    const root = env.root();
    if (root.regexp_cache) |cache_ptr| {
        regexp.cache = cache_ptr;
        return;
    }
    const cache = RegexCache.Cache.init(root.allocator) catch return;
    root.regexp_cache = @ptrCast(cache);
    root.regexp_cache_deinit = RegexCache.deinitThunk;
    regexp.cache = @ptrCast(cache);
}

pub fn RegExpConstructor(args: []const Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) {
        const regexp = RegExpValue.init(env.allocator, "", "") catch return .{ .value = .{ .void = {} } };
        attachCache(env, regexp);
        env.regexp_objects.append(env.allocator, regexp) catch {
            regexp.deinit();
            return .{ .value = .{ .void = {} } };
        };
        return .{ .value = .{ .regexp = regexp } };
    }

    const regexpMod = @import("regexp.zig");
    const pattern_value = args[0];
    const flags_present = args.len >= 2 and args[1] != .void;
    var pattern: []const u8 = "";
    var flags: []const u8 = "";
    var resolved_from_object = false;
    if (regexpMod.isObjectValue(pattern_value)) {
        const matcher_val = regexpMod.getGenericPropPub(env, pattern_value, "@@match");
        if (env.throw_hit) return .{ .void = {} };
        const pattern_is_regexp = matcher_val != .void and regexpMod.truthyValue(matcher_val);
        if (pattern_is_regexp) {
            if (!flags_present) {
                const pattern_ctor = regexpMod.getGenericPropPub(env, pattern_value, "constructor");
                if (env.throw_hit) return .{ .void = {} };
                if (pattern_ctor == .object) {
                    if (env.getBuiltinObject("RegExp")) |reg_impl| {
                        const pc_impl: *const Types.BuiltinObjectImpl = @ptrCast(@alignCast(pattern_ctor.object));
                        if (pc_impl == reg_impl) return .{ .value = pattern_value };
                    }
                }
            }
            if (pattern_value == .regexp and pattern_value.regexp.extras == null) {
                pattern = pattern_value.regexp.pattern;
                if (flags_present) {
                    flags = regexpMod.toStringValue(env, args[1]) orelse return .{ .void = {} };
                } else {
                    flags = pattern_value.regexp.flags;
                }
            } else {
                const src_val = regexpMod.getGenericPropPub(env, pattern_value, "source");
                if (env.throw_hit) return .{ .void = {} };
                pattern = regexpMod.toStringValue(env, src_val) orelse return .{ .void = {} };
                if (flags_present) {
                    flags = regexpMod.toStringValue(env, args[1]) orelse return .{ .void = {} };
                } else {
                    const fl_val = regexpMod.getGenericPropPub(env, pattern_value, "flags");
                    if (env.throw_hit) return .{ .void = {} };
                    flags = regexpMod.toStringValue(env, fl_val) orelse return .{ .void = {} };
                }
            }
            resolved_from_object = true;
        }
    }
    if (!resolved_from_object) {
        pattern = regexpMod.toStringValue(env, pattern_value) orelse return .{ .void = {} };
        if (flags_present) {
            flags = regexpMod.toStringValue(env, args[1]) orelse return .{ .void = {} };
        }
    }

    const regexp = RegExpValue.init(env.allocator, pattern, flags) catch return .{ .value = .{ .void = {} } };
    if (!validateRegExp(env, regexp, flags)) {
        regexp.deinit();
        return .{ .void = {} };
    }
    attachCache(env, regexp);
    env.regexp_objects.append(env.allocator, regexp) catch {
        regexp.deinit();
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .regexp = regexp } };
}

const testing = std.testing;

test "RegExp constructor with string pattern" {
    var env = try Types.Environment.init(testing.allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{ .{ .string = "test" }, .{ .string = "g" } };
    const result = RegExpConstructor(&args, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .regexp);
    try testing.expectEqualStrings("test", result.value.regexp.pattern);
    try testing.expect(result.value.regexp.global);
    try testing.expect(!result.value.regexp.ignore_case);
}

test "RegExp constructor with regexp arg" {
    var env = try Types.Environment.init(testing.allocator, null);
    defer env.deinit();

    const re = try RegExpValue.init(testing.allocator, "abc", "i");
    defer re.deinit();
    var args = [_]Types.Value{ .{ .regexp = re } };
    const result = RegExpConstructor(&args, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .regexp);
    try testing.expectEqualStrings("abc", result.value.regexp.pattern);
}

test "RegExp constructor no args" {
    var env = try Types.Environment.init(testing.allocator, null);
    defer env.deinit();

    const result = RegExpConstructor(&[_]Types.Value{}, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .regexp);
    try testing.expectEqualStrings("", result.value.regexp.pattern);
}
