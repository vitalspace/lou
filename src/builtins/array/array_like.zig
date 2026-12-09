const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");

/// JS ToIntegerOrInfinity truncated to i64 with saturation (NaN -> 0);
/// plain @intFromFloat panics on NaN/Infinity/out-of-range.
fn satI64(f: f64) i64 {
    if (std.math.isNan(f)) return 0;
    if (f >= 9223372036854775807.0) return std.math.maxInt(i64);
    if (f <= -9223372036854775808.0) return std.math.minInt(i64);
    return @intFromFloat(f);
}

fn dataProperty(obj: *const Ast.ObjectValue, key: []const u8) ?Types.Value {
    var cur: ?*const Ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get(key)) |v| {
            if (v == .js_object) {
                if (v.js_object.properties.get("@@native")) |native| {
                    if (native == .string and std.mem.eql(u8, native.string, "Accessor")) return null;
                }
            }
            return v;
        }
        cur = o.prototype;
    }
    return null;
}

fn lengthOf(obj: *const Ast.ObjectValue) usize {
    const len = dataProperty(obj, "length") orelse return 0;
    return switch (len) {
        .integer => |i| if (i > 0) @intCast(i) else 0,
        .float => |f| if (f > 0) @as(usize, @intCast(satI64(f))) else 0,
        else => 0,
    };
}

/// Materialize a plain array-like (`{0: "a", length: 1}`), a string, or an
/// existing array into a temporary ArrayObject. Used by the generic (read-only)
/// Array.prototype methods; mutating methods are not supported on array-likes.
pub fn toArray(env: *Types.Environment, value: Types.Value) ?*Ast.ArrayObject {
    switch (value) {
        .array => |arr| return arr,
        .string => |s| {
            const arr = Ast.ArrayObject.init(env.allocator) catch return null;
            env.arrays.append(env.allocator, arr) catch {
                arr.deinit();
                return null;
            };
            var i: usize = 0;
            while (i < s.len) {
                const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
                const end = @min(s.len, i + len);
                arr.elements.append(env.allocator, .{ .string = s[i..end] }) catch {};
                i = end;
            }
            return arr;
        },
        .js_object => |obj| {
            if (obj.properties.get("@@type")) |tag| {
                if (tag == .string and std.mem.eql(u8, tag.string, "String")) {
                    if (obj.properties.get("@@primitive")) |prim| {
                        if (prim == .string) return toArray(env, prim);
                    }
                }
            }
            const arr = Ast.ArrayObject.init(env.allocator) catch return null;
            env.arrays.append(env.allocator, arr) catch {
                arr.deinit();
                return null;
            };
            const len = lengthOf(obj);
            var i: usize = 0;
            var key_buf: [32]u8 = undefined;
            while (i < len) : (i += 1) {
                const key = std.fmt.bufPrint(&key_buf, "{d}", .{i}) catch break;
                if (dataProperty(obj, key)) |v| {
                    arr.elements.append(env.allocator, v) catch {};
                } else {
                    arr.elements.append(env.allocator, .{ .hole = {} }) catch {};
                }
            }
            return arr;
        },
        else => return null,
    }
}
