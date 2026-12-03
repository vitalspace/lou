//! `Atomics` for the single-agent runtime. Operations are the ordinary
//! read/modify/write sequence with ECMAScript's integer wrapping and argument
//! validation; there are no concurrent agents, so `notify` has no waiters.

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = @import("../evaluator.zig").Environment;
const typedArray = @import("typedarray.zig");
const promiseMod = @import("promise/promise.zig");
const throwError = @import("error.zig").throwError;

fn failType(env: *Environment, message: []const u8) Types.BuiltinResult {
    _ = throwError(env, "TypeError", .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn failRange(env: *Environment, message: []const u8) Types.BuiltinResult {
    _ = throwError(env, "RangeError", .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn atomicsKind(args: []Types.Value) ?typedArray.Kind {
    if (args.len < 1 or !typedArray.isTypedArray(args[0])) return null;
    const kind = typedArray.getKind(args[0]) orelse return null;
    return switch (kind) {
        .int8, .uint8, .uint8clamped, .int16, .uint16, .int32, .uint32, .bigint64, .biguint64 => kind,
        .float16, .float32, .float64 => null,
    };
}

fn indexArg(args: []Types.Value, env: *Environment) ?usize {
    if (args.len < 2) return null;
    const raw: i64 = switch (args[1]) {
        .integer => |i| i,
        .float => |f| if (std.math.isNan(f)) 0 else @intFromFloat(@trunc(f)),
        else => {
            _ = throwError(env, "TypeError", .{ .string = "index must be a number" });
            return null;
        },
    };
    if (raw < 0) {
        _ = throwError(env, "RangeError", .{ .string = "index is out of range" });
        return null;
    }
    return @intCast(raw);
}

fn bitsOf(kind: typedArray.Kind) u7 {
    return switch (kind) {
        .int8, .uint8, .uint8clamped => 8,
        .int16, .uint16 => 16,
        .int32, .uint32 => 32,
        .bigint64, .biguint64 => 64,
        else => 32,
    };
}

fn signedOf(kind: typedArray.Kind) bool {
    return switch (kind) {
        .int8, .int16, .int32, .bigint64 => true,
        else => false,
    };
}

fn maskOf(kind: typedArray.Kind) u64 {
    const bits = bitsOf(kind);
    return if (bits == 64) std.math.maxInt(u64) else (@as(u64, 1) << @as(u6, @intCast(bits))) - 1;
}

fn wrap(kind: typedArray.Kind, raw: u64) i64 {
    const bits = bitsOf(kind);
    const value = raw & maskOf(kind);
    if (!signedOf(kind)) return @intCast(value);
    const sign: u64 = @as(u64, 1) << @as(u6, @intCast(bits - 1));
    if (value & sign == 0) return @intCast(value);
    return @bitCast(value); // two's complement reinterpretation
}

fn toRaw(value: Types.Value) ?u64 {
    return switch (value) {
        .integer => |i| @bitCast(i),
        .float => |f| if (std.math.isNan(f)) 0 else @bitCast(@as(i64, @intFromFloat(@trunc(f)))),
        .big_int => |b| b.toU64(),
        else => null,
    };
}

fn sameValue(a: Types.Value, b: Types.Value) bool {
    if (a == .big_int and b == .big_int) return Ast.BigIntValue.compare(a.big_int, b.big_int) == .eq;
    if (a == .integer and b == .float) return @as(f64, @floatFromInt(a.integer)) == b.float;
    if (a == .float and b == .integer) return a.float == @as(f64, @floatFromInt(b.integer));
    if (@backingInt(a) != @backingInt(b)) return false;
    return switch (a) {
        .integer => a.integer == b.integer,
        .float => a.float == b.float,
        else => false,
    };
}

fn loadValue(env: *Environment, view: Types.Value, index: usize) Types.Value {
    return typedArray.getElement(view, index, env);
}

fn storeValue(env: *Environment, view: Types.Value, index: usize, value: Types.Value) void {
    typedArray.writeElement(view, index, value, env) catch {};
}

const Op = enum { load, store, add, sub, and_, or_, xor, exchange, compare_exchange };

fn operandsOk(env: *Environment, kind: typedArray.Kind, args: []Types.Value) bool {
    const is_big = kind == .bigint64 or kind == .biguint64;
    for (args[2..]) |value| {
        if (is_big and value != .big_int) {
            _ = throwError(env, "TypeError", .{ .string = "Cannot convert a value to a BigInt" });
            return false;
        }
        if (!is_big and value == .big_int) {
            _ = throwError(env, "TypeError", .{ .string = "Cannot convert a BigInt value to a number" });
            return false;
        }
    }
    return true;
}

fn makeOp(comptime op: Op) Types.BuiltinFn {
    return struct {
        fn method(args: []Types.Value, env: *Environment) Types.BuiltinResult {
            const kind = atomicsKind(args) orelse return failType(env, "Atomics operation requires an integer typed array");
            if (!operandsOk(env, kind, args)) return .{ .value = .{ .void = {} } };
            const index = indexArg(args, env) orelse return .{ .value = .{ .void = {} } };
            if (index >= typedArray.getLength(args[0])) return failRange(env, "index is out of range");
            const old_value = loadValue(env, args[0], index);
            const old_raw = toRaw(old_value) orelse 0;
            const operand_raw = if (args.len > 2) (toRaw(args[2]) orelse 0) else 0;
            switch (op) {
                .load => return .{ .value = old_value },
                .store => {
                    const stored = wrapValue(env, kind, operand_raw);
                    storeValue(env, args[0], index, stored);
                    return .{ .value = stored };
                },
                .exchange => {
                    storeValue(env, args[0], index, wrapValue(env, kind, operand_raw));
                    return .{ .value = old_value };
                },
                .compare_exchange => {
                    const expected_raw = if (args.len > 2) (toRaw(args[2]) orelse 0) else 0;
                    const replacement_raw = if (args.len > 3) (toRaw(args[3]) orelse 0) else 0;
                    if (old_raw & maskOf(kind) == expected_raw & maskOf(kind)) {
                        storeValue(env, args[0], index, wrapValue(env, kind, replacement_raw));
                    }
                    return .{ .value = old_value };
                },
                else => {
                    const combined: u64 = switch (op) {
                        .add => old_raw +% operand_raw,
                        .sub => old_raw -% operand_raw,
                        .and_ => old_raw & operand_raw,
                        .or_ => old_raw | operand_raw,
                        .xor => old_raw ^ operand_raw,
                        else => unreachable,
                    };
                    storeValue(env, args[0], index, wrapValue(env, kind, combined));
                    return .{ .value = old_value };
                },
            }
        }
    }.method;
}

fn bigintValue(env: *Environment, kind: typedArray.Kind, raw: u64) ?Types.Value {
    var buf: [32]u8 = undefined;
    const text = if (kind == .bigint64) blk: {
        const signed: i64 = @bitCast(raw);
        break :blk std.fmt.bufPrint(&buf, "{d}", .{signed}) catch return null;
    } else std.fmt.bufPrint(&buf, "{d}", .{raw}) catch return null;
    const big = Ast.BigIntValue.fromString(env.allocator, text) catch return null;
    env.bigints.append(env.allocator, big) catch {};
    return .{ .big_int = big };
}

fn wrapValue(env: *Environment, kind: typedArray.Kind, raw: u64) Types.Value {
    if (kind == .bigint64 or kind == .biguint64) {
        return bigintValue(env, kind, raw) orelse .{ .void = {} };
    }
    return .{ .integer = wrap(kind, raw) };
}

fn isLockFree(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    const size = if (args.len > 0) switch (args[0]) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    } else 0;
    const result = size == 1 or size == 2 or size == 4 or size == 8;
    return .{ .value = .{ .boolean = result } };
}

fn waitableKind(env: *Environment, args: []Types.Value) ?typedArray.Kind {
    if (args.len < 1 or !typedArray.isTypedArray(args[0])) {
        _ = throwError(env, "TypeError", .{ .string = "Atomics operation requires a typed array" });
        return null;
    }
    const kind = typedArray.getKind(args[0]) orelse {
        _ = throwError(env, "TypeError", .{ .string = "Atomics operation requires an integer typed array" });
        return null;
    };
    if (kind != .int32 and kind != .bigint64) {
        _ = throwError(env, "TypeError", .{ .string = "Atomics operation requires an int32 or BigInt64 typed array" });
        return null;
    }
    return kind;
}

fn requireShared(env: *Environment, view: Types.Value) bool {
    if (typedArray.viewIsShared(view)) return true;
    _ = throwError(env, "TypeError", .{ .string = "Atomics operation requires a shared typed array" });
    return false;
}

fn expectedValueOk(env: *Environment, kind: typedArray.Kind, expected: Types.Value) bool {
    if (kind == .bigint64 and expected != .big_int) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot convert a value to a BigInt" });
        return false;
    }
    if (kind == .int32 and expected == .big_int) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot convert a BigInt value to a number" });
        return false;
    }
    return true;
}

/// Returns null for an infinite/omitted timeout.
fn timeoutArg(args: []Types.Value) ?f64 {
    if (args.len < 4 or args[3] == .void) return null;
    const raw: f64 = switch (args[3]) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) 1 else 0,
        .null => 0,
        else => 0,
    };
    if (std.math.isNan(raw) or raw == std.math.inf(f64)) return null;
    return @max(raw, 0);
}

fn sleepMs(env: *Environment, ms: f64) void {
    if (ms <= 0) return;
    const io = env.io orelse return;
    const rounded: i64 = @intFromFloat(@min(@ceil(ms), @as(f64, std.math.maxInt(i32))));
    std.Io.sleep(io, std.Io.Duration.fromMilliseconds(rounded), .awake) catch {};
}

fn notify(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    _ = waitableKind(env, args) orelse return .{ .value = .{ .void = {} } };
    const index = indexArg(args, env) orelse return .{ .value = .{ .void = {} } };
    if (index >= typedArray.getLength(args[0])) return failRange(env, "index is out of range");
    // Without worker threads there can be no waiters.
    return .{ .value = .{ .integer = 0 } };
}

fn wait(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    const kind = waitableKind(env, args) orelse return .{ .value = .{ .void = {} } };
    if (!requireShared(env, args[0])) return .{ .value = .{ .void = {} } };
    const index = indexArg(args, env) orelse return .{ .value = .{ .void = {} } };
    if (index >= typedArray.getLength(args[0])) return failRange(env, "index is out of range");
    const expected = if (args.len > 2) args[2] else Types.Value{ .integer = 0 };
    if (!expectedValueOk(env, kind, expected)) return .{ .value = .{ .void = {} } };
    const current = typedArray.getElement(args[0], index, env);
    if (!sameValue(current, expected)) return .{ .value = .{ .string = "not-equal" } };
    if (timeoutArg(args)) |ms| sleepMs(env, ms);
    // Without a worker agent nothing can notify this wait; an omitted timeout
    // returns the timeout outcome instead of hanging the process forever.
    return .{ .value = .{ .string = "timed-out" } };
}

fn scheduleResolve(env: *Environment, resolver: Types.Value, ms: f64, value: Types.Value) void {
    const root = env.root();
    const args = root.allocator.dupe(Types.Value, &.{value}) catch return;
    const id = root.next_timer_id;
    root.next_timer_id += 1;
    root.event_timers.append(root.allocator, .{
        .id = id,
        .due_ms = root.event_now_ms + ms,
        .delay_ms = ms,
        .interval_ms = null,
        .callback = resolver,
        .args = args,
        .ref = false,
        .is_immediate = false,
    }) catch {
        root.allocator.free(args);
    };
}

fn waitAsync(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    const kind = waitableKind(env, args) orelse return fail;
    if (!requireShared(env, args[0])) return fail;
    const index = indexArg(args, env) orelse return fail;
    if (index >= typedArray.getLength(args[0])) return failRange(env, "index is out of range");
    const expected = if (args.len > 2) args[2] else Types.Value{ .integer = 0 };
    if (!expectedValueOk(env, kind, expected)) return fail;

    const result = Ast.ObjectValue.init(env.allocator) catch return fail;
    env.objects.append(env.allocator, result) catch return fail;

    const current = typedArray.getElement(args[0], index, env);
    if (!sameValue(current, expected)) {
        result.properties.put("async", .{ .boolean = false }) catch {};
        result.properties.put("value", .{ .string = "not-equal" }) catch {};
        return .{ .value = .{ .js_object = result } };
    }
    const timeout = timeoutArg(args);
    if (timeout == 0) {
        result.properties.put("async", .{ .boolean = false }) catch {};
        result.properties.put("value", .{ .string = "timed-out" }) catch {};
        return .{ .value = .{ .js_object = result } };
    }
    const promise = promiseMod.createPending(env);
    if (timeout) |ms| {
        const resolver = promiseMod.makeResolver(env, promise, false);
        scheduleResolve(env, resolver, ms, .{ .string = "timed-out" });
    }
    result.properties.put("async", .{ .boolean = true }) catch {};
    result.properties.put("value", promise) catch {};
    return .{ .value = .{ .js_object = result } };
}

pub const ATOMICS_OBJECT = Types.BuiltinObjectImpl{
    .name = "Atomics",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "load", .func = makeOp(.load) },
        .{ .name = "store", .func = makeOp(.store) },
        .{ .name = "add", .func = makeOp(.add) },
        .{ .name = "sub", .func = makeOp(.sub) },
        .{ .name = "and", .func = makeOp(.and_) },
        .{ .name = "or", .func = makeOp(.or_) },
        .{ .name = "xor", .func = makeOp(.xor) },
        .{ .name = "exchange", .func = makeOp(.exchange) },
        .{ .name = "compareExchange", .func = makeOp(.compare_exchange) },
        .{ .name = "isLockFree", .func = isLockFree },
        .{ .name = "notify", .func = notify },
        .{ .name = "wait", .func = wait },
        .{ .name = "waitAsync", .func = waitAsync },
        .{ .name = "pause", .func = struct {
            fn pause(_: []Types.Value, _: *Environment) Types.BuiltinResult {
                return .{ .value = .{ .void = {} } };
            }
        }.pause },
    },
};
