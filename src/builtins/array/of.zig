const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");

/// `Array.of(...items)` — create a dense array from the arguments.
pub fn Of(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const array = Ast.ArrayObject.init(env.allocator) catch {
        return .{ .value = .{ .void = {} } };
    };
    env.arrays.append(env.allocator, array) catch {
        array.deinit();
        return .{ .value = .{ .void = {} } };
    };
    for (args) |arg| {
        array.elements.append(env.allocator, arg) catch {};
    }
    return .{ .value = .{ .array = array } };
}

const testing = std.testing;

test "Array.of creates a dense array" {
    const allocator = testing.allocator;
    var env = try @import("../../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{ .{ .integer = 1 }, .{ .string = "two" }, .{ .boolean = true } };
    const result = Of(&args, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expectEqual(@as(usize, 3), result.value.array.elements.items.len);
    try testing.expectEqual(@as(i64, 1), result.value.array.elements.items[0].integer);
    try testing.expectEqualStrings("two", result.value.array.elements.items[1].string);
}

test "Array.of with no arguments is empty" {
    const allocator = testing.allocator;
    var env = try @import("../../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    const result = Of(&.{}, &env);
    try testing.expect(result.value == .array);
    try testing.expectEqual(@as(usize, 0), result.value.array.elements.items.len);
}
