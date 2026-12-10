const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const callbackThrow = @import("../callbacks.zig");
const Environment = @import("../../evaluator.zig").Environment;
const evaluate = @import("../../evaluator.zig").evaluate;
const callFunctionValue = @import("../../evaluator.zig").callFunctionValue;
const ocIndex = @import("../../evaluator.zig").ocIndex;
const throwError = @import("../error.zig").throwError;

fn getFuncNode(arg: Types.Value, env: *Types.Environment) ?*Ast.Node {
    return switch (arg) {
        .string => |s| env.getFunction(s),
        .function => |f| @as(*Ast.Node, @ptrCast(@alignCast(f))),
        .closure => |cl| @as(*Ast.Node, @ptrCast(@alignCast(cl.func_node))),
        else => null,
    };
}

/// Resolve a callback argument (string name -> function value, else as-is)
/// for the IsCallable gate that runs before getFuncNode resolution.
fn resolveNodesCb(arg: Types.Value, env: *Types.Environment) Types.Value {
    if (arg == .string) {
        if (getFuncNode(arg, env)) |node| return .{ .function = @ptrCast(node) };
        return arg;
    }
    return arg;
}

pub fn FindIndex(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .integer = -1 } };
    if (args[0] != .array) return .{ .value = .{ .integer = -1 } };

    const source = args[0].array;

    if (args[1] != .string and !callbackThrow.requireCallable(env, resolveNodesCb(args[1], env))) return .{ .value = .{ .void = {} } };
    const func_node = getFuncNode(args[1], env) orelse {
        return .{ .value = .{ .integer = -1 } };
    };
    const callback_fn: Types.Value = if (args[1] == .string) .{ .function = @ptrCast(func_node) } else args[1];



    const this_arg: Types.Value = if (args.len >= 3) args[2] else .{ .void = {} };

    const captured_len = source.elements.items.len;
    var idx_counter: usize = 0;
    while (idx_counter < captured_len) : (idx_counter += 1) {
        const i = idx_counter;
        const raw_element = ocIndex(args[0], .{ .integer = @intCast(i) }, env) catch return .{ .value = .{ .void = {} } };
        const element: Types.Value = raw_element;
        const cb_element: Types.Value = if (element == .hole) Types.Value{ .void = {} } else element;
        var cb_args = [_]Types.Value{ cb_element, .{ .integer = @intCast(i) }, args[0] };
        const result = callFunctionValue(callback_fn, &cb_args, env, this_arg) catch {
            if (!env.throw_hit) {
                _ = throwError(env, "TypeError", .{ .string = "callback is not callable" });
            }
            return .{ .value = .{ .integer = -1 } };
        };

        if (truthy(result)) return .{ .value = .{ .integer = @intCast(i) } };
    }

    return .{ .value = .{ .integer = -1 } };
}

fn truthy(v: Types.Value) bool {
    return switch (v) {
        .boolean => |b| b,
        .float => |f| f != 0.0,
        .integer => |i| i != 0,
        .big_int => |b| !b.eqlZero(),
        .string => |s| s.len > 0,
        .void, .null => false,
        else => true,
    };
}

fn createTestFunc(allocator: std.mem.Allocator, param_name: []const u8, limit: i64) !*Ast.Node {
    const body = try allocator.create(Ast.Node);
    body.* = .{ .BinaryExpression = .{
        .left = try allocator.create(Ast.Node),
        .operator = .GreaterThan,
        .right = try allocator.create(Ast.Node),
    } };
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = param_name } };
    body.BinaryExpression.right.* = .{ .IntegerLiteral = .{ .value = limit } };

    const func_node = try allocator.create(Ast.Node);
    func_node.* = .{ .ArrowFunction = .{
        .parameters = try allocator.dupe([]const u8, &.{param_name}),
        .body = body,
    } };
    return func_node;
}

fn destroyTestFunc(allocator: std.mem.Allocator, func_node: *Ast.Node) void {
    const params = func_node.ArrowFunction.parameters;
    allocator.free(params);
    const body = func_node.ArrowFunction.body;
    allocator.destroy(body.BinaryExpression.left);
    allocator.destroy(body.BinaryExpression.right);
    allocator.destroy(body);
    allocator.destroy(func_node);
}

const testing = std.testing;

test "findIndex returns index of first matching element" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 5 });
    try array.elements.append(allocator, .{ .integer = 12 });
    try array.elements.append(allocator, .{ .integer = 8 });
    try array.elements.append(allocator, .{ .integer = 130 });
    try array.elements.append(allocator, .{ .integer = 44 });

    const func_node = try createTestFunc(allocator, "x", 10);
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("isBig", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "isBig" } };
    const result = FindIndex(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 1), result.value.integer);
}

test "findIndex returns -1 when none match" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });

    const func_node = try createTestFunc(allocator, "x", 100);
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("isBig", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "isBig" } };
    const result = FindIndex(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "findIndex returns -1 for empty array" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "anything" } };
    const result = FindIndex(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "findIndex no args returns -1" {
    const result = FindIndex(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "findIndex non-array returns -1" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .string = "fn" } };
    const result = FindIndex(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, -1), result.value.integer);
}

test "findIndex passes index to callback" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 10 });
    try array.elements.append(allocator, .{ .integer = 20 });
    try array.elements.append(allocator, .{ .integer = 30 });

    const body = try allocator.create(Ast.Node);
    body.* = .{ .BinaryExpression = .{
        .left = try allocator.create(Ast.Node),
        .operator = .Equal,
        .right = try allocator.create(Ast.Node),
    } };
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = "i" } };
    body.BinaryExpression.right.* = .{ .IntegerLiteral = .{ .value = 2 } };

    const func_node = try allocator.create(Ast.Node);
    func_node.* = .{ .ArrowFunction = .{
        .parameters = try allocator.dupe([]const u8, &.{ "x", "i" }),
        .body = body,
    } };
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("indexEq2", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "indexEq2" } };
    const result = FindIndex(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 2), result.value.integer);
}

test "findIndex with inline function" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 5 });
    try array.elements.append(allocator, .{ .integer = 12 });
    try array.elements.append(allocator, .{ .integer = 8 });
    try array.elements.append(allocator, .{ .integer = 130 });
    try array.elements.append(allocator, .{ .integer = 44 });

    const func_node = try createTestFunc(allocator, "x", 10);
    defer destroyTestFunc(allocator, func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .function = @ptrCast(func_node) } };
    const result = FindIndex(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 1), result.value.integer);
}
