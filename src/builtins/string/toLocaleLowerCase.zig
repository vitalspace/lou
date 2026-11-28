const std = @import("std");
const Types = @import("../../types/types.zig");
const Environment = @import("../../evaluator.zig").Environment;
const icu = @import("../icu.zig");

fn isTurkishLocale(locale: []const u8) bool {
    if (locale.len < 2) return false;
    const prefix = locale[0..2];
    return std.mem.eql(u8, prefix, "tr") or std.mem.eql(u8, prefix, "az");
}

pub fn ToLocaleLower(args: []const Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1) return .{ .value = .{ .string = "" } };
    const s = switch (args[0]) {
        .string => |s| s,
        else => return .{ .value = .{ .void = {} } },
    };

    var locale: []const u8 = "";
    if (args.len >= 2) {
        switch (args[1]) {
            .string => |loc| locale = loc,
            .array => |arr| {
                if (arr.elements.items.len > 0 and arr.elements.items[0] == .string) {
                    locale = arr.elements.items[0].string;
                }
            },
            else => {},
        }
    }
    const turkish = isTurkishLocale(locale);

    if (icu.toLowerCase(env.allocator, s, locale) catch null) |mapped| {
        env.owned_strings.append(env.allocator, mapped) catch {};
        return .{ .value = .{ .string = mapped } };
    }

    var buf = std.ArrayList(u8).initCapacity(env.allocator, s.len) catch {
        return .{ .value = .{ .void = {} } };
    };
    var i: usize = 0;
    while (i < s.len) {
        const byte_len = std.unicode.utf8ByteSequenceLength(s[i]) catch {
            buf.append(env.allocator, s[i]) catch {};
            i += 1;
            continue;
        };
        const cp = std.unicode.utf8Decode(s[i .. i + byte_len]) catch {
            buf.appendSlice(env.allocator, s[i .. i + byte_len]) catch {};
            i += byte_len;
            continue;
        };
        const lower: u21 = if (turkish and cp == 'I') 0x0131 else switch (@as(u21, @intCast(cp))) {
            'A'...'Z' => cp + 32,
            else => cp,
        };
        var encoded: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(lower, &encoded) catch unreachable;
        buf.appendSlice(env.allocator, encoded[0..len]) catch {};
        i += byte_len;
    }
    const result = buf.toOwnedSlice(env.allocator) catch {
        return .{ .value = .{ .void = {} } };
    };
    env.owned_strings.append(env.allocator, result) catch {};
    return .{ .value = .{ .string = result } };
}

const testing = std.testing;

test "toLocaleLowerCase converts uppercase" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{ .{ .string = "HELLO" } };
    const result = ToLocaleLower(&args, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .string);
    try testing.expectEqualStrings("hello", result.value.string);
}

test "toLocaleLowerCase no change for already lowercase" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{ .{ .string = "istanbul" } };
    const result = ToLocaleLower(&args, &env);
    try testing.expectEqualStrings("istanbul", result.value.string);
}

test "toLocaleLowerCase with locales parameter" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{ .{ .string = "ISTANBUL" }, .{ .string = "en-US" } };
    const result = ToLocaleLower(&args, &env);
    try testing.expect(result == .value);
    try testing.expectEqualStrings("istanbul", result.value.string);
}

test "toLocaleLowerCase Turkish locale" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{ .{ .string = "I" }, .{ .string = "tr" } };
    const result = ToLocaleLower(&args, &env);
    try testing.expectEqualStrings("\u{131}", result.value.string);
}

test "toLocaleLowerCase empty string" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{ .{ .string = "" } };
    const result = ToLocaleLower(&args, &env);
    try testing.expectEqualStrings("", result.value.string);
}

test "toLocaleLowerCase non-string returns void" {
    var args = [_]Types.Value{ .{ .integer = 42 } };
    const result = ToLocaleLower(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "toLocaleLowerCase no args returns empty string" {
    const result = ToLocaleLower(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .string);
    try testing.expectEqualStrings("", result.value.string);
}
