const std = @import("std");
const Types = @import("../../types/types.zig");
const ast = @import("../../ast.zig");
const cleanup = @import("cleanup.zig");

/// Validate args[0] is a DisposableStack/AsyncDisposableStack js_object.
pub fn requireStack(args: []Types.Value) ?*Types.ObjectValue {
    if (args.len < 1) return null;
    if (args[0] != .js_object) return null;
    const obj = args[0].js_object;
    const tag = obj.slotGet("@@type");
    if (tag == null or tag.? != .string) return null;
    if (!std.mem.eql(u8, tag.?.string, "DisposableStack") and !std.mem.eql(u8, tag.?.string, "AsyncDisposableStack")) return null;
    return obj;
}

fn stackTag(obj: *Types.ObjectValue) []const u8 {
    if (obj.slotGet("@@type")) |tag| {
        if (tag == .string) return tag.string;
    }
    return "DisposableStack";
}

/// Get or create the internal callbacks array.
fn getCallbacks(obj: *Types.ObjectValue, env: *Types.Environment) !*ast.ArrayObject {
    if (obj.properties.get("_callbacks")) |cbs| {
        if (cbs == .array) return cbs.array;
    }
    const arr = try ast.ArrayObject.init(env.allocator);
    errdefer arr.deinit();
    try env.arrays.append(env.allocator, arr);
    try obj.properties.put("_callbacks", .{ .array = arr });
    return arr;
}

/// Get the disposed flag (defaults to false).
pub fn isDisposed(obj: *Types.ObjectValue) bool {
    if (obj.properties.get("_disposed")) |d| {
        return d == .boolean and d.boolean;
    }
    return false;
}

/// Push a callback record onto the stack.
fn pushCallback(obj: *Types.ObjectValue, env: *Types.Environment, kind: []const u8, value: ?Types.Value, callback: ?Types.Value) !void {
    const cbs = try getCallbacks(obj, env);
    const record = try Types.ObjectValue.init(env.allocator);
    errdefer record.deinit();
    try env.objects.append(env.allocator, record);
    try record.properties.put("kind", .{ .string = kind });
    if (value) |v| try record.properties.put("value", v);
    if (callback) |cb| try record.properties.put("callback", cb);
    try cbs.elements.append(env.allocator, .{ .js_object = record });
}

/// DisposableStack.prototype.use(value) — registers value; calls value[Symbol.dispose]() on dispose.
pub fn Use(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const stack = requireStack(args) orelse return .{ .value = .{ .void = {} } };
    if (isDisposed(stack)) return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    pushCallback(stack, env, "use", args[1], null) catch return .{ .value = .{ .void = {} } };
    return .{ .value = args[1] };
}

/// DisposableStack.prototype.adopt(value, onDispose) — registers value with custom cleanup callback.
pub fn Adopt(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const stack = requireStack(args) orelse return .{ .value = .{ .void = {} } };
    if (isDisposed(stack)) return .{ .value = .{ .void = {} } };
    if (args.len < 3) return .{ .value = .{ .void = {} } };
    pushCallback(stack, env, "adopt", args[1], args[2]) catch return .{ .value = .{ .void = {} } };
    return .{ .value = args[1] };
}

/// DisposableStack.prototype.defer(onDispose) — registers a cleanup callback.
pub fn Defer(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const stack = requireStack(args) orelse return .{ .value = .{ .void = {} } };
    if (isDisposed(stack)) return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    pushCallback(stack, env, "defer", null, args[1]) catch return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .void = {} } };
}

/// DisposableStack.prototype.dispose() — executes all registered cleanups in reverse order.
pub fn Dispose(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const stack = requireStack(args) orelse return .{ .value = .{ .void = {} } };
    if (isDisposed(stack)) return .{ .value = .{ .void = {} } };
    cleanup.executeDispose(stack, env);
    return .{ .value = .{ .void = {} } };
}

/// DisposableStack.prototype.move() — creates a new stack with all resources,
/// clears the current stack, and returns the new stack.
pub fn Move(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const stack = requireStack(args) orelse return .{ .value = .{ .void = {} } };
    if (isDisposed(stack)) return .{ .value = .{ .void = {} } };

    // Create a new empty DisposableStack.
    const new_obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    errdefer new_obj.deinit();
    env.objects.append(env.allocator, new_obj) catch {
        new_obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const tag = stackTag(stack);
    new_obj.prototype = env.getBuiltinPrototype(tag);
    new_obj.slotSet("@@type", .{ .string = tag }) catch {};

    // Move callbacks array from old to new.
    var moved_callbacks = false;
    if (stack.properties.get("_callbacks")) |cbs_val| {
        if (cbs_val == .array) {
            new_obj.properties.put("_callbacks", cbs_val) catch {
                new_obj.deinit();
                return .{ .value = .{ .void = {} } };
            };
            _ = stack.properties.remove("_callbacks");
            moved_callbacks = true;
        }
    }
    if (!moved_callbacks) {
        _ = getCallbacks(new_obj, env) catch {};
    }

    // Mark old stack as disposed.
    stack.properties.put("_disposed", .{ .boolean = true }) catch {};

    return .{ .value = .{ .js_object = new_obj } };
}

/// DisposableStack.prototype.disposed — getter property.
pub fn GetDisposed(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    const stack = requireStack(args) orelse return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = isDisposed(stack) } };
}

const evaluator = @import("../../evaluator.zig");
const promiseMod = @import("../promise/promise.zig");

fn lookupDisposeMethod(value: Types.Value, key: []const u8) ?Types.Value {
    if (value != .js_object) return null;
    var cur: ?*Types.ObjectValue = value.js_object;
    while (cur) |o| {
        if (o.properties.get(key)) |v| return v;
        cur = o.prototype;
    }
    return null;
}

/// Call `f(arg)` with receiver `this`, capturing (not propagating) any
/// throw into `errors` so disposal continues with the remaining entries.
fn tryCallCapturing(env: *Types.Environment, f: Types.Value, arg: Types.Value, this: Types.Value, errors: *std.ArrayList(Types.Value)) void {
    env.throw_hit = false;
    var call_args = [_]Types.Value{arg};
    _ = evaluator.callFunctionValue(f, call_args[0..], env, this) catch {};
    if (env.throw_hit) {
        errors.append(env.allocator, env.throw_value) catch {};
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
}

/// AsyncDisposableStack.prototype.disposeAsync() — runs every registered
/// cleanup in LIFO order (awaiting @@asyncDispose where present) and
/// returns a promise fulfilled with undefined, or rejected with the
/// first error (wrapped in SuppressedError when several fail). Cleanup
/// callbacks run synchronously here; promises they return are not
/// awaited one-by-one (same execution model as DisposableStack).
pub fn DisposeAsync(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const stack = requireStack(args) orelse return .{ .value = .{ .void = {} } };
    if (!std.mem.eql(u8, stackTag(stack), "AsyncDisposableStack")) {
        const throwError = @import("../error.zig").throwError;
        _ = throwError(env, "TypeError", .{ .string = "AsyncDisposableStack.prototype.disposeAsync called on incompatible receiver" });
        return .{ .value = .{ .void = {} } };
    }
    var errors = std.ArrayList(Types.Value).empty;
    defer errors.deinit(env.allocator);
    if (!isDisposed(stack)) {
        stack.properties.put("_disposed", .{ .boolean = true }) catch {};
        if (stack.properties.get("_callbacks")) |cbs_val| {
            if (cbs_val == .array) {
                const cbs = cbs_val.array;
                var i: usize = cbs.elements.items.len;
                while (i > 0) {
                    i -= 1;
                    const elem = cbs.elements.items[i];
                    if (elem != .js_object) continue;
                    const record = elem.js_object;
                    const kind_val = record.properties.get("kind") orelse continue;
                    if (kind_val != .string) continue;
                    const kind = kind_val.string;
                    if (std.mem.eql(u8, kind, "use")) {
                        const val = record.properties.get("value") orelse continue;
                        var method = lookupDisposeMethod(val, "@@asyncDispose");
                        if (method == null) method = lookupDisposeMethod(val, "@@dispose");
                        if (method == null) method = lookupDisposeMethod(val, "disposeAsync");
                        if (method == null) method = lookupDisposeMethod(val, "dispose");
                        if (method) |m| tryCallCapturing(env, m, .{ .void = {} }, val, &errors);
                    } else if (std.mem.eql(u8, kind, "adopt")) {
                        const cb = record.properties.get("callback") orelse continue;
                        const val: Types.Value = record.properties.get("value") orelse .{ .void = {} };
                        tryCallCapturing(env, cb, val, .{ .void = {} }, &errors);
                    } else if (std.mem.eql(u8, kind, "defer")) {
                        const cb = record.properties.get("callback") orelse continue;
                        tryCallCapturing(env, cb, .{ .void = {} }, .{ .void = {} }, &errors);
                    }
                }
            }
        }
    }
    if (errors.items.len == 0) {
        return .{ .value = promiseMod.createResolved(env, .{ .void = {} }) };
    }
    var acc = errors.items[0];
    if (errors.items.len > 1) {
        const errorMod = @import("../error.zig");
        for (errors.items[1..]) |other| {
            var serr_args = [_]Types.Value{ other, acc, .{ .string = "" } };
            const wrapped = errorMod.SuppressedErrorConstructor(serr_args[0..], env);
            if (wrapped == .value) acc = wrapped.value;
        }
    }
    return .{ .value = promiseMod.createRejected(env, acc) };
}
