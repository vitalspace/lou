const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const coercion = @import("../../coercion.zig");
const throwError = @import("../error.zig").throwError;
const Environment = @import("../../evaluator.zig").Environment;

/// Element conversion for Array.prototype.toLocaleString: null/undefined/
/// holes become "", nested arrays recurse, numbers/bigints delegate to
/// their toLocaleString(locales, options), other objects use their own
/// toLocaleString method when present, everything else via ToString.
fn elementToLocaleString(env: *Environment, elem: Types.Value, locales: Types.Value, options: Types.Value, buf: *std.ArrayList(u8)) !void {
    switch (elem) {
        .hole, .void, .null => return,
        .array => {
            const inner_args = [_]Types.Value{ elem, locales, options };
            const r = ToLocaleString(@constCast(&inner_args), env);
            if (env.throw_hit) return error.Thrown;
            if (r == .value and r.value == .string) try buf.appendSlice(env.allocator, r.value.string);
            return;
        },
        .integer, .float => {
            const numberMod = @import("../number/number_object.zig");
            var call_args = [_]Types.Value{ elem, locales, options };
            const r = numberMod.numberToLocaleString(call_args[0..], env);
            if (r == .value and r.value == .string) try buf.appendSlice(env.allocator, r.value.string);
            return;
        },
        .big_int => {
            const bigintMod = @import("../bigint/bigint.zig");
            var call_args = [_]Types.Value{elem};
            const r = bigintMod.BigIntToLocaleString(call_args[0..], env);
            if (r == .value and r.value == .string) try buf.appendSlice(env.allocator, r.value.string);
            return;
        },
        .symbol => {
            _ = throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
            return error.Thrown;
        },
        .js_object => |obj| {
            var cur: ?*Types.ObjectValue = obj;
            while (cur) |o| {
                if (o.properties.get("toLocaleString")) |f| {
                    const objectPrototypeMod = @import("../object/prototype.zig");
                    if (objectPrototypeMod.isObjectPrototypeMethodStub(f) == null) {
                        const evaluator = @import("../../evaluator.zig");
                        var call_args = [_]Types.Value{ locales, options };
                        const r = evaluator.callFunctionValue(f, call_args[0..], env, elem) catch return error.Thrown;
                        if (r == .string) {
                            try buf.appendSlice(env.allocator, r.string);
                            return;
                        }
                        if (coercion.toStringValue(env.allocator, r)) |s| {
                            defer env.allocator.free(s);
                            try buf.appendSlice(env.allocator, s);
                        }
                        return;
                    }
                    break;
                }
                cur = o.prototype;
            }
            if (coercion.toStringValue(env.allocator, elem)) |s| {
                defer env.allocator.free(s);
                try buf.appendSlice(env.allocator, s);
            }
            return;
        },
        else => {
            if (coercion.toStringValue(env.allocator, elem)) |s| {
                defer env.allocator.free(s);
                try buf.appendSlice(env.allocator, s);
            }
            return;
        },
    }
}

/// `Array.prototype.toLocaleString(locales, options)` — forwards both
/// arguments to each element's toLocaleString and joins with ",".
pub fn ToLocaleString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1) return .{ .value = .{ .void = {} } };
    const locales: Types.Value = if (args.len > 1) args[1] else .{ .void = {} };
    const options: Types.Value = if (args.len > 2) args[2] else .{ .void = {} };
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(env.allocator);

    switch (args[0]) {
        .array => |source| {
            for (source.elements.items, 0..) |element, i| {
                if (i > 0) buf.append(env.allocator, ',') catch return .{ .value = .{ .void = {} } };
                elementToLocaleString(env, element, locales, options, &buf) catch return .{ .value = .{ .void = {} } };
            }
        },
        .js_object => |obj| {
            const len_val = obj.properties.get("length") orelse return .{ .value = .{ .string = "" } };
            const len: usize = switch (len_val) {
                .integer => |i| if (i > 0) @intCast(i) else 0,
                .float => |f| if (f > 0 and !std.math.isNan(f)) @intFromFloat(f) else 0,
                else => 0,
            };
            var i: usize = 0;
            while (i < len) : (i += 1) {
                if (i > 0) buf.append(env.allocator, ',') catch return .{ .value = .{ .void = {} } };
                var key_buf: [32]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buf, "{d}", .{i}) catch "";
                const elem: Types.Value = obj.properties.get(key) orelse .{ .void = {} };
                elementToLocaleString(env, elem, locales, options, &buf) catch return .{ .value = .{ .void = {} } };
            }
        },
        else => return .{ .value = .{ .void = {} } },
    }

    const owned = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, owned) catch {};
    return .{ .value = .{ .string = owned } };
}

const testing = std.testing;

test "Array toLocaleString joins element strings" {
    var env = try Environment.init(testing.allocator, null);
    defer env.deinit();
    const arr = try Ast.ArrayObject.init(testing.allocator);
    defer arr.deinit();
    try arr.elements.append(testing.allocator, .{ .integer = 1 });
    try arr.elements.append(testing.allocator, .{ .integer = 2 });
    var args = [_]Types.Value{ .{ .array = arr }, .{ .void = {} } };
    try testing.expectEqualStrings("1,2", ToLocaleString(args[0..], &env).value.string);
}
