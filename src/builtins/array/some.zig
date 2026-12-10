const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const callbackThrow = @import("../callbacks.zig");
const Environment = @import("../../evaluator.zig").Environment;
const evaluate = @import("../../evaluator.zig").evaluate;
const callFunctionValue = @import("../../evaluator.zig").callFunctionValue;
const ocIndex = @import("../../evaluator.zig").ocIndex;
const throwError = @import("../error.zig").throwError;
const arrayLike = @import("array_like.zig");

fn getFuncNode(arg: Types.Value, env: *Types.Environment) ?*Ast.Node {
    return switch (arg) {
        .string => |s| env.getFunction(s),
        .function => |f| @as(*Ast.Node, @ptrCast(@alignCast(f))),
        .closure => |cl| @as(*Ast.Node, @ptrCast(@alignCast(cl.func_node))),
        else => null,
    };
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

/// Resolve a callback argument (string name -> function value, else as-is)
/// for the IsCallable gate that runs before getFuncNode resolution.
fn resolveNodesCb(arg: Types.Value, env: *Types.Environment) Types.Value {
    if (arg == .string) {
        if (getFuncNode(arg, env)) |node| return .{ .function = @ptrCast(node) };
        return arg;
    }
    return arg;
}

pub fn Some(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .boolean = false } };
    if (args[0] != .array) {
        if (args[0] != .js_object and args[0] != .string) return .{ .value = .{ .void = {} } };
        const sparse_idxs = arrayLike.presentIndices(env, args[0]) orelse return .{ .value = .{ .void = {} } };
        defer env.allocator.free(sparse_idxs);
        const sparse_fn = getFuncNode(args[1], env) orelse return .{ .value = .{ .void = {} } };
        const sparse_cb: Types.Value = if (args[1] == .string) .{ .function = @ptrCast(sparse_fn) } else args[1];
        const sparse_this: Types.Value = if (args.len >= 3) args[2] else .{ .void = {} };
        for (sparse_idxs) |idx| {
            const element = arrayLike.getAtPresent(env, args[0], idx);
            if (element == .hole) continue;
            var cb_args = [_]Types.Value{ element, .{ .integer = @intCast(idx) }, args[0] };
            const result = callFunctionValue(sparse_cb, &cb_args, env, sparse_this) catch {
                if (!env.throw_hit) {
                    _ = throwError(env, "TypeError", .{ .string = "callback is not callable" });
                }
                return .{ .value = .{ .void = {} } };
            };
            if (truthy(result)) return .{ .value = .{ .boolean = true } };
        }
        return .{ .value = .{ .boolean = false } };
    }

    const source = args[0].array;

    if (source.elements.items.len == 0) return .{ .value = .{ .boolean = false } };

    if (args[1] != .string and !callbackThrow.requireCallable(env, resolveNodesCb(args[1], env))) return .{ .value = .{ .void = {} } };
    const func_node = getFuncNode(args[1], env) orelse {
        return .{ .value = .{ .void = {} } };
    };
    const callback_fn: Types.Value = if (args[1] == .string) .{ .function = @ptrCast(func_node) } else args[1];



    const this_arg: Types.Value = if (args.len >= 3) args[2] else .{ .void = {} };

    const captured_len = source.elements.items.len;
    var idx_counter: usize = 0;
    while (idx_counter < captured_len) : (idx_counter += 1) {
        const i = idx_counter;
        const element = ocIndex(args[0], .{ .integer = @intCast(i) }, env) catch return .{ .value = .{ .void = {} } };
        if (!callbackThrow.hasIndexPresent(args[0], i)) continue;
        if (element == .hole) continue;
        var cb_args = [_]Types.Value{ element, .{ .integer = @intCast(i) }, args[0] };
        const result = callFunctionValue(callback_fn, &cb_args, env, this_arg) catch {
            if (!env.throw_hit) {
                _ = throwError(env, "TypeError", .{ .string = "callback is not callable" });
            }
            return .{ .value = .{ .void = {} } };
        };

        if (truthy(result)) return .{ .value = .{ .boolean = true } };
    }

    return .{ .value = .{ .boolean = false } };
}

fn createTestFunc(allocator: std.mem.Allocator, param_name: []const u8, limit: i64) !*Ast.Node {
    const body = try allocator.create(Ast.Node);
    body.* = .{ .BinaryExpression = .{
        .left = try allocator.create(Ast.Node),
        .operator = .LessThan,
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

test "some returns true when one matches" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });
    try array.elements.append(allocator, .{ .integer = 4 });
    try array.elements.append(allocator, .{ .integer = 5 });

    const func_node = try createTestFunc(allocator, "x", 3);
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("isBelow", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "isBelow" } };
    const result = Some(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .boolean);
    try testing.expect(result.value.boolean);
}

test "some returns false when none match" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 10 });
    try array.elements.append(allocator, .{ .integer = 20 });

    const func_node = try createTestFunc(allocator, "x", 5);
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("isBelow", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "isBelow" } };
    const result = Some(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .boolean);
    try testing.expect(!result.value.boolean);
}

test "some returns false for empty array" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "anything" } };
    const result = Some(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .boolean);
    try testing.expect(!result.value.boolean);
}

test "some no args returns false" {
    const result = Some(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .boolean);
    try testing.expect(!result.value.boolean);
}

test "some non-array returns void" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .string = "fn" } };
    const result = Some(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "some with index check" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });
    try array.elements.append(allocator, .{ .integer = 4 });
    try array.elements.append(allocator, .{ .integer = 5 });

    // checks if index > 2
    const body = try allocator.create(Ast.Node);
    defer allocator.destroy(body);
    body.* = .{ .BinaryExpression = .{
        .left = try allocator.create(Ast.Node),
        .operator = .GreaterThan,
        .right = try allocator.create(Ast.Node),
    } };
    defer allocator.destroy(body.BinaryExpression.left);
    defer allocator.destroy(body.BinaryExpression.right);
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = "i" } };
    body.BinaryExpression.right.* = .{ .IntegerLiteral = .{ .value = 2 } };

    const func_node = try allocator.create(Ast.Node);
    defer allocator.destroy(func_node);
    func_node.* = .{ .ArrowFunction = .{
        .parameters = try allocator.dupe([]const u8, &.{ "x", "i" }),
        .body = body,
    } };
    defer allocator.free(func_node.ArrowFunction.parameters);

    try env.setFunction("idxCheck", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "idxCheck" } };
    const result = Some(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .boolean);
    try testing.expect(result.value.boolean);
}
