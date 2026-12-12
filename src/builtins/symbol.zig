const std = @import("std");
const Types = @import("../types/types.zig");
const objectPrototypeMod = @import("object/prototype.zig");
const throwError = @import("error.zig").throwError;

const Value = Types.Value;
const Environment = Types.Environment;
const BuiltinResult = Types.BuiltinResult;

const NAMESPACE_TAG = "SymbolNamespace";

const WELL_KNOWN = [_]Types.WellKnownSymbol{
    .iterator,
    .match,
    .replace,
    .search,
    .split,
    .hasInstance,
    .toPrimitive,
    .toStringTag,
    .species,
    .dispose,
    .asyncDispose,
    .asyncIterator,
    .unscopables,
    .matchAll,
    .isConcatSpreadable,
};

pub fn isSymbolNamespace(obj: *Types.ObjectValue) bool {
    const tag = obj.slotGet("@@native") orelse return false;
    return tag == .string and std.mem.eql(u8, tag.string, NAMESPACE_TAG);
}

fn throwType(env: *Environment, message: []const u8) BuiltinResult {
    _ = throwError(env, "TypeError", .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn ownedFormat(env: *Environment, comptime fmt: []const u8, args: anytype) ![]const u8 {
    const text = try std.fmt.allocPrint(env.allocator, fmt, args);
    try env.owned_strings.append(env.allocator, text);
    return text;
}

/// Abstract ToString for Symbol.for/description operands. Symbols are
/// rejected (ToString on a symbol throws), matching the spec.
fn valueToString(value: Value, env: *Environment) ![]const u8 {
    return switch (value) {
        .void => "undefined",
        .null => "null",
        .string => |s| s,
        .boolean => |b| if (b) "true" else "false",
        .integer => |i| ownedFormat(env, "{d}", .{i}),
        .float => |f| ownedFormat(env, "{d}", .{f}),
        .big_int => |b| blk: {
            const digits = b.toString(env.allocator) catch return error.UnsupportedSymbolDescription;
            defer env.allocator.free(digits);
            break :blk try ownedFormat(env, "{s}", .{digits});
        },
        .symbol => error.SymbolToString,
        else => error.UnsupportedSymbolDescription,
    };
}

/// `Symbol(description)`; calling with `new` is rejected by the evaluator.
pub fn SymbolConstructor(args: []Value, env: *Environment) BuiltinResult {
    var description: []const u8 = "";
    var description_defined = false;
    if (args.len > 0 and args[0] != .void) {
        description = valueToString(args[0], env) catch {
            if (args[0] == .symbol) return throwType(env, "Cannot convert a Symbol value to a string");
            return throwType(env, "Cannot convert value to a string");
        };
        description_defined = true;
    }
    const sym = env.createSymbol(description) catch return .{ .value = .{ .void = {} } };
    sym.description_defined = description_defined;
    return .{ .value = .{ .symbol = sym } };
}

fn stripReceiver(args: []Value) usize {
    if (args.len > 0 and args[0] == .js_object and isSymbolNamespace(args[0].js_object)) return 1;
    return 0;
}

pub fn SymbolFor(args: []Value, env: *Environment) BuiltinResult {
    const start = stripReceiver(args);
    const value: Value = if (start < args.len) args[start] else .{ .void = {} };
    const description = valueToString(value, env) catch {
        if (value == .symbol) return throwType(env, "Cannot convert a Symbol value to a string");
        return throwType(env, "Cannot convert value to a string");
    };
    const sym = env.getOrCreateRegisteredSymbol(description) catch return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .symbol = sym } };
}

pub fn SymbolKeyFor(args: []Value, env: *Environment) BuiltinResult {
    const start = stripReceiver(args);
    if (start >= args.len or args[start] != .symbol) {
        return throwType(env, "Symbol.keyFor requires a symbol");
    }
    if (env.getRegisteredSymbolKey(args[start].symbol)) |key| return .{ .value = .{ .string = key } };
    return .{ .value = .{ .void = {} } };
}

/// `Symbol.prototype.toString`. The receiver is prepended by the method
/// stub dispatcher, so args[0] is the symbol.
pub fn ToString(args: []Value, env: *Environment) BuiltinResult {
    const start = stripReceiver(args);
    if (start >= args.len or args[start] != .symbol) {
        return throwType(env, "Symbol.prototype.toString requires a symbol");
    }
    const sym = args[start].symbol;
    const text = if (sym.description_defined)
        std.fmt.allocPrint(env.allocator, "Symbol({s})", .{sym.description}) catch return .{ .value = .{ .void = {} } }
    else
        std.fmt.allocPrint(env.allocator, "Symbol()", .{}) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, text) catch {};
    return .{ .value = .{ .string = text } };
}

pub fn ValueOf(args: []Value, env: *Environment) BuiltinResult {
    const start = stripReceiver(args);
    if (start >= args.len or args[start] != .symbol) {
        return throwType(env, "Symbol.prototype.valueOf requires a symbol");
    }
    return .{ .value = args[start] };
}

const SYMBOL_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "for", .func = SymbolFor },
    .{ .name = "keyFor", .func = SymbolKeyFor },
    .{ .name = "toString", .func = ToString },
    .{ .name = "valueOf", .func = ValueOf },
};

pub const SYMBOL_OBJECT = Types.BuiltinObjectImpl{
    .name = "Symbol",
    .methods = &SYMBOL_METHODS,
};

/// Build the `Symbol` namespace object: well-known symbols plus the static
/// `for`/`keyFor` method stubs. `Symbol.prototype` is attached by main once
/// the shared prototype registry is ready.
pub fn initSymbolObject(env: *Environment) !*Types.ObjectValue {
    const allocator = env.allocator;
    const symbol_obj = try Types.ObjectValue.init(allocator);
    errdefer symbol_obj.deinit();
    try env.objects.append(allocator, symbol_obj);

    try symbol_obj.slotSet("@@native", .{ .string = NAMESPACE_TAG });
    try symbol_obj.slotSet("@@callable", .{ .boolean = true });
    try symbol_obj.properties.put("name", .{ .string = "Symbol" });
    try symbol_obj.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
    try symbol_obj.properties.put("length", .{ .integer = 0 });
    try symbol_obj.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });

    inline for (WELL_KNOWN) |wk| {
        const name = @tagName(wk);
        var display_buf: [64]u8 = undefined;
        const display = try std.fmt.bufPrint(&display_buf, "Symbol.{s}", .{name});
        const sym = try Types.SymbolValue.initWithKey(allocator, @intFromEnum(wk), display, name);
        errdefer sym.deinit();
        try env.symbols.append(allocator, sym);
        try symbol_obj.properties.put(name, .{ .symbol = sym });
    }

    const static_methods = [_][]const u8{ "for", "keyFor" };
    try objectPrototypeMod.addMethodStubs(allocator, symbol_obj, &env.objects, "Symbol", &static_methods);

    try env.setConstant("Symbol", .{ .js_object = symbol_obj });
    return symbol_obj;
}
