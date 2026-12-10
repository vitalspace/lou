const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const species = @import("species.zig");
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

pub fn Map(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    if (args[0] != .array) return .{ .value = .{ .void = {} } };

    const source = args[0].array;

    // Empty array returns empty array immediately
    if (source.elements.items.len == 0) {
        const result = Ast.ArrayObject.init(env.allocator) catch {
            return .{ .value = .{ .void = {} } };
        };
        env.arrays.append(env.allocator, result) catch {
            return .{ .value = .{ .void = {} } };
        };
        return .{ .value = .{ .array = result } };
    }

    if (args[1] != .string and !callbackThrow.requireCallable(env, resolveNodesCb(args[1], env))) return .{ .value = .{ .void = {} } };
    const func_node = getFuncNode(args[1], env) orelse {
        return .{ .value = .{ .void = {} } };
    };
    const callback_fn: Types.Value = if (args[1] == .string) .{ .function = @ptrCast(func_node) } else args[1];


    var result = Ast.ArrayObject.init(env.allocator) catch {
        return .{ .value = .{ .void = {} } };
    };
    species.apply(env, source, result);
    result.elements.ensureTotalCapacity(env.allocator, source.elements.items.len) catch {
        return .{ .value = .{ .void = {} } };
    };
    env.arrays.append(env.allocator, result) catch {
        return .{ .value = .{ .void = {} } };
    };


    const this_arg: Types.Value = if (args.len >= 3) args[2] else .{ .void = {} };

    const captured_len = source.elements.items.len;
    var idx_counter: usize = 0;
    while (idx_counter < captured_len) : (idx_counter += 1) {
        const i = idx_counter;
        if (!callbackThrow.hasIndexPresent(args[0], i)) {
            result.elements.appendAssumeCapacity(.{ .hole = {} });
            continue;
        }
        const element = ocIndex(args[0], .{ .integer = @intCast(i) }, env) catch return .{ .value = .{ .void = {} } };
        if (element == .hole) {
            result.elements.appendAssumeCapacity(.{ .hole = {} });
            continue;
        }
        var cb_args = [_]Types.Value{ element, .{ .integer = @intCast(i) }, args[0] };
        const mapped = callFunctionValue(callback_fn, &cb_args, env, this_arg) catch {
            if (!env.throw_hit) {
                _ = throwError(env, "TypeError", .{ .string = "callback is not callable" });
            }
            return .{ .value = .{ .void = {} } };
        };

        result.elements.appendAssumeCapacity(mapped);
    }

    return .{ .value = .{ .array = result } };
}

fn createTestMapFunc(allocator: std.mem.Allocator, param_name: []const u8) !*Ast.Node {
    const body = try allocator.create(Ast.Node);
    body.* = .{ .BinaryExpression = .{
        .left = try allocator.create(Ast.Node),
        .operator = .Multiply,
        .right = try allocator.create(Ast.Node),
    } };
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = param_name } };
    body.BinaryExpression.right.* = .{ .IntegerLiteral = .{ .value = 2 } };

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

test "map doubles each element" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    const func_node = try createTestMapFunc(allocator, "x");
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("double", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "double" } };
    const result = Map(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    const mapped = result.value.array;
    try testing.expect(mapped.elements.items.len == 3);
    try testing.expectEqual(@as(i64, 2), mapped.elements.items[0].integer);
    try testing.expectEqual(@as(i64, 4), mapped.elements.items[1].integer);
    try testing.expectEqual(@as(i64, 6), mapped.elements.items[2].integer);
}

test "map with index" {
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
        .operator = .Plus,
        .right = try allocator.create(Ast.Node),
    } };
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = "v" } };
    body.BinaryExpression.right.* = .{ .Identifier = .{ .name = "i" } };

    const func_node = try allocator.create(Ast.Node);
    func_node.* = .{ .ArrowFunction = .{
        .parameters = try allocator.dupe([]const u8, &.{ "v", "i" }),
        .body = body,
    } };
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("addIdx", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "addIdx" } };
    const result = Map(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    const mapped = result.value.array;
    try testing.expect(mapped.elements.items.len == 3);
    try testing.expectEqual(@as(i64, 10), mapped.elements.items[0].integer);
    try testing.expectEqual(@as(i64, 21), mapped.elements.items[1].integer);
    try testing.expectEqual(@as(i64, 32), mapped.elements.items[2].integer);
}

test "map empty array returns empty array" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "anything" } };
    const result = Map(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items.len == 0);
}

test "map no args returns void" {
    const result = Map(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "map non-array returns void" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .string = "fn" } };
    const result = Map(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}
