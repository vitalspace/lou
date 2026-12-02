const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = Types.Environment;
const Value = Types.Value;
const evaluator = @import("../evaluator.zig");
const functionMod = @import("function/function.zig");
const errorMod = @import("error.zig");

const METHOD_NAMES = [_][]const u8{
    "constructor",
    "on",
    "addListener",
    "once",
    "off",
    "removeListener",
    "removeAllListeners",
    "emit",
    "listeners",
    "rawListeners",
    "listenerCount",
    "eventNames",
    "setMaxListeners",
    "getMaxListeners",
};

fn isEmitterObject(value: Value) bool {
    if (value != .js_object) return false;
    const marker = value.js_object.properties.get("@@emitter") orelse return false;
    return marker == .boolean and marker.boolean;
}

fn receiver(args: []Value, env: *Environment) ?*Ast.ObjectValue {
    if (args.len == 0 or !isEmitterObject(args[0])) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "Method called on incompatible receiver" });
        return null;
    }
    return args[0].js_object;
}

fn eventName(args: []Value, index: usize, env: *Environment) ?[]const u8 {
    if (args.len <= index or args[index] != .string) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "The event name must be a string" });
        return null;
    }
    return args[index].string;
}

fn makeArray(env: *Environment) ?*Ast.ArrayObject {
    const arr = Ast.ArrayObject.init(env.allocator) catch return null;
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return null;
    };
    return arr;
}

fn eventsMap(emitter: *Ast.ObjectValue) ?*Ast.ObjectValue {
    const raw = emitter.properties.get("_events") orelse return null;
    return if (raw == .js_object) raw.js_object else null;
}

fn listFor(emitter: *Ast.ObjectValue, name: []const u8) ?*Ast.ArrayObject {
    const map = eventsMap(emitter) orelse return null;
    const raw = map.properties.get(name) orelse return null;
    return if (raw == .array) raw.array else null;
}

fn ensureList(env: *Environment, emitter: *Ast.ObjectValue, name: []const u8) ?*Ast.ArrayObject {
    const map = eventsMap(emitter) orelse return null;
    if (map.properties.get(name)) |raw| {
        if (raw == .array) return raw.array;
    }
    const arr = makeArray(env) orelse return null;
    map.properties.put(name, .{ .array = arr }) catch return null;
    return arr;
}

pub fn EventEmitterConstructor(_: []Value, env: *Environment) Types.BuiltinResult {
    const obj = Ast.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    obj.prototype = env.objectPrototype();
    obj.properties.put("@@emitter", .{ .boolean = true }) catch {};
    const map = Ast.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, map) catch {
        map.deinit();
        return .{ .value = .{ .void = {} } };
    };
    map.prototype = env.objectPrototype();
    obj.properties.put("_events", .{ .js_object = map }) catch {};
    obj.properties.put("_maxListeners", .{ .void = {} }) catch {};
    for (METHOD_NAMES) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "EventEmitter", name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    return .{ .value = .{ .js_object = obj } };
}

fn addListenerImpl(args: []Value, env: *Environment, once: bool) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const name = eventName(args, 1, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 3 or !evaluator.isCallableValue(args[2])) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "The listener must be a function" });
        return .{ .value = .{ .void = {} } };
    }
    const arr = ensureList(env, emitter, name) orelse return .{ .value = .{ .void = {} } };
    if (once) {
        const wrapper = functionMod.makeBoundFunction(env, args[2], .{ .js_object = emitter }, &[_]Value{});
        wrapper.properties.put("@@once", .{ .boolean = true }) catch {};
        wrapper.properties.put("@@once_listener", args[2]) catch {};
        wrapper.properties.put("listener", args[2]) catch {};
        arr.elements.append(env.allocator, .{ .js_object = wrapper }) catch {};
    } else {
        arr.elements.append(env.allocator, args[2]) catch {};
    }
    return .{ .value = args[0] };
}

pub fn On(args: []Value, env: *Environment) Types.BuiltinResult {
    return addListenerImpl(args, env, false);
}

pub fn AddListener(args: []Value, env: *Environment) Types.BuiltinResult {
    return addListenerImpl(args, env, false);
}

pub fn Once(args: []Value, env: *Environment) Types.BuiltinResult {
    return addListenerImpl(args, env, true);
}

fn isOnce(listener: Value) bool {
    if (listener != .js_object) return false;
    const marker = listener.js_object.properties.get("@@once") orelse return false;
    return marker == .boolean and marker.boolean;
}

fn originalListener(listener: Value) Value {
    if (listener != .js_object) return listener;
    return listener.js_object.properties.get("@@once_listener") orelse listener;
}

fn removeListenerImpl(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const name = eventName(args, 1, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 3 or !evaluator.isCallableValue(args[2])) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "The listener must be a function" });
        return .{ .value = .{ .void = {} } };
    }
    const arr = listFor(emitter, name) orelse return .{ .value = args[0] };
    var i: usize = 0;
    while (i < arr.elements.items.len) : (i += 1) {
        const candidate = arr.elements.items[i];
        if (std.meta.eql(candidate, args[2]) or std.meta.eql(originalListener(candidate), args[2])) {
            _ = arr.elements.orderedRemove(i);
            break;
        }
    }
    if (arr.elements.items.len == 0) {
        const map = eventsMap(emitter) orelse return .{ .value = args[0] };
        _ = map.properties.remove(name);
    }
    return .{ .value = args[0] };
}

pub fn Off(args: []Value, env: *Environment) Types.BuiltinResult {
    return removeListenerImpl(args, env);
}

pub fn RemoveListener(args: []Value, env: *Environment) Types.BuiltinResult {
    return removeListenerImpl(args, env);
}

pub fn RemoveAllListeners(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const map = eventsMap(emitter) orelse return .{ .value = args[0] };
    if (args.len > 1 and args[1] != .void and args[1] != .null) {
        const name = eventName(args, 1, env) orelse return .{ .value = .{ .void = {} } };
        _ = map.properties.remove(name);
    } else {
        var keys = std.ArrayList([]const u8).empty;
        defer keys.deinit(env.allocator);
        var it = map.properties.iterator();
        while (it.next()) |entry| keys.append(env.allocator, entry.key_ptr.*) catch {};
        for (keys.items) |key| _ = map.properties.remove(key);
    }
    return .{ .value = args[0] };
}

fn throwUnhandledError(env: *Environment, value: ?Value) void {
    const err = value orelse Value{ .void = {} };
    if (err == .js_object) {
        const tag = err.js_object.properties.get("@@type") orelse Value{ .void = {} };
        if (tag == .string and std.mem.eql(u8, tag.string, "Error")) {
            env.throw_hit = true;
            env.throw_value = err;
            return;
        }
    }
    _ = errorMod.throwError(env, "Error", .{ .string = "Unhandled error" });
    if (env.throw_value == .js_object) env.throw_value.js_object.properties.put("err", err) catch {};
}

pub fn Emit(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const name = eventName(args, 1, env) orelse return .{ .value = .{ .void = {} } };
    const arr = listFor(emitter, name);
    if (arr == null or arr.?.elements.items.len == 0) {
        if (std.mem.eql(u8, name, "error")) {
            throwUnhandledError(env, if (args.len > 2) args[2] else null);
        }
        return .{ .value = .{ .boolean = false } };
    }
    const payload: []const Value = if (args.len > 2) args[2..] else &[_]Value{};
    var i: usize = 0;
    while (i < arr.?.elements.items.len) {
        const listener = arr.?.elements.items[i];
        if (isOnce(listener)) {
            _ = arr.?.elements.orderedRemove(i);
        } else {
            i += 1;
        }
        _ = evaluator.callFunctionValue(listener, @constCast(payload), env, .{ .js_object = emitter }) catch {
            return .{ .value = .{ .void = {} } };
        };
        if (env.throw_hit) return .{ .value = .{ .void = {} } };
    }
    if (arr.?.elements.items.len == 0) {
        const map = eventsMap(emitter) orelse return .{ .value = .{ .boolean = true } };
        _ = map.properties.remove(name);
    }
    return .{ .value = .{ .boolean = true } };
}

pub fn Listeners(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const name = eventName(args, 1, env) orelse return .{ .value = .{ .void = {} } };
    const out = makeArray(env) orelse return .{ .value = .{ .void = {} } };
    if (listFor(emitter, name)) |arr| {
        for (arr.elements.items) |listener| out.elements.append(env.allocator, originalListener(listener)) catch {};
    }
    return .{ .value = .{ .array = out } };
}

pub fn RawListeners(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const name = eventName(args, 1, env) orelse return .{ .value = .{ .void = {} } };
    const out = makeArray(env) orelse return .{ .value = .{ .void = {} } };
    if (listFor(emitter, name)) |arr| {
        for (arr.elements.items) |listener| out.elements.append(env.allocator, listener) catch {};
    }
    return .{ .value = .{ .array = out } };
}

pub fn ListenerCount(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const name = eventName(args, 1, env) orelse return .{ .value = .{ .void = {} } };
    const arr = listFor(emitter, name) orelse return .{ .value = .{ .integer = 0 } };
    if (args.len > 2) {
        if (!evaluator.isCallableValue(args[2])) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "The listener must be a function" });
            return .{ .value = .{ .void = {} } };
        }
        var count: i64 = 0;
        for (arr.elements.items) |listener| {
            if (std.meta.eql(originalListener(listener), args[2])) count += 1;
        }
        return .{ .value = .{ .integer = count } };
    }
    return .{ .value = .{ .integer = @intCast(arr.elements.items.len) } };
}

pub fn EventNames(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const map = eventsMap(emitter) orelse return .{ .value = .{ .void = {} } };
    const out = makeArray(env) orelse return .{ .value = .{ .void = {} } };
    var it = map.properties.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* == .array and entry.value_ptr.array.elements.items.len > 0) {
            out.elements.append(env.allocator, .{ .string = entry.key_ptr.* }) catch {};
        }
    }
    return .{ .value = .{ .array = out } };
}

fn numberValue(value: Value) ?i64 {
    return switch (value) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f) and f >= -9.22e18 and f <= 9.22e18) @intFromFloat(f) else null,
        else => null,
    };
}

pub fn SetMaxListeners(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "The \"n\" argument must be of type number" });
        return .{ .value = .{ .void = {} } };
    }
    const count = numberValue(args[1]) orelse {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "The \"n\" argument must be of type number" });
        return .{ .value = .{ .void = {} } };
    };
    if (count < 0) {
        _ = errorMod.throwError(env, "RangeError", .{ .string = "The value of \"n\" is out of range" });
        return .{ .value = .{ .void = {} } };
    }
    emitter.properties.put("_maxListeners", .{ .integer = count }) catch {};
    return .{ .value = args[0] };
}

pub fn GetMaxListeners(args: []Value, env: *Environment) Types.BuiltinResult {
    const emitter = receiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (emitter.properties.get("_maxListeners")) |raw| {
        if (raw == .integer) return .{ .value = raw };
    }
    return .{ .value = .{ .integer = env.root().event_emitter_default_max_listeners } };
}

pub fn isEventEmitterObject(value: Value) bool {
    if (value != .object) return false;
    return @intFromPtr(value.object) == @intFromPtr(&EVENT_EMITTER_OBJECT);
}

pub fn staticProperty(env: *Environment, value: Value, name: []const u8) ?Value {
    if (!isEventEmitterObject(value)) return null;
    if (std.mem.eql(u8, name, "defaultMaxListeners")) return .{ .integer = env.root().event_emitter_default_max_listeners };
    return null;
}

pub fn setStaticProperty(env: *Environment, value: Value, name: []const u8, new_value: Value) bool {
    if (!isEventEmitterObject(value)) return false;
    if (!std.mem.eql(u8, name, "defaultMaxListeners")) return false;
    const count = numberValue(new_value) orelse return true;
    env.root().event_emitter_default_max_listeners = count;
    return true;
}

pub const EVENT_EMITTER_OBJECT = Types.BuiltinObjectImpl{
    .name = "EventEmitter",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "constructor", .func = EventEmitterConstructor },
        .{ .name = "on", .func = On },
        .{ .name = "addListener", .func = AddListener },
        .{ .name = "once", .func = Once },
        .{ .name = "off", .func = Off },
        .{ .name = "removeListener", .func = RemoveListener },
        .{ .name = "removeAllListeners", .func = RemoveAllListeners },
        .{ .name = "emit", .func = Emit },
        .{ .name = "listeners", .func = Listeners },
        .{ .name = "rawListeners", .func = RawListeners },
        .{ .name = "listenerCount", .func = ListenerCount },
        .{ .name = "eventNames", .func = EventNames },
        .{ .name = "setMaxListeners", .func = SetMaxListeners },
        .{ .name = "getMaxListeners", .func = GetMaxListeners },
    },
    .properties = &[_]Types.BuiltinProperty{
        .{ .name = "defaultMaxListeners", .value = .{ .integer = 10 } },
    },
};
