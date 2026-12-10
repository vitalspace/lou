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

/// Smallest canonical array index >= `from` present as a data property
/// anywhere in the prototype chain, or null. Lets materialization skip
/// enormous absent stretches instead of appending billions of holes.
fn nextPresentIndex(obj: *const Ast.ObjectValue, from: usize) ?usize {
    var best: ?usize = null;
    var cur: ?*const Ast.ObjectValue = obj;
    while (cur) |o| {
        var it = o.properties.map.iterator();
        while (it.next()) |entry| {
            const k = entry.key_ptr.*;
            if (k.len == 0 or k.len > 10) continue;
            if (k.len > 1 and k[0] == '0') continue;
            var all_digits = true;
            for (k) |ch| {
                if (!std.ascii.isDigit(ch)) {
                    all_digits = false;
                    break;
                }
            }
            if (!all_digits) continue;
            const idx = std.fmt.parseInt(usize, k, 10) catch continue;
            if (idx >= from and (best == null or idx < best.?)) best = idx;
        }
        cur = o.prototype;
    }
    return best;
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
            while (i < len) {
                const key = std.fmt.bufPrint(&key_buf, "{d}", .{i}) catch break;
                if (dataProperty(obj, key)) |v| {
                    arr.elements.append(env.allocator, v) catch {};
                    i += 1;
                    continue;
                }
                const nxt = nextPresentIndex(obj, i + 1) orelse len;
                const gap = nxt - i;
                if (gap > 65536) {
                    // Enormous absent stretch: stop materializing here.
                    // Lazily-indexed callers (see getAtPresent) continue
                    // from the sparse source directly.
                    break;
                }
                var g: usize = 0;
                while (g < @min(gap, len - i)) : (g += 1) {
                    arr.elements.append(env.allocator, .{ .hole = {} }) catch {};
                }
                i += @min(gap, len - i);
            }
            return arr;
        },
        else => return null,
    }
}

/// Lazy indexed access for sparse array-likes: returns the value at
/// `index` for `source` when it exceeds the (possibly truncated)
/// materialized array. Used by read-only Array.prototype methods so a
/// {length: 4294967296} object completes without dense iteration.
pub fn getAtPresent(env: *Types.Environment, source: Types.Value, index: usize) Types.Value {
    return switch (source) {
        .js_object => |obj| blk: {
            if (obj.properties.get("@@type")) |tag| {
                if (tag == .string and std.mem.eql(u8, tag.string, "String")) {
                    if (obj.properties.get("@@primitive")) |prim| {
                        if (prim == .string) break :blk getAtPresent(env, prim, index);
                    }
                }
            }
            var buf: [32]u8 = undefined;
            const key = std.fmt.bufPrint(&buf, "{d}", .{index}) catch break :blk .{ .void = {} };
            break :blk dataProperty(obj, key) orelse .{ .hole = {} };
        },
        .string => |str| blk: {
            var i: usize = 0;
            var n: usize = 0;
            while (i < str.len) {
                const blen = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
                if (n == index) break :blk .{ .string = str[i .. i + blen] };
                n += 1;
                i += blen;
            }
            break :blk .{ .hole = {} };
        },
        else => .{ .hole = {} },
    };
}

/// Declared length of an array-like source (no materialization).
pub fn sourceLength(source: Types.Value) usize {
    return switch (source) {
        .array => |a| a.elements.items.len,
        .string => |s| blk: {
            var n: usize = 0;
            var i: usize = 0;
            while (i < s.len) {
                i += std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
                n += 1;
            }
            break :blk n;
        },
        .js_object => |obj| lengthOf(obj),
        else => 0,
    };
}

/// Live ES HasProperty for an integer index on any array-like source
/// (dense array, plain object, string, or String wrapper). Unlike
/// `presentIndices` (a snapshot), this re-checks the prototype chain
/// each call, so properties added during iteration are observed.
/// Typed arrays and other managed values report via their length.
pub fn hasPresent(env: *Types.Environment, source: Types.Value, index: usize) bool {
    if (source == .array or source == .string or source == .js_object) {
        const ocHasIndexEnv = @import("../../evaluator.zig").ocHasIndexEnv;
        return ocHasIndexEnv(source, index, env);
    }
    return false;
}

/// Live indexed read (Get) for any array-like source. Returns `.hole`
/// when the index is absent, mirroring `getAtPresent` semantics.
pub fn getPresent(env: *Types.Environment, source: Types.Value, index: usize) Types.Value {
    if (!hasPresent(env, source, index)) return .{ .hole = {} };
    const ocIndex = @import("../../evaluator.zig").ocIndex;
    return ocIndex(source, .{ .integer = @intCast(index) }, env) catch .{ .hole = {} };
}

/// Sorted present canonical indices of an array-like object (data
/// properties only), in ascending order. Lets search methods iterate
/// present elements instead of the full declared length.
pub fn presentIndices(env: *Types.Environment, source: Types.Value) ?[]usize {
    if (source != .js_object) return null;
    const obj = source.js_object;
    var list = std.ArrayList(usize).empty;
    errdefer list.deinit(env.allocator);
    var cur: ?*const Ast.ObjectValue = obj;
    const len = lengthOf(obj);
    var seen = std.StringHashMapUnmanaged(void).empty;
    defer seen.deinit(env.allocator);
    while (cur) |o| {
        var it = o.properties.map.iterator();
        while (it.next()) |entry| {
            const k = entry.key_ptr.*;
            if (k.len == 0 or k.len > 10) continue;
            if (k.len > 1 and k[0] == '0') continue;
            if (seen.contains(k)) continue;
            seen.put(env.allocator, k, {}) catch continue;
            var all_digits = true;
            for (k) |ch| {
                if (!std.ascii.isDigit(ch)) {
                    all_digits = false;
                    break;
                }
            }
            if (!all_digits) continue;
            const idx = std.fmt.parseInt(usize, k, 10) catch continue;
            if (idx < len) list.append(env.allocator, idx) catch continue;
        }
        cur = o.prototype;
    }
    const items = list.toOwnedSlice(env.allocator) catch return null;
    std.mem.sort(usize, items, {}, struct {
        fn lt(_: void, a: usize, b: usize) bool {
            return a < b;
        }
    }.lt);
    return items;
}
