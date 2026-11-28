const std = @import("std");
const Types = @import("../../types/types.zig");
const icu = @import("../icu.zig");

pub fn LocaleCompare(args: []const Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .integer = 0 } };
    const s = switch (args[0]) {
        .string => |ss| ss,
        else => return .{ .value = .{ .integer = 0 } },
    };
    const compareString = switch (args[1]) {
        .string => |ss| ss,
        else => return .{ .value = .{ .integer = 0 } },
    };
    var locale: []const u8 = "";
    if (args.len >= 3) {
        switch (args[2]) {
            .string => |loc| locale = loc,
            .array => |arr| {
                if (arr.elements.items.len > 0 and arr.elements.items[0] == .string) {
                    locale = arr.elements.items[0].string;
                }
            },
            else => {},
        }
    }

    var options: icu.CollationOptions = .{};
    if (args.len >= 4 and args[3] == .js_object) {
        const obj = args[3].js_object;
        if (obj.properties.get("sensitivity")) |value| {
            if (value == .string) {
                if (std.mem.eql(u8, value.string, "base")) {
                    options.sensitivity = .base;
                } else if (std.mem.eql(u8, value.string, "accent")) {
                    options.sensitivity = .accent;
                } else if (std.mem.eql(u8, value.string, "case")) {
                    options.sensitivity = .case;
                } else if (std.mem.eql(u8, value.string, "variant")) {
                    options.sensitivity = .variant;
                }
            }
        }
        if (obj.properties.get("numeric")) |value| {
            if (value == .boolean) options.numeric = value.boolean;
        }
        if (obj.properties.get("ignorePunctuation")) |value| {
            if (value == .boolean) options.ignore_punctuation = value.boolean;
        }
    }

    if (std.mem.eql(u8, s, compareString)) return .{ .value = .{ .integer = 0 } };
    if (icu.native_available) {
        if (icu.collate(env.allocator, s, compareString, locale, options) catch null) |order| {
            return .{ .value = .{ .integer = order } };
        }
    }

    const order = std.mem.order(u8, s, compareString);
    return .{ .value = .{ .integer = if (order == .lt) -1 else 1 } };
}

const testing = std.testing;

fn compareInEnv(args: []Types.Value) !i64 {
    var env = try Types.Environment.init(testing.allocator, null);
    defer env.deinit();
    const result = LocaleCompare(args, &env);
    try testing.expect(result == .value);
    return result.value.integer;
}

test "localeCompare equal strings" {
    var args = [_]Types.Value{ .{ .string = "hello" }, .{ .string = "hello" } };
    const order = try compareInEnv(&args);
    try testing.expectEqual(@as(i64, 0), order);
}

test "localeCompare less than" {
    var args = [_]Types.Value{ .{ .string = "apple" }, .{ .string = "banana" } };
    const order = try compareInEnv(&args);
    try testing.expect(order < 0);
}

test "localeCompare greater than" {
    var args = [_]Types.Value{ .{ .string = "banana" }, .{ .string = "apple" } };
    const order = try compareInEnv(&args);
    try testing.expect(order > 0);
}

test "localeCompare case sensitive" {
    var args = [_]Types.Value{ .{ .string = "Hello" }, .{ .string = "hello" } };
    const order = try compareInEnv(&args);
    try testing.expect(order != 0);
}

test "localeCompare empty strings" {
    var args = [_]Types.Value{ .{ .string = "" }, .{ .string = "" } };
    const order = try compareInEnv(&args);
    try testing.expectEqual(@as(i64, 0), order);
}

test "localeCompare non-string this returns 0" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .string = "hello" } };
    const order = try compareInEnv(&args);
    try testing.expectEqual(@as(i64, 0), order);
}

test "localeCompare non-string arg returns 0" {
    var args = [_]Types.Value{ .{ .string = "hello" }, .{ .integer = 42 } };
    const order = try compareInEnv(&args);
    try testing.expectEqual(@as(i64, 0), order);
}

test "localeCompare less than shorter prefix" {
    var args = [_]Types.Value{ .{ .string = "abc" }, .{ .string = "abcd" } };
    const order = try compareInEnv(&args);
    try testing.expect(order < 0);
}

test "localeCompare greater than longer prefix" {
    var args = [_]Types.Value{ .{ .string = "abcd" }, .{ .string = "abc" } };
    const order = try compareInEnv(&args);
    try testing.expect(order > 0);
}
