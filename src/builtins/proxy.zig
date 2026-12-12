const std = @import("std");
const Types = @import("../types/types.zig");

const throwError = @import("error.zig").throwError;

pub const TYPE_KEY = "@@type";
pub const TARGET_KEY = "@@proxy_target";
pub const HANDLER_KEY = "@@proxy_handler";

const PROXY_METHODS = [_]Types.BuiltinMethod{};

/// `Proxy.revocable(target, handler)` — creates a proxy plus a `revoke`
/// function that permanently disables it (every trap then throws).
pub fn ProxyRevocable(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    if (args.len < 2 or !isObjectLike(args[0]) or !isObjectLike(args[1])) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot create proxy with a non-object as target or handler" });
        return fail;
    }
    const created = ProxyConstructor(args, env);
    if (created != .value or created.value == .void) return fail;
    const proxy = created.value;

    const revoke_obj = Types.ObjectValue.init(env.allocator) catch return fail;
    errdefer revoke_obj.deinit();
    env.objects.append(env.allocator, revoke_obj) catch {
        revoke_obj.deinit();
        return fail;
    };
    revoke_obj.slotSet("@@native", .{ .string = "ProxyRevoke" }) catch {};
    revoke_obj.slotSet("@@callable", .{ .boolean = true }) catch {};
    revoke_obj.slotSet("@@proxy", proxy) catch {};
    revoke_obj.properties.put("name", .{ .string = "revoke" }) catch return fail;
    revoke_obj.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true }) catch return fail;
    revoke_obj.properties.put("length", .{ .integer = 0 }) catch return fail;
    revoke_obj.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true }) catch return fail;

    const result = Types.ObjectValue.init(env.allocator) catch return fail;
    errdefer result.deinit();
    env.objects.append(env.allocator, result) catch {
        result.deinit();
        return fail;
    };
    result.properties.put("proxy", proxy) catch {};
    result.properties.put("revoke", .{ .js_object = revoke_obj }) catch {};
    result.setDescriptor("proxy", .{ .writable = true, .enumerable = true, .configurable = true }) catch {};
    result.setDescriptor("revoke", .{ .writable = true, .enumerable = true, .configurable = true }) catch {};
    return .{ .value = .{ .js_object = result } };
}

/// True when `value` is a proxy whose `revoke()` has run.
pub fn isRevokedProxy(value: Types.Value) bool {
    if (!isProxy(value)) return false;
    const flag = value.js_object.slotGet("@@revoked") orelse return false;
    return flag == .boolean and flag.boolean;
}

/// Disable a proxy created by `Proxy.revocable` (idempotent).
pub fn revokeProxy(proxy: Types.Value) void {
    if (!isProxy(proxy)) return;
    proxy.js_object.slotSet("@@revoked", .{ .boolean = true }) catch {};
    proxy.js_object.slotSet(TARGET_KEY, .{ .null = {} }) catch {};
    proxy.js_object.slotSet(HANDLER_KEY, .{ .null = {} }) catch {};
}

pub const PROXY_OBJECT = Types.BuiltinObjectImpl{
    .name = "Proxy",
    .methods = &PROXY_METHODS,
    .statics = &.{
        .{ .name = "revocable", .func = ProxyRevocable, .length = 2 },
    },
    .properties = &.{
        .{ .name = "name", .value = Types.Value{ .string = "Proxy" } },
    },
};

/// Returns true when `value` is a Proxy wrapper created by `new Proxy(...)`.
pub fn isProxy(value: Types.Value) bool {
    if (value != .js_object) return false;
    const tag = value.js_object.slotGet(TYPE_KEY) orelse return false;
    return tag == .string and std.mem.eql(u8, tag.string, "Proxy");
}

/// Returns the wrapped target of a proxy, if `value` is a proxy.
pub fn getTarget(value: Types.Value) ?Types.Value {
    if (!isProxy(value)) return null;
    return value.js_object.slotGet(TARGET_KEY);
}

/// Returns the handler object of a proxy, if `value` is a proxy.
pub fn getHandler(value: Types.Value) ?Types.Value {
    if (!isProxy(value)) return null;
    return value.js_object.slotGet(HANDLER_KEY);
}

fn isObjectLike(value: Types.Value) bool {
    return switch (value) {
        .js_object, .array, .object, .regexp, .function, .closure, .generator => true,
        else => false,
    };
}

fn isCallableTarget(value: Types.Value) bool {
    return switch (value) {
        .function, .closure, .generator => true,
        .js_object => value.js_object.slotGet("@@callable") != null or
            value.js_object.slotGet("@@class") != null or
            value.js_object.slotGet("@@bound_this") != null,
        else => false,
    };
}

/// `new Proxy(target, handler)`.
///
/// The proxy is represented as a regular `.js_object` carrying internal
/// `@@proxy_target` and `@@proxy_handler` properties. Keeping it as a normal
/// object avoids adding a new `Value` variant and keeps every existing switch
/// exhaustive.
pub fn ProxyConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot create proxy with a non-object as target or handler" });
        return .{ .value = .{ .void = {} } };
    }

    const target = args[0];
    const handler = args[1];
    if (!isObjectLike(target) or !isObjectLike(handler)) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot create proxy with a non-object as target or handler" });
        return .{ .value = .{ .void = {} } };
    }

    const alloc = env.allocator;
    const obj = Types.ObjectValue.init(alloc) catch return .{ .value = .{ .void = {} } };

    obj.slotSet(TYPE_KEY, .{ .string = "Proxy" }) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    obj.slotSet(TARGET_KEY, target) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    obj.slotSet(HANDLER_KEY, handler) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    if (isCallableTarget(target)) {
        obj.slotSet("@@callable", .{ .boolean = true }) catch {
            obj.deinit();
            return .{ .value = .{ .void = {} } };
        };
    }

    env.objects.append(alloc, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .js_object = obj } };
}

test "Proxy constructor stores target and handler" {
    const allocator = std.testing.allocator;
    var env = try @import("../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    const target = try Types.ObjectValue.init(allocator);
    defer target.deinit();
    const handler = try Types.ObjectValue.init(allocator);
    defer handler.deinit();

    var args = [_]Types.Value{ .{ .js_object = target }, .{ .js_object = handler } };
    const result = ProxyConstructor(args[0..], &env);
    try std.testing.expect(result == .value);
    try std.testing.expect(isProxy(result.value));
    try std.testing.expect(getTarget(result.value).?.js_object == target);
    try std.testing.expect(getHandler(result.value).?.js_object == handler);
}

test "Proxy constructor rejects primitive targets" {
    const allocator = std.testing.allocator;
    var env = try @import("../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    const handler = try Types.ObjectValue.init(allocator);
    defer handler.deinit();

    var args = [_]Types.Value{ .{ .integer = 1 }, .{ .js_object = handler } };
    _ = ProxyConstructor(args[0..], &env);
    try std.testing.expect(env.throw_hit);
}

test "Proxy constructor marks callable targets" {
    const allocator = std.testing.allocator;
    var env = try @import("../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    const target = try Types.ObjectValue.init(allocator);
    defer target.deinit();
    try target.slotSet("@@class", .{ .boolean = true });
    const handler = try Types.ObjectValue.init(allocator);
    defer handler.deinit();

    var args = [_]Types.Value{ .{ .js_object = target }, .{ .js_object = handler } };
    const result = ProxyConstructor(args[0..], &env);
    try std.testing.expect(isProxy(result.value));
    try std.testing.expect(result.value.js_object.slotGet("@@callable") != null);
}
