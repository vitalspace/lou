const std = @import("std");
const Types = @import("../../types/types.zig");
const Coercion = @import("../../coercion.zig");
const Environment = @import("../../evaluator.zig").Environment;
const getObjectProperty = @import("../../evaluator.zig").getObjectProperty;
const throwError = @import("../error.zig").throwError;

fn fail(env: *Environment, message: []const u8) Types.BuiltinResult {
    _ = throwError(env, "TypeError", .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn rawLength(env: *Environment, raw: Types.Value) ?usize {
    return switch (raw) {
        .array => |arr| arr.elements.items.len,
        .string => |s| s.len,
        .js_object => |obj| blk: {
            const len = (getObjectProperty(env, obj, "length") catch return null) orelse return null;
            break :blk switch (len) {
                .integer => |n| if (n > 0) @intCast(n) else 0,
                .float => |f| if (f > 0) @intFromFloat(f) else 0,
                else => return null,
            };
        },
        else => null,
    };
}

fn rawAt(env: *Environment, raw: Types.Value, index: usize) ?Types.Value {
    return switch (raw) {
        .array => |arr| if (index < arr.elements.items.len) arr.elements.items[index] else null,
        .string => |s| if (index < s.len) .{ .string = s[index .. index + 1] } else null,
        .js_object => |obj| blk: {
            var buf: [32]u8 = undefined;
            const key = std.fmt.bufPrint(&buf, "{d}", .{index}) catch return null;
            break :blk (getObjectProperty(env, obj, key) catch return null) orelse .{ .void = {} };
        },
        else => null,
    };
}

/// `String.raw(template, ...substitutions)`.
pub fn Raw(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1) return fail(env, "String.raw requires a template object");
    const template = args[0];
    const raw = switch (template) {
        .js_object => |obj| (getObjectProperty(env, obj, "raw") catch return .{ .value = .{ .void = {} } }) orelse
            return fail(env, "String.raw template has no raw property"),
        .array => |arr| Types.Value{ .array = arr },
        else => return fail(env, "String.raw requires a template object"),
    };
    const len = rawLength(env, raw) orelse return fail(env, "String.raw template raw is not array-like");

    var buf = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return .{ .value = .{ .void = {} } };
    defer buf.deinit(env.allocator);

    var index: usize = 0;
    while (index < len) : (index += 1) {
        const segment: Types.Value = rawAt(env, raw, index) orelse .{ .void = {} };
        if (Coercion.toStringValue(env.allocator, segment)) |segment_str| {
            defer env.allocator.free(segment_str);
            buf.appendSlice(env.allocator, segment_str) catch {};
        }

        const substitution_index = index + 1;
        if (substitution_index < len and substitution_index < args.len) {
            const subst = args[substitution_index];
            if (Coercion.isObjectLike(subst)) {
                if (Coercion.toPrimitiveString(env.allocator, subst)) |owned| {
                    defer env.allocator.free(owned);
                    buf.appendSlice(env.allocator, owned) catch {};
                }
            } else {
                Coercion.appendToString(env.allocator, &buf, subst) catch {};
            }
        }
    }

    const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, result) catch {};
    return .{ .value = .{ .string = result } };
}
