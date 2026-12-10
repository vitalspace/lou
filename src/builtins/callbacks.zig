const std = @import("std");
const Types = @import("../types/types.zig");

/// True when integer index `i` is present (dense non-hole element or an
/// extras entry) on array `arr`. Array iteration methods must skip
/// absent indices; `ocIndex` alone cannot distinguish holes because it
/// returns `.void` for both holes and present-undefined.
pub fn hasIndexPresent(arr: Types.Value, i: usize) bool {
    if (arr != .array) return false;
    const a = arr.array;
    if (a.extras) |extras| {
        var buf: [32]u8 = undefined;
        const k = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return false;
        if (extras.properties.get(k)) |v| {
            // An own accessor without a getter still counts as present for
            // `in`/hasOwnProperty, but scan-based iteration must skip it:
            // Get returns undefined without invoking anything, and the
            // conformance case (filter over a setter-only accessor) expects
            // the index to be visited as present-undefined... handled by
            // the callers via ocIndex. Presence stays true here.
            _ = v;
            return true;
        }
    }
    if (i < a.elements.items.len) return a.elements.items[i] != .hole;
    return false;
}

/// ECMA IsCallable check for array-method callbacks: throwing TypeError
/// here (instead of silently returning void) matches the spec and the
/// many `assert.throws(TypeError)` conformance tests.
pub fn requireCallable(env: *Types.Environment, v: Types.Value) bool {
    const isCallableValue = @import("../evaluator.zig").isCallableValue;
    const ok = isCallableValue(v);
    if (!ok) {
        const throwError = @import("error.zig").throwError;
        _ = throwError(env, "TypeError", .{ .string = "callback is not a function" });
    }
    return ok;
}

/// Callbacks run in a child Environment, so a `throw` inside them sets that
/// environment's throw_hit instead of unwinding to the builtin caller.
/// Copy the pending throw to the caller and let the call site re-throw it.
pub fn propagateThrow(func_env: *Types.Environment, env: *Types.Environment) bool {
    if (!func_env.throw_hit) return false;
    env.throw_hit = true;
    env.throw_value = func_env.throw_value;
    func_env.throw_hit = false;
    func_env.throw_value = .{ .void = {} };
    return true;
}
