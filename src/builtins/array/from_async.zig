const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const From = @import("from.zig").From;
const promiseMod = @import("../promise/promise.zig");
const callFunctionValue = @import("../../evaluator.zig").callFunctionValue;

const Value = Types.Value;
const Environment = Types.Environment;

/// `Array.fromAsync(source[, mapFn])` — collects synchronous iterables and
/// awaits already-settled promises. Pending promises are kept as-is.
pub fn FromAsync(args: []Value, env: *Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    if (args.len == 0) {
        const empty = From(&.{}, env);
        return .{ .value = promiseMod.createResolved(env, switch (empty) { .value => |v| v, .void => .{ .void = {} } }) };
    }
    const from_result = From(args[0..1], env);
    const source_arr = switch (from_result) {
        .value => |v| if (v == .array) v.array else return .{ .value = promiseMod.createResolved(env, v) },
        .void => return fail,
    };
    const out = Ast.ArrayObject.init(env.allocator) catch return fail;
    env.arrays.append(env.allocator, out) catch {
        out.deinit();
        return fail;
    };
    for (source_arr.elements.items, 0..) |item, index| {
        var value = item;
        if (args.len > 1) {
            var cb_args = [_]Value{ item, .{ .integer = @intCast(index) } };
            value = callFunctionValue(args[1], &cb_args, env, .{ .void = {} }) catch return fail;
        }
        if (promiseMod.isPromise(value)) {
            const state = promiseMod.promiseState(value);
            if (std.mem.eql(u8, state, "rejected")) return .{ .value = promiseMod.createRejected(env, promiseMod.promiseValue(value)) };
            if (std.mem.eql(u8, state, "fulfilled")) value = promiseMod.promiseValue(value);
        }
        out.elements.append(env.allocator, value) catch return fail;
    }
    return .{ .value = promiseMod.createResolved(env, .{ .array = out }) };
}
