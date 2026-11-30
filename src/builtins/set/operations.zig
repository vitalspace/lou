const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const Environment = @import("../../evaluator.zig").Environment;
const getObjectProperty = @import("../../evaluator.zig").getObjectProperty;
const callFunctionValue = @import("../../evaluator.zig").callFunctionValue;
const throwError = @import("../error.zig").throwError;
const set_utils = @import("set_utils.zig");

const Value = Types.Value;

fn fail(env: *Environment, message: []const u8) Types.BuiltinResult {
    _ = throwError(env, "TypeError", .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn truthy(value: Value) bool {
    return switch (value) {
        .boolean => |b| b,
        .integer => |i| i != 0,
        .float => |f| f != 0 and !std.math.isNan(f),
        .string => |s| s.len > 0,
        .null, .void, .hole => false,
        else => true,
    };
}

fn isCallable(value: Value) bool {
    return switch (value) {
        .function, .closure, .generator => true,
        .js_object => |obj| obj.properties.get("@@callable") != null,
        else => false,
    };
}

fn toSize(value: Value) ?usize {
    return switch (value) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        .float => |f| if (f >= 0 and !std.math.isNan(f)) @intFromFloat(f) else null,
        else => null,
    };
}

const SetLike = struct {
    value: Value,
    size: usize,
    direct: ?*Ast.ArrayObject,
    has: ?Value,
    keys: ?Value,
};

fn getSetLike(env: *Environment, value: Value) ?SetLike {
    var single = [1]Value{value};
    if (set_utils.getSet(single[0..])) |set_value| {
        const values = set_utils.getValues(set_value) orelse return null;
        return .{ .value = value, .size = values.elements.items.len, .direct = values, .has = null, .keys = null };
    }
    if (value != .js_object) return null;
    const size_value = (getObjectProperty(env, value.js_object, "size") catch return null) orelse return null;
    const size = toSize(size_value) orelse return null;
    const has = (getObjectProperty(env, value.js_object, "has") catch return null) orelse return null;
    const keys = (getObjectProperty(env, value.js_object, "keys") catch return null) orelse return null;
    if (!isCallable(has) or !isCallable(keys)) return null;
    return .{ .value = value, .size = size, .direct = null, .has = has, .keys = keys };
}

fn contains(env: *Environment, set_like: SetLike, needle: Value) !bool {
    if (set_like.direct) |values| return set_utils.hasValue(values, needle);
    const has = set_like.has orelse return error.NotSetLike;
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    var args = [1]Value{needle};
    const result = callFunctionValue(has, args[0..], env, set_like.value) catch return error.Thrown;
    if (env.throw_hit) return error.Thrown;
    return truthy(result);
}

fn collectKeys(env: *Environment, set_like: SetLike, out: *std.ArrayList(Value)) !void {
    if (set_like.direct) |values| {
        for (values.elements.items) |value| try out.append(env.allocator, value);
        return;
    }
    const keys = set_like.keys orelse return error.NotSetLike;
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    const iterator_value = callFunctionValue(keys, &.{}, env, set_like.value) catch return error.Thrown;
    if (env.throw_hit) return error.Thrown;

    switch (iterator_value) {
        .iterator => |iterator| {
            while (iterator.index < iterator.source.elements.items.len) {
                const next_value = iterator.next(env.allocator, &env.arrays, &env.objects);
                if (next_value != .js_object) break;
                const done = next_value.js_object.properties.get("done") orelse Value{ .boolean = false };
                if (done == .boolean and done.boolean) break;
                const value = next_value.js_object.properties.get("value") orelse Value{ .void = {} };
                try out.append(env.allocator, value);
            }
        },
        .array => |array| try out.appendSlice(env.allocator, array.elements.items),
        .js_object => |iterator_obj| {
            while (true) {
                const next_fn = (getObjectProperty(env, iterator_obj, "next") catch return error.Thrown) orelse break;
                const next_value = callFunctionValue(next_fn, &.{}, env, iterator_value) catch return error.Thrown;
                if (next_value != .js_object) break;
                const done = next_value.js_object.properties.get("done") orelse Value{ .boolean = false };
                if (done == .boolean and done.boolean) break;
                const value = next_value.js_object.properties.get("value") orelse Value{ .void = {} };
                try out.append(env.allocator, value);
            }
        },
        else => return error.NotIterable,
    }
}

fn createResult(env: *Environment) ?struct { set: Value, values: *Ast.ArrayObject } {
    const set = set_utils.createSet(env) orelse return null;
    const values = set_utils.getValues(set) orelse return null;
    return .{ .set = set, .values = values };
}

fn requireSet(args: []Value) ?Value {
    return set_utils.getSet(args);
}

pub fn Union(args: []Value, env: *Environment) Types.BuiltinResult {
    const receiver = requireSet(args) orelse return fail(env, "Set.prototype.union called on incompatible receiver");
    if (args.len < 2) return fail(env, "Set.prototype.union requires a set-like object");
    const other = getSetLike(env, args[1]) orelse return fail(env, "Set.prototype.union argument is not set-like");
    const result = createResult(env) orelse return .{ .value = .{ .void = {} } };
    const receiver_values = set_utils.getValues(receiver) orelse return .{ .value = .{ .void = {} } };
    for (receiver_values.elements.items) |value| set_utils.appendUnique(env, result.values, value);

    var other_keys = std.ArrayList(Value).empty;
    defer other_keys.deinit(env.allocator);
    collectKeys(env, other, &other_keys) catch return .{ .value = .{ .void = {} } };
    for (other_keys.items) |value| {
        set_utils.appendUnique(env, result.values, value);
    }
    return .{ .value = result.set };
}

pub fn Intersection(args: []Value, env: *Environment) Types.BuiltinResult {
    const receiver = requireSet(args) orelse return fail(env, "Set.prototype.intersection called on incompatible receiver");
    if (args.len < 2) return fail(env, "Set.prototype.intersection requires a set-like object");
    const other = getSetLike(env, args[1]) orelse return fail(env, "Set.prototype.intersection argument is not set-like");
    const result = createResult(env) orelse return .{ .value = .{ .void = {} } };
    const receiver_values = set_utils.getValues(receiver) orelse return .{ .value = .{ .void = {} } };
    for (receiver_values.elements.items) |value| {
        if (contains(env, other, value) catch return .{ .value = .{ .void = {} } }) {
            set_utils.appendUnique(env, result.values, value);
        }
    }
    return .{ .value = result.set };
}

pub fn Difference(args: []Value, env: *Environment) Types.BuiltinResult {
    const receiver = requireSet(args) orelse return fail(env, "Set.prototype.difference called on incompatible receiver");
    if (args.len < 2) return fail(env, "Set.prototype.difference requires a set-like object");
    const other = getSetLike(env, args[1]) orelse return fail(env, "Set.prototype.difference argument is not set-like");
    const result = createResult(env) orelse return .{ .value = .{ .void = {} } };
    const receiver_values = set_utils.getValues(receiver) orelse return .{ .value = .{ .void = {} } };
    for (receiver_values.elements.items) |value| {
        if (!(contains(env, other, value) catch return .{ .value = .{ .void = {} } })) {
            set_utils.appendUnique(env, result.values, value);
        }
    }
    return .{ .value = result.set };
}

pub fn SymmetricDifference(args: []Value, env: *Environment) Types.BuiltinResult {
    const receiver = requireSet(args) orelse return fail(env, "Set.prototype.symmetricDifference called on incompatible receiver");
    if (args.len < 2) return fail(env, "Set.prototype.symmetricDifference requires a set-like object");
    const other = getSetLike(env, args[1]) orelse return fail(env, "Set.prototype.symmetricDifference argument is not set-like");
    const result = createResult(env) orelse return .{ .value = .{ .void = {} } };
    const receiver_values = set_utils.getValues(receiver) orelse return .{ .value = .{ .void = {} } };
    for (receiver_values.elements.items) |value| {
        if (!(contains(env, other, value) catch return .{ .value = .{ .void = {} } })) {
            set_utils.appendUnique(env, result.values, value);
        }
    }
    var other_keys = std.ArrayList(Value).empty;
    defer other_keys.deinit(env.allocator);
    collectKeys(env, other, &other_keys) catch return .{ .value = .{ .void = {} } };
    for (other_keys.items) |value| {
        if (!set_utils.hasValue(receiver_values, value)) set_utils.appendUnique(env, result.values, value);
    }
    return .{ .value = result.set };
}

pub fn IsSubsetOf(args: []Value, env: *Environment) Types.BuiltinResult {
    const receiver = requireSet(args) orelse return fail(env, "Set.prototype.isSubsetOf called on incompatible receiver");
    if (args.len < 2) return fail(env, "Set.prototype.isSubsetOf requires a set-like object");
    const other = getSetLike(env, args[1]) orelse return fail(env, "Set.prototype.isSubsetOf argument is not set-like");
    const receiver_values = set_utils.getValues(receiver) orelse return .{ .value = .{ .boolean = false } };
    if (receiver_values.elements.items.len > other.size) return .{ .value = .{ .boolean = false } };
    for (receiver_values.elements.items) |value| {
        if (!(contains(env, other, value) catch return .{ .value = .{ .void = {} } })) return .{ .value = .{ .boolean = false } };
    }
    return .{ .value = .{ .boolean = true } };
}

pub fn IsSupersetOf(args: []Value, env: *Environment) Types.BuiltinResult {
    const receiver = requireSet(args) orelse return fail(env, "Set.prototype.isSupersetOf called on incompatible receiver");
    if (args.len < 2) return fail(env, "Set.prototype.isSupersetOf requires a set-like object");
    const other = getSetLike(env, args[1]) orelse return fail(env, "Set.prototype.isSupersetOf argument is not set-like");
    const receiver_values = set_utils.getValues(receiver) orelse return .{ .value = .{ .boolean = false } };
    if (receiver_values.elements.items.len < other.size) return .{ .value = .{ .boolean = false } };
    var other_keys = std.ArrayList(Value).empty;
    defer other_keys.deinit(env.allocator);
    collectKeys(env, other, &other_keys) catch return .{ .value = .{ .void = {} } };
    for (other_keys.items) |value| {
        if (!set_utils.hasValue(receiver_values, value)) return .{ .value = .{ .boolean = false } };
    }
    return .{ .value = .{ .boolean = true } };
}

pub fn IsDisjointFrom(args: []Value, env: *Environment) Types.BuiltinResult {
    const receiver = requireSet(args) orelse return fail(env, "Set.prototype.isDisjointFrom called on incompatible receiver");
    if (args.len < 2) return fail(env, "Set.prototype.isDisjointFrom requires a set-like object");
    const other = getSetLike(env, args[1]) orelse return fail(env, "Set.prototype.isDisjointFrom argument is not set-like");
    const receiver_values = set_utils.getValues(receiver) orelse return .{ .value = .{ .boolean = false } };
    if (receiver_values.elements.items.len <= other.size) {
        for (receiver_values.elements.items) |value| {
            if (contains(env, other, value) catch return .{ .value = .{ .void = {} } }) return .{ .value = .{ .boolean = false } };
        }
    } else {
        var other_keys = std.ArrayList(Value).empty;
        defer other_keys.deinit(env.allocator);
        collectKeys(env, other, &other_keys) catch return .{ .value = .{ .void = {} } };
        for (other_keys.items) |value| {
            if (set_utils.hasValue(receiver_values, value)) return .{ .value = .{ .boolean = false } };
        }
    }
    return .{ .value = .{ .boolean = true } };
}

const testing = std.testing;

test "Set composition operations" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const left = set_utils.createSet(&env).?;
    const right = set_utils.createSet(&env).?;
    const left_values = set_utils.getValues(left).?;
    const right_values = set_utils.getValues(right).?;
    for ([_]i64{ 1, 2, 3 }) |n| try left_values.elements.append(allocator, .{ .integer = n });
    for ([_]i64{ 3, 4 }) |n| try right_values.elements.append(allocator, .{ .integer = n });

    var union_args = [_]Value{ left, right };
    const union_set = Union(&union_args, &env);
    try testing.expect(union_set.value == .js_object);
    try testing.expectEqual(@as(usize, 4), set_utils.getValues(union_set.value).?.elements.items.len);

    const intersection = Intersection(&union_args, &env);
    const intersection_values = set_utils.getValues(intersection.value).?;
    try testing.expectEqual(@as(usize, 1), intersection_values.elements.items.len);
    try testing.expectEqual(@as(i64, 3), intersection_values.elements.items[0].integer);

    const difference = Difference(&union_args, &env);
    try testing.expectEqual(@as(usize, 2), set_utils.getValues(difference.value).?.elements.items.len);

    const symmetric = SymmetricDifference(&union_args, &env);
    try testing.expectEqual(@as(usize, 3), set_utils.getValues(symmetric.value).?.elements.items.len);

    try testing.expect(IsSubsetOf(&union_args, &env).value.boolean == false);
    try testing.expect(IsSupersetOf(&union_args, &env).value.boolean == false);
    try testing.expect(IsDisjointFrom(&union_args, &env).value.boolean == false);
}

test "Set SameValueZero treats NaN and object identity" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const left = set_utils.createSet(&env).?;
    const values = set_utils.getValues(left).?;
    try values.elements.append(allocator, .{ .float = std.math.nan(f64) });
    try testing.expect(set_utils.hasValue(values, .{ .float = std.math.nan(f64) }));

    const obj = try Ast.ObjectValue.init(allocator);
    defer obj.deinit();
    try values.elements.append(allocator, .{ .js_object = obj });
    try testing.expect(set_utils.hasValue(values, .{ .js_object = obj }));
}
