const std = @import("std");
const ast = @import("ast.zig");
const Value = ast.Value;

/// ECMAScript `ToNumber` applied to a String (StringNumericLiteral).
///
/// Handles the empty/whitespace string (0), `Infinity`, hex/binary/octal
/// literals and decimal literals; anything else is NaN.
pub fn stringToNumber(s: []const u8) f64 {
    const trimmed = std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
    if (trimmed.len == 0) return 0.0;
    if (std.ascii.eqlIgnoreCase(trimmed, "Infinity")) return std.math.inf(f64);
    if (std.ascii.eqlIgnoreCase(trimmed, "-Infinity")) return -std.math.inf(f64);
    if (std.ascii.eqlIgnoreCase(trimmed, "+Infinity")) return std.math.inf(f64);

    var body = trimmed;
    const signed = body.len > 0 and (body[0] == '+' or body[0] == '-');
    if (signed) body = body[1..];

    // Hex/binary/octal literals are unsigned in ECMAScript: "-0x10" is NaN.
    if (body.len > 2 and body[0] == '0') {
        const radix: u8 = switch (body[1]) {
            'x', 'X' => 16,
            'b', 'B' => 2,
            'o', 'O' => 8,
            else => 0,
        };
        if (radix != 0) {
            if (signed) return std.math.nan(f64);
            const parsed = std.fmt.parseInt(u64, body[2..], radix) catch return std.math.nan(f64);
            return @floatFromInt(parsed);
        }
    }

    return std.fmt.parseFloat(f64, trimmed) catch std.math.nan(f64);
}

/// Numeric value of a `Date` object (`valueOf`), used by ToNumber coercion.
/// Returns null for anything that is not a js_object tagged `@@type=Date`.
pub fn dateTimestamp(value: Value) ?f64 {
    if (value != .js_object) return null;
    const obj = value.js_object;
    const tag = obj.slotGet("@@type") orelse return null;
    if (tag != .string or !std.mem.eql(u8, tag.string, "Date")) return null;
    const ts = obj.slotGet("@@timestampMs") orelse return null;
    return switch (ts) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

/// Append the ECMAScript `ToString` representation of a primitive value.
pub fn appendToString(
    allocator: std.mem.Allocator,
    buf: *std.ArrayList(u8),
    v: Value,
) !void {
    switch (v) {
        .string => |s| try buf.appendSlice(allocator, s),
        .integer => |i| {
            var tmp: [32]u8 = undefined;
            const w = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch return error.OutOfMemory;
            try buf.appendSlice(allocator, w);
        },
        .float => |f| try appendNumber(allocator, buf, f),
        .big_int => |b| {
            const digits = b.toString(allocator) catch return error.OutOfMemory;
            defer allocator.free(digits);
            try buf.appendSlice(allocator, digits);
        },
        .boolean => |b| try buf.appendSlice(allocator, if (b) "true" else "false"),
        .null => try buf.appendSlice(allocator, "null"),
        .void, .hole => try buf.appendSlice(allocator, "undefined"),
        .array => |arr| {
            for (arr.elements.items, 0..) |element, i| {
                if (i > 0) try buf.appendSlice(allocator, ",");
                // Array.prototype.join renders null/undefined/holes as empty.
                switch (element) {
                    .null, .void, .hole => {},
                    else => try appendToString(allocator, buf, element),
                }
            }
        },
        .js_object => |obj| {
            // Primitive wrappers (new String/Number/Boolean) coerce through
            // the primitive they carry.
            if (obj.slotGet("@@primitive")) |prim| {
                switch (prim) {
                    .string, .integer, .float, .boolean, .big_int, .null, .void => {
                        try appendToString(allocator, buf, prim);
                        return;
                    },
                    else => {},
                }
            }
            if (obj.properties.get("toString")) |ts| {
                if (ts == .string) {
                    try buf.appendSlice(allocator, ts.string);
                    return;
                }
            }
            try buf.appendSlice(allocator, "[object Object]");
        },
        .object, .regexp => try buf.appendSlice(allocator, "[object Object]"),
        else => try buf.appendSlice(allocator, "[object Object]"),
    }
}

pub fn appendNumber(allocator: std.mem.Allocator, buf: *std.ArrayList(u8), f: f64) !void {
    if (std.math.isNan(f)) {
        try buf.appendSlice(allocator, "NaN");
        return;
    }
    if (std.math.isInf(f)) {
        try buf.appendSlice(allocator, if (f > 0) "Infinity" else "-Infinity");
        return;
    }
    if (f == 0) {
        try buf.appendSlice(allocator, "0");
        return;
    }
    // ECMAScript Number::toString: shortest digits via Zig's scientific
    // format, then the spec notation rules (plain decimal for
    // -6 < n <= 21, exponential otherwise). Formatting with {d} would
    // expand 1e308 to 309 digits and overflow any fixed buffer.
    const neg = f < 0;
    const af = if (neg) -f else f;
    var tmp: [64]u8 = undefined;
    const sci = std.fmt.bufPrint(&tmp, "{e}", .{af}) catch return error.OutOfMemory;
    const epos = std.mem.indexOfScalar(u8, sci, 'e') orelse return error.OutOfMemory;
    const exp10 = std.fmt.parseInt(i32, sci[epos + 1 ..], 10) catch return error.OutOfMemory;
    var digits_buf: [32]u8 = undefined;
    var k: usize = 0;
    for (sci[0..epos]) |ch| {
        if (ch == '.') continue;
        digits_buf[k] = ch;
        k += 1;
    }
    while (k > 1 and digits_buf[k - 1] == '0') k -= 1;
    const digits = digits_buf[0..k];
    const n: i32 = exp10 + 1; // decimal point position: value = digits * 10^(n-k)
    if (neg) try buf.append(allocator, '-');
    if (n >= 0 and k <= @as(usize, @intCast(n)) and n <= 21) {
        try buf.appendSlice(allocator, digits);
        var zeros: i32 = n - @as(i32, @intCast(k));
        while (zeros > 0) : (zeros -= 1) try buf.append(allocator, '0');
    } else if (n > 0 and n <= 21) {
        const ni: usize = @intCast(n);
        try buf.appendSlice(allocator, digits[0..ni]);
        try buf.append(allocator, '.');
        try buf.appendSlice(allocator, digits[ni..]);
    } else if (n > -6 and n <= 0) {
        try buf.appendSlice(allocator, "0.");
        var zeros: i32 = -n;
        while (zeros > 0) : (zeros -= 1) try buf.append(allocator, '0');
        try buf.appendSlice(allocator, digits);
    } else {
        if (k == 1) {
            try buf.appendSlice(allocator, digits);
        } else {
            try buf.append(allocator, digits[0]);
            try buf.append(allocator, '.');
            try buf.appendSlice(allocator, digits[1..]);
        }
        try buf.append(allocator, 'e');
        const e_exp = n - 1;
        if (e_exp >= 0) try buf.append(allocator, '+');
        var ebuf: [16]u8 = undefined;
        const es = std.fmt.bufPrint(&ebuf, "{d}", .{e_exp}) catch return error.OutOfMemory;
        try buf.appendSlice(allocator, es);
    }
}

/// Owned ECMAScript `ToString` representation of a value. The caller owns
/// the returned slice.
pub fn toStringValue(allocator: std.mem.Allocator, v: Value) ?[]u8 {
    var buf = std.ArrayList(u8).initCapacity(allocator, 16) catch return null;
    errdefer buf.deinit(allocator);
    appendToString(allocator, &buf, v) catch {
        buf.deinit(allocator);
        return null;
    };
    return buf.toOwnedSlice(allocator) catch null;
}

/// Whether the value is an Object for `==` purposes (needs ToPrimitive).
pub fn isObjectLike(v: Value) bool {
    return switch (v) {
        .array, .js_object, .object, .regexp => true,
        else => false,
    };
}

/// ECMAScript `ToPrimitive(value, default)` for `==` when the value is an
/// Object and the other side is primitive. Arrays go through `join`, plain
/// objects through `toString` when it is a string, else `[object Object]`.
/// Returns an owned string, or null when no conversion applies.
pub fn toPrimitiveString(allocator: std.mem.Allocator, v: Value) ?[]u8 {
    if (!isObjectLike(v)) return null;
    var buf = std.ArrayList(u8).initCapacity(allocator, 16) catch return null;
    errdefer buf.deinit(allocator);
    appendToString(allocator, &buf, v) catch {
        buf.deinit(allocator);
        return null;
    };
    return buf.toOwnedSlice(allocator) catch null;
}

test "stringToNumber - empty and whitespace are zero" {
    try std.testing.expectEqual(@as(f64, 0), stringToNumber(""));
    try std.testing.expectEqual(@as(f64, 0), stringToNumber("  \t"));
}

test "stringToNumber - numeric literals" {
    try std.testing.expectEqual(@as(f64, 42), stringToNumber("42"));
    try std.testing.expectEqual(@as(f64, 16), stringToNumber("0x10"));
    try std.testing.expectEqual(@as(f64, 0.5), stringToNumber(".5"));
    try std.testing.expect(std.math.isNan(stringToNumber("abc")));
}

test "appendToString - array join semantics" {
    const allocator = std.testing.allocator;
    const elements = try allocator.alloc(Value, 2);
    defer allocator.free(elements);
    elements[0] = .{ .integer = 1 };
    elements[1] = .{ .null = {} };
    var arr = try ast.ArrayObject.init(allocator);
    defer arr.deinit();
    arr.elements.appendSlice(allocator, elements) catch {};

    var buf = std.ArrayList(u8).initCapacity(allocator, 8) catch unreachable;
    defer buf.deinit(allocator);
    try appendToString(allocator, &buf, .{ .array = arr });
    try std.testing.expectEqualStrings("1,", buf.items);
}
