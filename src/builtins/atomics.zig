//! `Atomics` for the single-agent runtime. Operations are the ordinary
//! read/modify/write sequence with ECMAScript's integer wrapping and argument
//! validation; there are no concurrent agents, so `notify` has no waiters.

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = @import("../evaluator.zig").Environment;
const typedArray = @import("typedarray.zig");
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

fn notify(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    _ = atomicsKind(args) orelse return failType(env, "Atomics.notify requires an integer typed array");
    _ = indexArg(args, env) orelse return .{ .value = .{ .void = {} } };
    // Without worker threads there can be no waiters.
    return .{ .value = .{ .integer = 0 } };
}

fn wait(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    _ = atomicsKind(args) orelse return failType(env, "Atomics.wait requires an integer typed array");
    const index = indexArg(args, env) orelse return .{ .value = .{ .void = {} } };
    if (index >= typedArray.getLength(args[0])) return failRange(env, "index is out of range");
    const current = typedArray.getElement(args[0], index, env);
    const expected = if (args.len > 2) args[2] else Types.Value{ .integer = 0 };
    const equal = sameValue(current, expected);
    if (!equal) return .{ .value = .{ .string = "not-equal" } };
    // A single agent cannot block on shared memory without a worker to notify
    // it; report the timeout outcome instead of hanging the process.
    return .{ .value = .{ .string = "timed-out" } };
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
        .{ .name = "pause", .func = struct {
            fn pause(_: []Types.Value, _: *Environment) Types.BuiltinResult {
                return .{ .value = .{ .void = {} } };
            }
        }.pause },
    },
};
