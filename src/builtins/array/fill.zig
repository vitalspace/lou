const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const testing = std.testing;

/// JS ToIntegerOrInfinity truncated to i64 with saturation (NaN -> 0);
/// plain @intFromFloat panics on NaN/Infinity/out-of-range.
fn satI64(f: f64) i64 {
    if (std.math.isNan(f)) return 0;
    if (f >= 9223372036854775807.0) return std.math.maxInt(i64);
    if (f <= -9223372036854775808.0) return std.math.minInt(i64);
    return @intFromFloat(f);
}

fn toInt(v: Types.Value, fallback: i64) i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| {
            if (std.math.isNan(f)) return fallback;
            return satI64(f);
        },
        else => fallback,
    };
}

fn clampStart(raw: i64, len: i64) i64 {
    if (raw < -len) return 0;
    if (raw < 0) return raw + len;
    return raw;
}

fn clampEnd(raw: i64, len: i64) i64 {
    if (raw < -len) return 0;
    if (raw < 0) return raw + len;
    return if (raw > len) len else raw;
}

pub fn Fill(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    if (args[0] != .array) return .{ .value = .{ .void = {} } };

    const array = args[0].array;
    const value = args[1];
    const len = @as(i64, @intCast(array.elements.items.len));

    const start = clampStart(if (args.len >= 3) toInt(args[2], 0) else 0, len);
    const end = clampEnd(if (args.len >= 4) toInt(args[3], len) else len, len);

    if (start >= len or start >= end) return .{ .value = .{ .array = array } };

    @memset(array.elements.items[@as(usize, @intCast(start))..@as(usize, @intCast(end))], value);

    return .{ .value = .{ .array = array } };
}

test "fill fills array with value" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items[0].integer == 99);
    try testing.expect(result.value.array.elements.items[1].integer == 99);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
}

test "fill with start index" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });
    try array.elements.append(allocator, .{ .integer = 4 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = 2 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items[0].integer == 1);
    try testing.expect(result.value.array.elements.items[1].integer == 2);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
    try testing.expect(result.value.array.elements.items[3].integer == 99);
}

test "fill with start and end index" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });
    try array.elements.append(allocator, .{ .integer = 4 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = 1 }, .{ .integer = 3 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items[0].integer == 1);
    try testing.expect(result.value.array.elements.items[1].integer == 99);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
    try testing.expect(result.value.array.elements.items[3].integer == 4);
}

test "fill with negative start index" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });
    try array.elements.append(allocator, .{ .integer = 4 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = -2 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items[0].integer == 1);
    try testing.expect(result.value.array.elements.items[1].integer == 2);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
    try testing.expect(result.value.array.elements.items[3].integer == 99);
}

test "fill with negative end index" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });
    try array.elements.append(allocator, .{ .integer = 4 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = 0 }, .{ .integer = -1 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items[0].integer == 99);
    try testing.expect(result.value.array.elements.items[1].integer == 99);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
    try testing.expect(result.value.array.elements.items[3].integer == 4);
}

test "fill empty array returns array" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items.len == 0);
}

test "fill no args returns void" {
    const result = Fill(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "fill non-array returns void" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .integer = 99 } };
    const result = Fill(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "fill with start >= len returns array unchanged" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = 5 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items[0].integer == 1);
    try testing.expect(result.value.array.elements.items[1].integer == 2);
}

test "fill with start >= end returns array unchanged" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = 1 }, .{ .integer = 1 } };
    const result = Fill(&args, undefined);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items[0].integer == 1);
    try testing.expect(result.value.array.elements.items[1].integer == 2);
}

test "fill with float start index truncates" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .float = 1.7 } };
    const result = Fill(&args, undefined);

    try testing.expect(result.value.array.elements.items[0].integer == 1);
    try testing.expect(result.value.array.elements.items[1].integer == 99);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
}

test "fill with NaN start treated as 0" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .float = std.math.nan(f64) } };
    const result = Fill(&args, undefined);

    try testing.expect(result.value.array.elements.items[0].integer == 99);
    try testing.expect(result.value.array.elements.items[1].integer == 99);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
}

test "fill with NaN end treated as len" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = 0 }, .{ .float = std.math.nan(f64) } };
    const result = Fill(&args, undefined);

    try testing.expect(result.value.array.elements.items[0].integer == 99);
    try testing.expect(result.value.array.elements.items[1].integer == 99);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
}

test "fill negative start beyond -len clamps to 0" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = -10 } };
    const result = Fill(&args, undefined);

    try testing.expect(result.value.array.elements.items[0].integer == 99);
    try testing.expect(result.value.array.elements.items[1].integer == 99);
    try testing.expect(result.value.array.elements.items[2].integer == 99);
}

test "fill negative end beyond -len clamps to 0" {
    const allocator = testing.allocator;
    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 99 }, .{ .integer = 0 }, .{ .integer = -10 } };
    const result = Fill(&args, undefined);

    try testing.expect(result.value.array.elements.items[0].integer == 1);
    try testing.expect(result.value.array.elements.items[1].integer == 2);
    try testing.expect(result.value.array.elements.items[2].integer == 3);
}
