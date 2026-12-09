const std = @import("std");
const Types = @import("../types/types.zig");
const throwError = @import("error.zig").throwError;
const callFunctionValue = @import("../evaluator.zig").callFunctionValue;

const Value = Types.Value;
const ObjectValue = Types.ObjectValue;
const Environment = Types.Environment;

fn owned(env: *Environment, text: []const u8) []const u8 {
    const copy = env.allocator.dupe(u8, text) catch return text;
    env.owned_strings.append(env.allocator, copy) catch {};
    return copy;
}

fn newObject(env: *Environment, tag: []const u8) ?*ObjectValue {
    const obj = ObjectValue.init(env.allocator) catch return null;
    obj.prototype = env.getBuiltinPrototype(tag);
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return null;
    };
    obj.properties.put("@@type", .{ .string = tag }) catch {};
    return obj;
}

fn newSignal(env: *Environment, aborted: bool, reason: Value) ?*ObjectValue {
    const signal = newObject(env, "AbortSignal") orelse return null;
    signal.properties.put("aborted", .{ .boolean = aborted }) catch {};
    signal.properties.put("reason", reason) catch {};
    signal.properties.put("onabort", .{ .null = {} }) catch {};
    const listeners = Types.ArrayObject.init(env.allocator) catch return signal;
    env.arrays.append(env.allocator, listeners) catch {};
    signal.properties.put("@@listeners", .{ .array = listeners }) catch {};
    for ([_][]const u8{ "throwIfAborted", "addEventListener", "removeEventListener" }) |name| {
        const stub = @import("../evaluator.zig").createBuiltinInstanceMethodStub(env, "AbortSignal", name) catch continue;
        signal.properties.put(name, stub) catch {};
    }
    return signal;
}

pub fn AbortControllerConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = args;
    const controller = newObject(env, "AbortController") orelse return .{ .value = .{ .void = {} } };
    const signal = newSignal(env, false, .{ .void = {} }) orelse return .{ .value = .{ .js_object = controller } };
    controller.properties.put("signal", .{ .js_object = signal }) catch {};
    return .{ .value = .{ .js_object = controller } };
}

fn signalOf(value: Value) ?*ObjectValue {
    if (value != .js_object) return null;
    if (value.js_object.properties.get("signal")) |signal| {
        if (signal == .js_object) return signal.js_object;
    }
    const tag = value.js_object.properties.get("@@type") orelse return null;
    if (tag == .string and std.mem.eql(u8, tag.string, "AbortSignal")) return value.js_object;
    return null;
}

fn abortSignal(env: *Environment, signal: *ObjectValue, reason: Value) void {
    const already = signal.properties.get("aborted");
    if (already != null and already.? == .boolean and already.?.boolean) return;
    signal.properties.put("aborted", .{ .boolean = true }) catch {};
    signal.properties.put("reason", reason) catch {};
    const event = newObject(env, "Event") orelse return;
    event.properties.put("type", .{ .string = "abort" }) catch {};
    event.properties.put("target", .{ .js_object = signal }) catch {};
    if (signal.properties.get("onabort")) |handler| {
        if (handler == .function or handler == .closure or handler == .js_object) {
            var cb_args = [_]Value{.{ .js_object = event }};
            _ = callFunctionValue(handler, &cb_args, env, .{ .js_object = signal }) catch {};
        }
    }
    if (signal.properties.get("@@listeners")) |listeners| {
        if (listeners == .array) for (listeners.array.elements.items) |handler| {
            if (handler == .function or handler == .closure or handler == .js_object) {
                var cb_args = [_]Value{.{ .js_object = event }};
                _ = callFunctionValue(handler, &cb_args, env, .{ .js_object = signal }) catch {};
            }
        };
    }
}

pub fn AbortControllerAbort(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    const signal = signalOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    var reason: Value = .{ .void = {} };
    if (args.len > 1) {
        reason = args[1];
    } else {
        const err = newObject(env, "Error") orelse return .{ .value = .{ .void = {} } };
        err.properties.put("name", .{ .string = "AbortError" }) catch {};
        err.properties.put("message", .{ .string = "This operation was aborted" }) catch {};
        reason = .{ .js_object = err };
    }
    abortSignal(env, signal, reason);
    return .{ .value = .{ .void = {} } };
}

pub fn AbortSignalConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = args;
    const signal = newSignal(env, false, .{ .void = {} }) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = signal } };
}

pub fn AbortSignalAbortStatic(args: []Value, env: *Environment) Types.BuiltinResult {
    const reason: Value = if (args.len > 0) args[0] else .{ .void = {} };
    const signal = newSignal(env, true, reason) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = signal } };
}

pub fn AbortSignalThrowIfAborted(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const aborted = args[0].js_object.properties.get("aborted");
    if (aborted != null and aborted.? == .boolean and aborted.?.boolean) {
        const reason = args[0].js_object.properties.get("reason") orelse Value{ .void = {} };
        env.throw_hit = true;
        env.throw_value = reason;
        return .{ .value = .{ .void = {} } };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn AbortSignalAddEventListener(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const listeners_val = args[0].js_object.properties.get("@@listeners") orelse return .{ .value = .{ .void = {} } };
    if (listeners_val != .array) return .{ .value = .{ .void = {} } };
    listeners_val.array.elements.append(env.allocator, args[1]) catch {};
    return .{ .value = .{ .void = {} } };
}

pub fn AbortSignalRemoveEventListener(args: []Value, _: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const listeners_val = args[0].js_object.properties.get("@@listeners") orelse return .{ .value = .{ .void = {} } };
    if (listeners_val != .array) return .{ .value = .{ .void = {} } };
    var i: usize = 0;
    while (i < listeners_val.array.elements.items.len) {
        const item = listeners_val.array.elements.items[i];
        const same = switch (item) {
            .function => |f| args[1] == .function and args[1].function == f,
            .closure => |c| args[1] == .closure and args[1].closure == c,
            else => false,
        };
        if (same) _ = listeners_val.array.elements.orderedRemove(i) else i += 1;
    }
    return .{ .value = .{ .void = {} } };
}

pub const ABORTCONTROLLER_METHODS = [_]Types.BuiltinMethod{ .{ .name = "abort", .func = AbortControllerAbort } };
pub const ABORTCONTROLLER_OBJECT = Types.BuiltinObjectImpl{ .name = "AbortController", .methods = &ABORTCONTROLLER_METHODS };

pub const ABORTSIGNAL_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "throwIfAborted", .func = AbortSignalThrowIfAborted },
    .{ .name = "addEventListener", .func = AbortSignalAddEventListener },
    .{ .name = "removeEventListener", .func = AbortSignalRemoveEventListener },
};
pub const ABORTSIGNAL_STATICS = [_]Types.BuiltinMethod{ .{ .name = "abort", .func = AbortSignalAbortStatic } };
pub const ABORTSIGNAL_OBJECT = Types.BuiltinObjectImpl{ .name = "AbortSignal", .methods = &ABORTSIGNAL_METHODS, .statics = &ABORTSIGNAL_STATICS };
