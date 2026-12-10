const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");

pub fn getSet(args: []Types.Value) ?Types.Value {
    if (args.len == 0) return null;
    const obj = args[0];
    if (obj != .js_object) return null;
    const t = obj.js_object.properties.get("@@type") orelse return null;
    if (t != .string or !std.mem.eql(u8, t.string, "Set")) return null;
    return obj;
}

pub fn getValues(obj: Types.Value) ?*Ast.ArrayObject {
    if (obj.js_object.properties.get("@@setValues")) |v| {
        if (v == .array) return v.array;
    }
    return null;
}

pub fn valuesEqual(a: Types.Value, b: Types.Value) bool {
    // SameValueZero: NaN equals NaN, +0 equals -0, objects compare by identity.
    if (a == .float and b == .float and std.math.isNan(a.float) and std.math.isNan(b.float)) return true;
    if (a == .big_int and b == .big_int) return a.big_int.value.eql(b.big_int.value);
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) {
        // Cross numeric representations compare by mathematical value.
        if ((a == .integer or a == .float) and (b == .integer or b == .float)) {
            const af: f64 = if (a == .integer) @floatFromInt(a.integer) else a.float;
            const bf: f64 = if (b == .integer) @floatFromInt(b.integer) else b.float;
            return af == bf;
        }
        return false;
    }
    return switch (a) {
        .integer => |ai| switch (b) {
            .integer => |bi| ai == bi,
            .float => |bf| @as(f64, @floatFromInt(ai)) == bf,
            else => false,
        },
        .float => |af| switch (b) {
            .float => |bf| af == bf,
            else => false,
        },
        .string => |as_| switch (b) {
            .string => |bs| std.mem.eql(u8, as_, bs),
            else => false,
        },
        .boolean => |ab| switch (b) {
            .boolean => |bb| ab == bb,
            else => false,
        },
        .void => true,
        .null => true,
        else => std.meta.eql(a, b),
    };
}

/// Create a fresh empty Set object. Shared by the constructor and ES2025
/// set-composition methods.
pub fn createSet(env: *Types.Environment) ?Types.Value {
    const obj = Ast.ObjectValue.init(env.allocator) catch return null;
    errdefer obj.deinit();
    const values = Ast.ArrayObject.init(env.allocator) catch return null;
    errdefer values.deinit();
    obj.prototype = env.getBuiltinPrototype("Set");
    obj.properties.put("@@type", .{ .string = "Set" }) catch return null;
    obj.properties.put("@@setValues", .{ .array = values }) catch return null;
    obj.hideInternalKeys();
    env.objects.append(env.allocator, obj) catch return null;
    env.arrays.append(env.allocator, values) catch return null;
    return .{ .js_object = obj };
}

pub fn hasValue(values: *Ast.ArrayObject, needle: Types.Value) bool {
    for (values.elements.items) |value| {
        if (valuesEqual(value, needle)) return true;
    }
    return false;
}

pub fn appendUnique(env: *Types.Environment, values: *Ast.ArrayObject, value: Types.Value) void {
    if (hasValue(values, value)) return;
    values.elements.append(env.allocator, value) catch {};
}
