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

pub fn LastIndexOf(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .integer = -1 } };
    if (args[0] != .array) {
        if (args[0] != .js_object and args[0] != .string) return .{ .value = .{ .integer = -1 } };
        const total = arrayLike.sourceLength(args[0]);
        if (total == 0) return .{ .value = .{ .integer = -1 } };
        var from_index: i64 = @intCast(total - 1);
        if (args.len > 2) {
            from_index = switch (args[2]) {
                .integer => |i| i,
                .float => |f| satI64(f),
                else => from_index,
            };
        }
        if (from_index < 0) from_index = @max(0, @as(i64, @intCast(total)) + from_index);
        if (from_index >= @as(i64, @intCast(total))) from_index = @intCast(total - 1);
        const from_usize: usize = @intCast(from_index);
        if (arrayLike.presentIndices(env, args[0])) |idxs| {
            defer env.allocator.free(idxs);
            var k: usize = idxs.len;
            while (k > 0) {
                k -= 1;
                const idx = idxs[k];
                if (idx > from_usize) continue;
                const v = arrayLike.getAtPresent(env, args[0], idx);
                if (v != .hole and valEq(v, args[1])) return .{ .value = .{ .integer = @intCast(idx) } };
            }
            return .{ .value = .{ .integer = -1 } };
        }
        var i: usize = from_usize + 1;
        while (i > 0) {
            i -= 1;
            const v = arrayLike.getAtPresent(env, args[0], i);
            if (v != .hole and valEq(v, args[1])) return .{ .value = .{ .integer = @intCast(i) } };
        }
        return .{ .value = .{ .integer = -1 } };
    }

    const source = args[0].array;
    const search_element = args[1];

    const len = source.elements.items.len;
    if (len == 0) return .{ .value = .{ .integer = -1 } };

    var from_index: i64 = @intCast(len - 1);
    if (args.len > 2) {
        from_index = switch (args[2]) {
            .integer => |i| i,
            .float => |f| satI64(f),
            else => from_index,
        };
    }

    if (from_index < 0) {
        from_index = @max(0, @as(i64, @intCast(len)) + from_index);
    }

    if (from_index >= @as(i64, @intCast(len))) {
        from_index = @intCast(len - 1);
    }

    var i: i64 = from_index;
    while (i >= 0) {
        if (source.elements.items[@as(usize, @intCast(i))] == .hole) { i -= 1; continue; }
        if (valEq(source.elements.items[@as(usize, @intCast(i))], search_element)) {
            return .{ .value = .{ .integer = i } };
        }
        i -= 1;
    }

    return .{ .value = .{ .integer = -1 } };
}

const testing = std.testing;

test "lastIndexOf finds last occurrence" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .string = "Dodo" });
    try array.elements.append(allocator, .{ .string = "Tiger" });
    try array.elements.append(allocator, .{ .string = "Penguin" });
    try array.elements.append(allocator, .{ .string = "Dodo" });

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "Dodo" } };
    const result = LastIndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 3), result.value.integer);
}

test "lastIndexOf with fromIndex" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .string = "Dodo" });
    try array.elements.append(allocator, .{ .string = "Tiger" });
    try array.elements.append(allocator, .{ .string = "Penguin" });
    try array.elements.append(allocator, .{ .string = "Dodo" });

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "Dodo" }, .{ .integer = 2 } };
    const result = LastIndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 0), result.value.integer);
}

test "lastIndexOf returns -1 when not found" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .string = "Dodo" });

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "giraffe" } };
    const result = LastIndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "lastIndexOf empty array returns -1" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 1 } };
    const result = LastIndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "lastIndexOf no args returns -1" {
    const result = LastIndexOf(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "lastIndexOf non-array returns -1" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .integer = 42 } };
    const result = LastIndexOf(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "lastIndexOf with negative fromIndex" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 1 });

    var args = [_]Types.Value{ .{ .array = array }, .{ .integer = 1 }, .{ .integer = -2 } };
    const result = LastIndexOf(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 0), result.value.integer);
}
