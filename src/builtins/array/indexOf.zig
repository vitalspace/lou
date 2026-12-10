const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const Environment = @import("../../evaluator.zig").Environment;
const arrayLike = @import("array_like.zig");

/// JS ToIntegerOrInfinity truncated to i64 with saturation (NaN -> 0);
/// plain @intFromFloat panics on NaN/Infinity/out-of-range.
fn satI64(f: f64) i64 {
    if (std.math.isNan(f)) return 0;
    if (f >= 9223372036854775807.0) return std.math.maxInt(i64);
    if (f <= -9223372036854775808.0) return std.math.minInt(i64);
    return @intFromFloat(f);
}

fn valEq(l: Types.Value, r: Types.Value) bool {
    return switch (l) {
        .integer => |li| switch (r) {
            .integer => |ri| li == ri,
            .float => |rf| @as(f64, @floatFromInt(li)) == rf,
            else => false,
        },
        .float => |lf| switch (r) {
            .float => |rf| lf == rf,
            .integer => |ri| lf == @as(f64, @floatFromInt(ri)),
            else => false,
        },
        .big_int => |lb| switch (r) {
            .big_int => |rb| lb.compare(rb) == .eq,
            else => false,
        },
        .string => |ls| switch (r) {
            .string => |rs| std.mem.eql(u8, ls, rs),
            else => false,
        },
        .boolean => |lb| switch (r) {
            .boolean => |rb| lb == rb,
            else => false,
        },
        .void => r == .void,
        .null => r == .null,
        .hole => r == .void,
        .js_object => |lo| r == .js_object and lo == r.js_object,
        .array => |la| r == .array and la == r.array,
        .object => |lo| r == .object and lo == r.object,
        .regexp => |lr| r == .regexp and lr == r.regexp,
        .symbol => |ls| r == .symbol and ls == r.symbol,
        .function => |lf| r == .function and lf == r.function,
        .closure => |lc| r == .closure and lc == r.closure,
        .generator => |lg| r == .generator and lg == r.generator,
        .iterator => |li| r == .iterator and li == r.iterator,
        else => false,
    };
}

pub fn IndexOf(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .integer = -1 } };
    if (args[0] != .array) {
        // Sparse array-like: iterate present indices only.
        if (args[0] != .js_object and args[0] != .string) return .{ .value = .{ .integer = -1 } };
        const total = arrayLike.sourceLength(args[0]);
        var from_index: i64 = 0;
        if (args.len > 2) {
            from_index = switch (args[2]) {
                .integer => |i| i,
                .float => |f| satI64(f),
                else => 0,
            };
        }
        if (from_index < 0) from_index = @max(0, @as(i64, @intCast(total)) + from_index);
        const from_usize: usize = if (from_index > 0) @intCast(from_index) else 0;
        if (arrayLike.presentIndices(env, args[0])) |idxs| {
            defer env.allocator.free(idxs);
            for (idxs) |idx| {
                if (idx < from_usize) continue;
                const v = arrayLike.getAtPresent(env, args[0], idx);
                if (v != .hole and valEq(v, args[1])) return .{ .value = .{ .integer = @intCast(idx) } };
            }
            return .{ .value = .{ .integer = -1 } };
        }
        // Strings: linear scan (bounded by actual length).
        var i: usize = from_usize;
        while (i < total) : (i += 1) {
            const v = arrayLike.getAtPresent(env, args[0], i);
            if (v != .hole and valEq(v, args[1])) return .{ .value = .{ .integer = @intCast(i) } };
        }
        return .{ .value = .{ .integer = -1 } };
    }

    const source = args[0].array;
    const search_element = args[1];

    var from_index: i64 = 0;
    if (args.len > 2) {
        from_index = switch (args[2]) {
            .integer => |i| i,
            .float => |f| satI64(f),
            else => 0,
        };
    }

    if (from_index < 0) {
        from_index = @max(0, @as(i64, @intCast(source.elements.items.len)) + from_index);
    }

    if (from_index >= @as(i64, @intCast(source.elements.items.len))) {
        return .{ .value = .{ .integer = -1 } };
    }

    var i: usize = @as(usize, @intCast(from_index));
    while (i < source.elements.items.len) : (i += 1) {
        if (source.elements.items[i] == .hole) continue;
        if (valEq(source.elements.items[i], search_element)) {
            return .{ .value = .{ .integer = @intCast(i) } };
        }
    }

    return .{ .value = .{ .integer = -1 } };
}

const testing = std.testing;

test "indexOf finds element" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .string = "ant" });
    try array.elements.append(allocator, .{ .string = "bison" });
    try array.elements.append(allocator, .{ .string = "camel" });
    try array.elements.append(allocator, .{ .string = "duck" });
    try array.elements.append(allocator, .{ .string = "bison" });

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "bison" } };
    const result = IndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 1), result.value.integer);
}

test "indexOf with fromIndex" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .string = "ant" });
    try array.elements.append(allocator, .{ .string = "bison" });
    try array.elements.append(allocator, .{ .string = "camel" });
    try array.elements.append(allocator, .{ .string = "duck" });
    try array.elements.append(allocator, .{ .string = "bison" });

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "bison" }, .{ .integer = 2 } };
    const result = IndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 4), result.value.integer);
}

test "indexOf returns -1 when not found" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .string = "ant" });
    try array.elements.append(allocator, .{ .string = "bison" });

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "giraffe" } };
    const result = IndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "indexOf empty array returns -1" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 1 } };
    const result = IndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "indexOf no args returns -1" {
    const result = IndexOf(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "indexOf non-array returns -1" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .integer = 42 } };
    const result = IndexOf(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "indexOf with negative fromIndex" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 1 }, .{ .integer = -2 } };
    const result = IndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}
