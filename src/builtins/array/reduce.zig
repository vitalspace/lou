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


/// True when index `i` is present on the (possibly mutated) array:
/// dense element (non-hole, within current length) or an extras entry
/// (data or accessor). Errors from accessor reads propagate via ocIndex.
fn hasIndexPresent(env: *Types.Environment, arr: Types.Value, i: usize) bool {
    _ = env;
    if (arr == .array) {
        const a = arr.array;
        if (a.extras) |extras| {
            var buf: [32]u8 = undefined;
            const k = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return false;
            if (extras.properties.contains(k)) return true;
        }
        if (i < a.elements.items.len) return a.elements.items[i] != .hole;
        return false;
    }
    return false;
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

pub fn Reduce(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    if (args[0] != .array) return .{ .value = .{ .void = {} } };

    const source = args[0].array;

    const has_initial = args.len > 2;

    if (source.elements.items.len == 0) {
        if (has_initial) return .{ .value = args[2] };
        _ = throwError(env, "TypeError", .{ .string = "Reduce of empty array with no initial value" });
        return .{ .value = .{ .void = {} } };
    }

    if (args[1] != .string and !callbackThrow.requireCallable(env, resolveNodesCb(args[1], env))) return .{ .value = .{ .void = {} } };
    const func_node = getFuncNode(args[1], env) orelse {
        return .{ .value = .{ .void = {} } };
    };
    const callback_fn: Types.Value = if (args[1] == .string) .{ .function = @ptrCast(func_node) } else args[1];



    var accumulator: Types.Value = undefined;
    var start_index: usize = 0;

    if (has_initial) {
        accumulator = args[2];
    } else {
        // Find first non-hole element (reading through getters)
        start_index = 0;
        var found = false;
        var scan: usize = 0;
        while (scan < source.elements.items.len) : (scan += 1) {
            if (!hasIndexPresent(env, args[0], scan)) continue;
            const elem = ocIndex(args[0], .{ .integer = @intCast(scan) }, env) catch return .{ .value = .{ .void = {} } };
            if (elem != .hole) {
                accumulator = elem;
                start_index = scan + 1;
                found = true;
                break;
            }
        }
        if (!found) {
            _ = throwError(env, "TypeError", .{ .string = "Reduce of empty array with no initial value" });
            return .{ .value = .{ .void = {} } };
        }
    }

    const captured_len = source.elements.items.len;
    var i: usize = start_index;
    while (i < captured_len) : (i += 1) {
        if (!hasIndexPresent(env, args[0], i)) continue;
        const element = ocIndex(args[0], .{ .integer = @intCast(i) }, env) catch return .{ .value = .{ .void = {} } };
        if (element == .hole) continue;
        var cb_args = [_]Types.Value{ accumulator, element, .{ .integer = @intCast(i) }, args[0] };
        accumulator = callFunctionValue(callback_fn, &cb_args, env, .{ .void = {} }) catch {
            if (!env.throw_hit) {
                _ = throwError(env, "TypeError", .{ .string = "callback is not callable" });
            }
            return .{ .value = .{ .void = {} } };
        };
    }

    return .{ .value = accumulator };
}

fn createTestReduceFunc(allocator: std.mem.Allocator, param1: []const u8, param2: []const u8) !*Ast.Node {
    const body = try allocator.create(Ast.Node);
    body.* = .{ .BinaryExpression = .{
        .left = try allocator.create(Ast.Node),
        .operator = .Plus,
        .right = try allocator.create(Ast.Node),
    } };
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = param1 } };
    body.BinaryExpression.right.* = .{ .Identifier = .{ .name = param2 } };

    const func_node = try allocator.create(Ast.Node);
    func_node.* = .{ .ArrowFunction = .{
        .parameters = try allocator.dupe([]const u8, &.{ param1, param2 }),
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

test "reduce with initialValue sums elements" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });
    try array.elements.append(allocator, .{ .integer = 4 });

    const func_node = try createTestReduceFunc(allocator, "acc", "v");
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("sum", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "sum" }, .{ .integer = 0 } };
    const result = Reduce(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 10), result.value.integer);
}

test "reduce without initialValue sums elements" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    const func_node = try createTestReduceFunc(allocator, "acc", "v");
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("sum", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "sum" } };
    const result = Reduce(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 6), result.value.integer);
}

test "reduce empty array with initialValue returns initialValue" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "anything" }, .{ .integer = 42 } };
    const result = Reduce(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 42), result.value.integer);
}

test "reduce empty array without initialValue returns void" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "anything" } };
    const result = Reduce(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "reduce no args returns void" {
    const result = Reduce(&[_]Types.Value{}, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "reduce non-array returns void" {
    var args = [_]Types.Value{ .{ .integer = 42 }, .{ .string = "fn" } };
    const result = Reduce(&args, undefined);
    try testing.expect(result == .value);
    try testing.expect(result.value == .void);
}

test "reduce with index parameter" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 1 });
    try array.elements.append(allocator, .{ .integer = 2 });
    try array.elements.append(allocator, .{ .integer = 3 });

    const body = try allocator.create(Ast.Node);
    body.* = .{ .BinaryExpression = .{
        .left = try allocator.create(Ast.Node),
        .operator = .Plus,
        .right = try allocator.create(Ast.Node),
    } };
    body.BinaryExpression.left.* = .{ .Identifier = .{ .name = "acc" } };
    body.BinaryExpression.right.* = .{ .Identifier = .{ .name = "i" } };

    const func_node = try allocator.create(Ast.Node);
    func_node.* = .{ .ArrowFunction = .{
        .parameters = try allocator.dupe([]const u8, &.{ "acc", "v", "i" }),
        .body = body,
    } };
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("f", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "f" }, .{ .integer = 0 } };
    const result = Reduce(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    // acc starts 0, then acc + i for each: 0+0=0, 0+1=1, 1+2=3
    try testing.expectEqual(@as(i64, 3), result.value.integer);
}

test "reduce single element without initialValue returns that element" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const array = try Ast.ArrayObject.init(allocator);
    defer array.deinit();
    try array.elements.append(allocator, .{ .integer = 99 });

    const func_node = try createTestReduceFunc(allocator, "a", "b");
    defer destroyTestFunc(allocator, func_node);
    try env.setFunction("f", func_node);

    var args = [_]Types.Value{ .{ .array = array }, .{ .string = "f" } };
    const result = Reduce(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .integer);
    try testing.expectEqual(@as(i64, 99), result.value.integer);
}

// reduce y reduceRight NO tienen thisArg en el estándar ECMAScript
// El segundo parámetro es initialValue, no thisArg
// Ver: https://tc39.es/ecma262/#sec-array.prototype.reduce
