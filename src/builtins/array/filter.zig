const std = @import("std");
const testing = std.testing;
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

pub fn Filter(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    if (args[0] != .array) return .{ .value = .{ .void = {} } };

    const source = args[0].array;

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
        const element = ocIndex(args[0], .{ .integer = @intCast(i) }, env) catch return .{ .value = .{ .void = {} } };
        if (!callbackThrow.hasIndexPresent(args[0], i)) continue;
        if (element == .hole) continue;
        var cb_args = [_]Types.Value{ element, .{ .integer = @intCast(i) }, args[0] };
        const ret = callFunctionValue(callback_fn, &cb_args, env, this_arg) catch {
            if (!env.throw_hit) {
                _ = throwError(env, "TypeError", .{ .string = "callback is not callable" });
            }
            return .{ .value = .{ .void = {} } };
        };

        if (truthy(ret)) {
            result.elements.appendAssumeCapacity(element);
        }
    }

    return .{ .value = .{ .array = result } };
}

fn truthy(v: Types.Value) bool {
    return switch (v) {
        .boolean => |b| b,
        .float => |f| f != 0.0,
        .integer => |i| i != 0,
        .string => |s| s.len > 0,
        .void, .null => false,
        else => true,
    };
}

fn createTestFilterFunc(allocator: std.mem.Allocator, param_name: []const u8, limit: i64) !*Ast.Node {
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

test "filter returns elements that pass test" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 10 });
    try array.elements.append(allocator, .{ .integer = 20 });
    try array.elements.append(allocator, .{ .integer = 30 });
    try array.elements.append(allocator, .{ .integer = 5 });

    const func_node = try createTestFilterFunc(allocator, "x", 9);
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("isBig", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "isBig" } };
    const result = Filter(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    const filtered = result.value.array;
    try testing.expect(filtered.elements.items.len == 3);
    try testing.expect(filtered.elements.items[0].integer == 10);
    try testing.expect(filtered.elements.items[1].integer == 20);
    try testing.expect(filtered.elements.items[2].integer == 30);
}

test "filter returns empty when none pass" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });

    const func_node = try createTestFilterFunc(allocator, "x", 100);
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("isBig", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "isBig" } };
    const result = Filter(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items.len == 0);
}

test "filter no args returns void" {
    const result = Filter(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "filter non-array returns void" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .string = "fn" } };
    const result = Filter(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "filter with index arg passes index" {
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
        .operator = .GreaterThan,
        .right = try allocator.create(Ast.Node),
    } };
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = "i" } };
    body.BinaryExpression.right.* = .{ .IntegerLiteral = .{ .value = 0 } };

    const func_node = try allocator.create(Ast.Node);
    func_node.* = .{ .ArrowFunction = .{
        .parameters = try allocator.dupe([]const u8, &.{ "x", "i" }),
        .body = body,
    } };
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("indexGt0", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "indexGt0" } };
    const result = Filter(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expect(result.value.array.elements.items.len == 2);
    try testing.expect(result.value.array.elements.items[0].integer == 20);
    try testing.expect(result.value.array.elements.items[1].integer == 30);
}
