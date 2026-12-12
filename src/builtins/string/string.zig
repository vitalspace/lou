const std = @import("std");
const Types = @import("../../types/types.zig");
const ToUpper = @import("toUpperCase.zig").ToUpper;
const ToLower = @import("toLowerCase.zig").ToLower;
const ToLocaleUpper = @import("toLocaleUpperCase.zig").ToLocaleUpper;
const ToLocaleLower = @import("toLocaleLowerCase.zig").ToLocaleLower;
const ToString = @import("toString.zig").ToString;
const ToWellFormed = @import("toWellFormed.zig").ToWellFormed;
const Trim = @import("trim.zig").Trim;
const TrimEnd = @import("trimEnd.zig").TrimEnd;
const TrimStart = @import("trimStart.zig").TrimStart;
const ValueOf = @import("valueOf.zig").ValueOf;
const Substr = @import("substr.zig").Substr;
const Substring = @import("substring.zig").Substring;
const At = @import("at.zig").At;
const CharAt = @import("charAt.zig").CharAt;
const CharCodeAt = @import("charCodeAt.zig").CharCodeAt;
const CodePointAt = @import("codePointAt.zig").CodePointAt;
const Concat = @import("concat.zig").Concat;
const EndsWith = @import("endsWith.zig").EndsWith;
const Includes = @import("includes.zig").Includes;
const IndexOf = @import("indexOf.zig").IndexOf;
const IsWellFormed = @import("isWellFormed.zig").IsWellFormed;
const LastIndexOf = @import("lastIndexOf.zig").LastIndexOf;
const LocaleCompare = @import("localeCompare.zig").LocaleCompare;
const Match = @import("match.zig").Match;
const MatchAll = @import("matchAll.zig").MatchAll;
const Normalize = @import("normalize.zig").Normalize;
const PadEnd = @import("padEnd.zig").PadEnd;
const PadStart = @import("padStart.zig").PadStart;
const Repeat = @import("repeat.zig").Repeat;
const Replace = @import("replace.zig").Replace;
const ReplaceAll = @import("replaceAll.zig").ReplaceAll;
const Search = @import("search.zig").Search;
const Slice = @import("slice.zig").Slice;
const Split = @import("split.zig").Split;
const StartsWith = @import("startsWith.zig").StartsWith;
const Raw = @import("raw.zig").Raw;
const typedArrayMod = @import("../typedarray.zig");
const coercion = @import("../../coercion.zig");
const throwError = @import("../error.zig").throwError;

/// Create a String wrapper js_object for `new String(value)`. The wrapper
/// carries the primitive in `@@primitive`, inherits from `String.prototype`
/// and exposes `length` like the String exotic object.
pub fn makeStringWrapper(env: *Types.Environment, v: Types.Value) !?Types.Value {
    if (v != .string) return null;
    const proto = env.getBuiltinPrototype("String") orelse env.objectPrototype();
    const obj = try Types.ObjectValue.initWithProto(env.allocator, proto);
    errdefer obj.deinit();
    try obj.slotSet("@@type", .{ .string = "String" });
    try obj.slotSet("@@primitive", v);
    try obj.properties.put("length", .{ .integer = @as(i64, @intCast(Types.utf16Length(v.string))) });
    try env.objects.append(env.allocator, obj);
    return Types.Value{ .js_object = obj };
}

pub fn StringConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) {
        const s = env.allocator.dupe(u8, "") catch return .{ .value = .{ .void = {} } };
        env.owned_strings.append(env.allocator, s) catch {};
        return .{ .value = .{ .string = s } };
    }
    return .{ .value = valueToString(env, args[0]) };
}

/// Convert a Value to its JS string representation (ES ToString).
/// BigInt is rendered without the trailing 'n' (unlike console.log / valToStr).
fn valueToString(env: *Types.Environment, v: Types.Value) Types.Value {
    if (typedArrayMod.isTypedArray(v)) {
        if (typedArrayMod.callMethod(v, "toString", &.{}, env) catch null) |result| return result;
    }
    switch (v) {
        .string => |s| return .{ .string = s },
        .integer => |i| {
            var buf: [32]u8 = undefined;
            const w = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return .{ .void = {} };
            const s = env.allocator.dupe(u8, buf[0..w.len]) catch return .{ .void = {} };
            env.owned_strings.append(env.allocator, s) catch {};
            return .{ .string = s };
        },
        .float => |f| {
            if (std.math.isNan(f)) return .{ .string = "NaN" };
            if (std.math.isInf(f)) return .{ .string = if (f > 0) "Infinity" else "-Infinity" };
            var buf = std.ArrayList(u8).empty;
            defer buf.deinit(env.allocator);
            coercion.appendNumber(env.allocator, &buf, f) catch return .{ .void = {} };
            const s = buf.toOwnedSlice(env.allocator) catch return .{ .void = {} };
            env.owned_strings.append(env.allocator, s) catch {};
            return .{ .string = s };
        },
        .big_int => |b| {
            // BigInt without the trailing 'n' (unlike console.log / valToStr)
            const digits = b.toString(env.allocator) catch return .{ .void = {} };
            defer env.allocator.free(digits);
            const s = env.allocator.dupe(u8, digits) catch return .{ .void = {} };
            env.owned_strings.append(env.allocator, s) catch {};
            return .{ .string = s };
        },
        .boolean => |b| return .{ .string = if (b) "true" else "false" },
        .void, .hole => return .{ .string = "undefined" },
        .null => return .{ .string = "null" },
        .symbol => |sym| {
            if (sym.description.len > 0) {
                const prefix = "Symbol(";
                const suffix = ")";
                const total = prefix.len + sym.description.len + suffix.len;
                const buf = env.allocator.alloc(u8, total) catch return .{ .void = {} };
                @memcpy(buf[0..prefix.len], prefix);
                @memcpy(buf[prefix.len..][0..sym.description.len], sym.description);
                @memcpy(buf[prefix.len + sym.description.len ..][0..suffix.len], suffix);
                env.owned_strings.append(env.allocator, buf) catch {};
                return .{ .string = buf };
            }
            return .{ .string = "Symbol()" };
        },
        .array, .js_object, .function, .closure, .generator => {
            // ToPrimitive with the string hint, then ToString of the
            // resulting primitive (@@toPrimitive / toString / valueOf,
            // array join semantics, function source text).
            const evaluator = @import("../../evaluator.zig");
            const prim = evaluator.toPrimitiveStringHint(v, env) catch return .{ .void = {} };
            if (prim == .symbol) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
                return .{ .void = {} };
            }
            return valueToString(env, prim);
        },
        .regexp => |re| {
            var buf = std.ArrayList(u8).initCapacity(env.allocator, re.pattern.len + 8) catch return .{ .void = {} };
            defer buf.deinit(env.allocator);
            buf.append(env.allocator, '/') catch return .{ .void = {} };
            buf.appendSlice(env.allocator, re.pattern) catch return .{ .void = {} };
            buf.append(env.allocator, '/') catch return .{ .void = {} };
            const flags = [_]struct { on: bool, ch: u8 }{
                .{ .on = re.has_indices, .ch = 'd' },
                .{ .on = re.global, .ch = 'g' },
                .{ .on = re.ignore_case, .ch = 'i' },
                .{ .on = re.multiline, .ch = 'm' },
                .{ .on = re.dot_all, .ch = 's' },
                .{ .on = re.unicode, .ch = 'u' },
                .{ .on = re.unicode_sets, .ch = 'v' },
                .{ .on = re.sticky, .ch = 'y' },
            };
            for (flags) |flag| {
                if (flag.on) buf.append(env.allocator, flag.ch) catch return .{ .void = {} };
            }
            const s = env.allocator.dupe(u8, buf.items) catch return .{ .void = {} };
            env.owned_strings.append(env.allocator, s) catch {};
            return .{ .string = s };
        },
        else => return .{ .string = "[object]" },
    }
}

test "String constructor coerces primitives" {
    var env = try Types.Environment.init(testing.allocator, null);
    defer env.deinit();

    var int_args = [_]Types.Value{.{ .integer = 42 }};
    const int_res = StringConstructor(&int_args, &env);
    try testing.expectEqualStrings("42", int_res.value.string);

    var null_args = [_]Types.Value{.{ .null = {} }};
    const null_res = StringConstructor(&null_args, &env);
    try testing.expectEqualStrings("null", null_res.value.string);
}

test "String constructor joins arrays with holes as empty" {
    var env = try Types.Environment.init(testing.allocator, null);
    defer env.deinit();

    const arr = try Types.ArrayObject.init(testing.allocator);
    defer arr.deinit();
    try arr.elements.append(testing.allocator, .{ .integer = 1 });
    try arr.elements.append(testing.allocator, .{ .integer = 2 });
    try arr.elements.append(testing.allocator, .{ .hole = {} });
    try arr.elements.append(testing.allocator, .{ .integer = 4 });
    try arr.elements.append(testing.allocator, .{ .integer = 5 });

    var args = [_]Types.Value{.{ .array = arr }};
    const res = StringConstructor(&args, &env);
    try testing.expectEqualStrings("1,2,,4,5", res.value.string);
}

test "String constructor renders symbols without throwing" {
    var env = try Types.Environment.init(testing.allocator, null);
    defer env.deinit();

    const sym = try Types.SymbolValue.init(testing.allocator, 1, "x");
    defer sym.deinit();
    var args = [_]Types.Value{.{ .symbol = sym }};
    const res = StringConstructor(&args, &env);
    try testing.expectEqualStrings("Symbol(x)", res.value.string);
}
pub const STRING_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "toUpperCase", .func = ToUpper },
    .{ .name = "toLocaleUpperCase", .func = ToLocaleUpper },
    .{ .name = "toLocaleLowerCase", .func = ToLocaleLower },
    .{ .name = "toLowerCase", .func = ToLower },
    .{ .name = "toString", .func = ToString },
    .{ .name = "toWellFormed", .func = ToWellFormed },
    .{ .name = "trim", .func = Trim },
    .{ .name = "trimEnd", .func = TrimEnd },
    .{ .name = "trimStart", .func = TrimStart },
    .{ .name = "trimLeft", .func = TrimStart },
    .{ .name = "trimRight", .func = TrimEnd },
    .{ .name = "anchor", .func = Anchor },
    .{ .name = "big", .func = Big },
    .{ .name = "blink", .func = Blink },
    .{ .name = "bold", .func = Bold },
    .{ .name = "fixed", .func = Fixed },
    .{ .name = "italics", .func = Italics },
    .{ .name = "small", .func = Small },
    .{ .name = "strike", .func = Strike },
    .{ .name = "sub", .func = Sub },
    .{ .name = "sup", .func = Sup },
    .{ .name = "fontcolor", .func = Fontcolor },
    .{ .name = "fontsize", .func = Fontsize },
    .{ .name = "link", .func = Link },
    .{ .name = "valueOf", .func = ValueOf },
    .{ .name = "substr", .func = Substr },
    .{ .name = "substring", .func = Substring },
    .{ .name = "at", .func = At },
    .{ .name = "charAt", .func = CharAt },
    .{ .name = "charCodeAt", .func = CharCodeAt },
    .{ .name = "codePointAt", .func = CodePointAt },
    .{ .name = "concat", .func = Concat },
    .{ .name = "endsWith", .func = EndsWith },
    .{ .name = "includes", .func = Includes },
    .{ .name = "indexOf", .func = IndexOf },
    .{ .name = "isWellFormed", .func = IsWellFormed },
    .{ .name = "lastIndexOf", .func = LastIndexOf },
    .{ .name = "localeCompare", .func = LocaleCompare },
    .{ .name = "match", .func = Match },
    .{ .name = "matchAll", .func = MatchAll },
    .{ .name = "normalize", .func = Normalize },
    .{ .name = "padEnd", .func = PadEnd },
    .{ .name = "padStart", .func = PadStart },
    .{ .name = "repeat", .func = Repeat },
    .{ .name = "replace", .func = Replace },
    .{ .name = "replaceAll", .func = ReplaceAll },
    .{ .name = "search", .func = Search },
    .{ .name = "slice", .func = Slice },
    .{ .name = "split", .func = Split },
    .{ .name = "startsWith", .func = StartsWith },
};

const testing = std.testing;

/// ToNumber for the numeric argument conversions below (no objects with
/// valueOf — plain coercion is enough for the common cases).
fn staticToNumber(v: Types.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) 1 else 0,
        .null => 0,
        .string => |s| std.fmt.parseFloat(f64, std.mem.trim(u8, s, " \t\n\r")) catch std.math.nan(f64),
        else => std.math.nan(f64),
    };
}

fn appendUtf8Codepoint(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, cp: u21) void {
    var tmp: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(cp, &tmp) catch return;
    buf.appendSlice(allocator, tmp[0..len]) catch {};
}

/// `String.fromCodePoint(...codePoints)`.
pub fn FromCodePoint(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(env.allocator);
    for (args) |arg| {
        const n = staticToNumber(arg);
        const valid = !std.math.isNan(n) and !std.math.isInf(n) and n == @trunc(n) and n >= 0 and n <= 0x10FFFF;
        if (!valid) {
            const msg = switch (arg) {
                .integer => |i| std.fmt.allocPrint(env.allocator, "Invalid code point {d}", .{i}) catch std.fmt.allocPrint(env.allocator, "Invalid code point", .{}) catch return .{ .value = .{ .void = {} } },
                else => std.fmt.allocPrint(env.allocator, "Invalid code point {d}", .{n}) catch return .{ .value = .{ .void = {} } },
            };
            defer env.allocator.free(msg);
            _ = throwError(env, "RangeError", .{ .string = msg });
            return .{ .value = .{ .void = {} } };
        }
        appendUtf8Codepoint(&buf, env.allocator, @intFromFloat(n));
    }
    const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, result) catch {};
    return .{ .value = .{ .string = result } };
}

/// `String.fromCharCode(...codes)` — each argument is converted with
/// ToUint16; surrogate pairs combine into one code point.
pub fn FromCharCode(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    var units = std.ArrayList(u16).empty;
    defer units.deinit(env.allocator);
    for (args) |arg| {
        const n = staticToNumber(arg);
        var unit: u16 = 0;
        if (!std.math.isNan(n) and !std.math.isInf(n)) {
            const m = @mod(@trunc(n), 65536.0);
            unit = @intFromFloat(if (m < 0) m + 65536.0 else m);
        }
        units.append(env.allocator, unit) catch {};
    }
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(env.allocator);
    var i: usize = 0;
    while (i < units.items.len) {
        const u = units.items[i];
        if (u >= 0xD800 and u <= 0xDBFF and i + 1 < units.items.len) {
            const lo = units.items[i + 1];
            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                const cp: u21 = 0x10000 + ((@as(u21, u - 0xD800) << 10) | (lo - 0xDC00));
                appendUtf8Codepoint(&buf, env.allocator, cp);
                i += 2;
                continue;
            }
        }
        if (u < 0x80) {
            buf.append(env.allocator, @intCast(u)) catch {};
        } else if (u < 0x800) {
            buf.append(env.allocator, 0xC0 | @as(u8, @intCast(u >> 6))) catch {};
            buf.append(env.allocator, 0x80 | @as(u8, @intCast(u & 0x3F))) catch {};
        } else {
            // Includes lone surrogates, encoded WTF-8 style (CESU-8),
            // matching how JS strings surface unpaired units.
            buf.append(env.allocator, 0xE0 | @as(u8, @intCast(u >> 12))) catch {};
            buf.append(env.allocator, 0x80 | @as(u8, @intCast((u >> 6) & 0x3F))) catch {};
            buf.append(env.allocator, 0x80 | @as(u8, @intCast(u & 0x3F))) catch {};
        }
        i += 1;
    }
    const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, result) catch {};
    return .{ .value = .{ .string = result } };
}

/// Receiver string for the Annex B HTML wrapper methods: ToString(this)
/// with RequireObjectCoercible. Returns null (after throwing) on
/// null/undefined/symbol receivers.
fn htmlReceiver(env: *Types.Environment, args: []Types.Value, method: []const u8) ?[]const u8 {
    if (args.len < 1 or args[0] == .null or args[0] == .void) {
        const msg = std.fmt.allocPrint(env.allocator, "String.prototype.{s} called on null or undefined", .{method}) catch {
            _ = throwError(env, "TypeError", .{ .string = "called on null or undefined" });
            return null;
        };
        env.owned_strings.append(env.allocator, msg) catch {};
        _ = throwError(env, "TypeError", .{ .string = msg });
        return null;
    }
    if (args[0] == .symbol) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
        return null;
    }
    const v = valueToString(env, args[0]);
    return if (v == .string) v.string else null;
}

fn htmlWrap(env: *Types.Environment, args: []Types.Value, method: []const u8, open: []const u8, close: []const u8) Types.BuiltinResult {
    const s = htmlReceiver(env, args, method) orelse return .{ .value = .{ .void = {} } };
    const buf = std.fmt.allocPrint(env.allocator, "{s}{s}{s}", .{ open, s, close }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, buf) catch {};
    return .{ .value = .{ .string = buf } };
}

fn htmlWrapAttr(env: *Types.Environment, args: []Types.Value, method: []const u8, tag: []const u8, attr: []const u8) Types.BuiltinResult {
    const s = htmlReceiver(env, args, method) orelse return .{ .value = .{ .void = {} } };
    const raw_attr: []const u8 = blk: {
        if (args.len < 2) break :blk "undefined";
        if (args[1] == .symbol) {
            _ = throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
            return .{ .value = .{ .void = {} } };
        }
        const v = valueToString(env, args[1]);
        break :blk if (v == .string) v.string else "undefined";
    };
    var escaped = std.ArrayList(u8).empty;
    defer escaped.deinit(env.allocator);
    var i: usize = 0;
    while (i < raw_attr.len) {
        if (raw_attr[i] == '"') {
            escaped.appendSlice(env.allocator, "&quot;") catch {};
        } else {
            escaped.append(env.allocator, raw_attr[i]) catch {};
        }
        i += 1;
    }
    const buf = std.fmt.allocPrint(env.allocator, "<{s} {s}=\"{s}\">{s}</{s}>", .{ tag, attr, escaped.items, s, tag }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, buf) catch {};
    return .{ .value = .{ .string = buf } };
}

pub fn Anchor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrapAttr(env, args, "anchor", "a", "name");
}
pub fn Big(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "big", "<big>", "</big>");
}
pub fn Blink(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "blink", "<blink>", "</blink>");
}
pub fn Bold(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "bold", "<b>", "</b>");
}
pub fn Fixed(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "fixed", "<tt>", "</tt>");
}
pub fn Italics(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "italics", "<i>", "</i>");
}
pub fn Small(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "small", "<small>", "</small>");
}
pub fn Strike(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "strike", "<strike>", "</strike>");
}
pub fn Sub(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "sub", "<sub>", "</sub>");
}
pub fn Sup(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrap(env, args, "sup", "<sup>", "</sup>");
}
pub fn Fontcolor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrapAttr(env, args, "fontcolor", "font", "color");
}
pub fn Fontsize(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrapAttr(env, args, "fontsize", "font", "size");
}
pub fn Link(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return htmlWrapAttr(env, args, "link", "a", "href");
}

pub const STRING_OBJECT = Types.BuiltinObjectImpl{
    .name = "String",
    .methods = &STRING_METHODS,
    .statics = &.{
        .{ .name = "raw", .func = Raw, .length = 1 },
        .{ .name = "fromCharCode", .func = FromCharCode, .length = 1 },
        .{ .name = "fromCodePoint", .func = FromCodePoint, .length = 1 },
    },
};
