const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");

/// Create a plain object linked to Object.prototype.
fn newPlainObject(env: *Types.Environment) !Types.Value {
    const obj = try Ast.ObjectValue.initWithProto(env.allocator, env.objectPrototype());
    errdefer obj.deinit();
    try env.objects.append(env.allocator, obj);
    return .{ .js_object = obj };
}

/// Box a primitive into an object wrapper. The wrapper carries the primitive
/// in `@@primitive` so ToPrimitive and the `valueOf`/`toString` methods can
/// recover it, and it inherits from the matching builtin prototype.
fn boxPrimitive(env: *Types.Environment, value: Types.Value, tag: []const u8) !Types.Value {
    const proto = env.getBuiltinPrototype(tag) orelse env.objectPrototype();
    const obj = try Ast.ObjectValue.initWithProto(env.allocator, proto);
    errdefer obj.deinit();
    const owned_tag = try env.allocator.dupe(u8, tag);
    errdefer env.allocator.free(owned_tag);
    try env.owned_strings.append(env.allocator, owned_tag);
    try obj.properties.put("@@type", .{ .string = owned_tag });
    try obj.properties.put("@@primitive", value);
    try env.objects.append(env.allocator, obj);
    return .{ .js_object = obj };
}

/// `Object(value)` / `new Object(value)`: return objects unchanged and box
/// primitive values. With no argument (or null/undefined) create a fresh
/// plain object.
pub fn ObjectConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] == .void or args[0] == .null) {
        return .{ .value = newPlainObject(env) catch .{ .void = {} } };
    }
    return switch (args[0]) {
        .js_object, .array, .object, .function, .closure, .generator, .iterator, .array_iterator, .regexp => .{ .value = args[0] },
        .boolean => .{ .value = boxPrimitive(env, args[0], "Boolean") catch .{ .void = {} } },
        .integer, .float => .{ .value = boxPrimitive(env, args[0], "Number") catch .{ .void = {} } },
        .string => .{ .value = boxPrimitive(env, args[0], "String") catch .{ .void = {} } },
        .big_int => .{ .value = boxPrimitive(env, args[0], "BigInt") catch .{ .void = {} } },
        .symbol => .{ .value = boxPrimitive(env, args[0], "Symbol") catch .{ .void = {} } },
        else => .{ .value = args[0] },
    };
}

const testing = std.testing;

test "Object() creates a plain object" {
    const allocator = testing.allocator;
    var env = try @import("../../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    const result = ObjectConstructor(&.{}, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .js_object);
}

test "Object reuses object arguments" {
    const allocator = testing.allocator;
    var env = try @import("../../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    const obj = try Ast.ObjectValue.init(allocator);
    try env.objects.append(allocator, obj);
    const input = Types.Value{ .js_object = obj };
    var args = [_]Types.Value{input};
    const result = ObjectConstructor(&args, &env);
    try testing.expect(result.value.js_object == obj);
}

test "Object boxes BigInt primitives" {
    const allocator = testing.allocator;
    var env = try @import("../../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    const big = try Ast.BigIntValue.fromString(allocator, "2");
    try env.bigints.append(allocator, big);
    var args = [_]Types.Value{.{ .big_int = big }};
    const result = ObjectConstructor(&args, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .js_object);
    const obj = result.value.js_object;
    try testing.expect(obj.properties.get("@@type").?.string.len == 6);
    try testing.expect(obj.properties.get("@@primitive").?.big_int == big);
}