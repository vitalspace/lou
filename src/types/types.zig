const std = @import("std");

const rt = @import("runtime.zig");
const env = @import("../evaluator.zig");

pub const Value = rt.Value;
pub const BuiltinObject = rt.BuiltinObject;
pub const ArrayObject = rt.ArrayObject;
pub const ArrayIterator = rt.ArrayIterator;
pub const ObjectValue = rt.ObjectValue;
pub const ClosureValue = rt.ClosureValue;
pub const SymbolValue = rt.SymbolValue;
pub const WellKnownSymbol = rt.WellKnownSymbol;
pub const BigIntValue = rt.BigIntValue;
pub const RegExpValue = rt.RegExpValue;
pub const symbolPropertyName = rt.symbolPropertyName;
pub const utf16Length = rt.utf16Length;
pub const decodeUtf8At = rt.decodeUtf8At;
pub const BuiltinResult = rt.BuiltinResult;
pub const Environment = env.Environment;

pub const BuiltinFn = *const fn ([]Value, *Environment) BuiltinResult;

/// Declared `length` of builtin constructors, verified against Node.
/// Null for namespace objects (Math, JSON, Intl, ...) whose `length`
/// is undefined, and for constructors not listed here.
pub fn builtinConstructorLength(name: []const u8) ?i64 {
    if (std.mem.eql(u8, name, "Object")) return 1;
    if (std.mem.eql(u8, name, "Function")) return 1;
    if (std.mem.eql(u8, name, "Array")) return 1;
    if (std.mem.eql(u8, name, "Number")) return 1;
    if (std.mem.eql(u8, name, "Boolean")) return 1;
    if (std.mem.eql(u8, name, "String")) return 1;
    if (std.mem.eql(u8, name, "BigInt")) return 1;
    if (std.mem.eql(u8, name, "Symbol")) return 0;
    if (std.mem.eql(u8, name, "Date")) return 7;
    if (std.mem.eql(u8, name, "RegExp")) return 2;
    if (std.mem.eql(u8, name, "Error")) return 1;
    if (std.mem.eql(u8, name, "TypeError")) return 1;
    if (std.mem.eql(u8, name, "RangeError")) return 1;
    if (std.mem.eql(u8, name, "ReferenceError")) return 1;
    if (std.mem.eql(u8, name, "SyntaxError")) return 1;
    if (std.mem.eql(u8, name, "EvalError")) return 1;
    if (std.mem.eql(u8, name, "URIError")) return 1;
    if (std.mem.eql(u8, name, "AggregateError")) return 2;
    if (std.mem.eql(u8, name, "Map")) return 0;
    if (std.mem.eql(u8, name, "Set")) return 0;
    if (std.mem.eql(u8, name, "WeakMap")) return 0;
    if (std.mem.eql(u8, name, "WeakSet")) return 0;
    if (std.mem.eql(u8, name, "WeakRef")) return 1;
    if (std.mem.eql(u8, name, "FinalizationRegistry")) return 1;
    if (std.mem.eql(u8, name, "Promise")) return 1;
    if (std.mem.eql(u8, name, "Proxy")) return 2;
    if (std.mem.eql(u8, name, "ArrayBuffer")) return 1;
    if (std.mem.eql(u8, name, "SharedArrayBuffer")) return 1;
    if (std.mem.eql(u8, name, "DataView")) return 1;
    if (std.mem.eql(u8, name, "Int8Array")) return 3;
    if (std.mem.eql(u8, name, "Uint8Array")) return 3;
    if (std.mem.eql(u8, name, "Uint8ClampedArray")) return 3;
    if (std.mem.eql(u8, name, "Int16Array")) return 3;
    if (std.mem.eql(u8, name, "Uint16Array")) return 3;
    if (std.mem.eql(u8, name, "Int32Array")) return 3;
    if (std.mem.eql(u8, name, "Uint32Array")) return 3;
    if (std.mem.eql(u8, name, "Float32Array")) return 3;
    if (std.mem.eql(u8, name, "Float64Array")) return 3;
    if (std.mem.eql(u8, name, "Float16Array")) return 3;
    if (std.mem.eql(u8, name, "BigInt64Array")) return 3;
    if (std.mem.eql(u8, name, "BigUint64Array")) return 3;
    if (std.mem.eql(u8, name, "DisposableStack")) return 0;
    if (std.mem.eql(u8, name, "Iterator")) return 0;
    if (std.mem.eql(u8, name, "URL")) return 1;
    if (std.mem.eql(u8, name, "URLSearchParams")) return 0;
    if (std.mem.eql(u8, name, "TextEncoder")) return 0;
    if (std.mem.eql(u8, name, "TextDecoder")) return 0;
    if (std.mem.eql(u8, name, "Headers")) return 0;
    if (std.mem.eql(u8, name, "FormData")) return 0;
    if (std.mem.eql(u8, name, "Blob")) return 0;
    if (std.mem.eql(u8, name, "File")) return 2;
    if (std.mem.eql(u8, name, "AbortController")) return 0;
    if (std.mem.eql(u8, name, "AbortSignal")) return 0;
    if (std.mem.eql(u8, name, "Request")) return 1;
    if (std.mem.eql(u8, name, "Response")) return 0;
    if (std.mem.eql(u8, name, "WebSocket")) return 1;
    if (std.mem.eql(u8, name, "NumberFormat")) return 0;
    if (std.mem.eql(u8, name, "DateTimeFormat")) return 0;
    if (std.mem.eql(u8, name, "Collator")) return 0;
    if (std.mem.eql(u8, name, "PluralRules")) return 0;
    if (std.mem.eql(u8, name, "Segmenter")) return 0;
    if (std.mem.eql(u8, name, "RelativeTimeFormat")) return 0;
    if (std.mem.eql(u8, name, "ListFormat")) return 0;
    if (std.mem.eql(u8, name, "DisplayNames")) return 2;
    if (std.mem.eql(u8, name, "Locale")) return 1;
    if (std.mem.eql(u8, name, "DurationFormat")) return 0;
    if (std.mem.eql(u8, name, "SuppressedError")) return 3;
    if (std.mem.eql(u8, name, "AsyncDisposableStack")) return 0;
    return null;
}

/// Declared `length` of standalone global functions (`parseInt`, ...),
/// verified against Node. Null when unknown.
pub fn builtinFunctionLength(name: []const u8) ?u8 {
    const short = if (std.mem.lastIndexOfScalar(u8, name, '.')) |dot| name[dot + 1 ..] else name;
    const table = [_]struct { name: []const u8, length: u8 }{
        .{ .name = "parseInt", .length = 2 },
        .{ .name = "parseFloat", .length = 1 },
        .{ .name = "isNaN", .length = 1 },
        .{ .name = "isFinite", .length = 1 },
        .{ .name = "decodeURI", .length = 1 },
        .{ .name = "encodeURI", .length = 1 },
        .{ .name = "decodeURIComponent", .length = 1 },
        .{ .name = "encodeURIComponent", .length = 1 },
        .{ .name = "structuredClone", .length = 2 },
        .{ .name = "eval", .length = 1 },
        .{ .name = "fetch", .length = 1 },
        .{ .name = "btoa", .length = 1 },
        .{ .name = "atob", .length = 1 },
        .{ .name = "setTimeout", .length = 2 },
        .{ .name = "setInterval", .length = 2 },
        .{ .name = "setImmediate", .length = 1 },
        .{ .name = "clearTimeout", .length = 1 },
        .{ .name = "clearInterval", .length = 1 },
        .{ .name = "clearImmediate", .length = 1 },
        .{ .name = "queueMicrotask", .length = 1 },
        .{ .name = "require", .length = 1 },
        .{ .name = "nextTick", .length = 1 },
        .{ .name = "cwd", .length = 0 },
        .{ .name = "exit", .length = 1 },
    };
    for (table) |e| {
        if (std.mem.eql(u8, short, e.name)) return e.length;
    }
    if (builtinConstructorLength(short)) |declared| return @intCast(declared);
    return null;
}

/// Display `name` of a builtin method stub. Most methods report their
/// own name; a few report another function's name because they alias it
/// (`Set.prototype.keys` is the `values` function, `@@iterator` stubs
/// take the name of the method they alias, legacy `trimLeft`/`toGMTString`
/// report the modern name).
pub fn builtinMethodDisplayName(builtin: []const u8, method: []const u8) []const u8 {
    if (std.mem.eql(u8, method, "@@iterator")) {
        if (std.mem.eql(u8, builtin, "Map")) return "entries";
        if (std.mem.eql(u8, builtin, "String")) return "[Symbol.iterator]";
        if (std.mem.eql(u8, builtin, "Set") or std.mem.eql(u8, builtin, "TypedArray") or
            std.mem.endsWith(u8, builtin, "Array"))
        {
            return "values";
        }
        return "[Symbol.iterator]";
    }
    if (std.mem.eql(u8, builtin, "String") and std.mem.eql(u8, method, "trimLeft")) return "trimStart";
    if (std.mem.eql(u8, builtin, "String") and std.mem.eql(u8, method, "trimRight")) return "trimEnd";
    if (std.mem.eql(u8, builtin, "Date") and std.mem.eql(u8, method, "toGMTString")) return "toUTCString";
    if (std.mem.eql(u8, builtin, "Set") and std.mem.eql(u8, method, "keys")) return "values";
    return method;
}

/// Declared `length` of builtin methods, verified against Node.
/// Keyed by the registration builtin name plus the method name; the
/// by-name fallback covers methods whose length is unambiguous
/// (every `toString` taking no arguments, and so on).
pub fn builtinMethodLength(builtin: []const u8, method: []const u8) ?u8 {
    const Entry = struct { builtin: []const u8, method: []const u8, length: u8 };
    const table = [_]Entry{
        .{ .builtin = "Array", .method = "from", .length = 1 },
        .{ .builtin = "Array", .method = "fromAsync", .length = 1 },
        .{ .builtin = "Array", .method = "isArray", .length = 1 },
        .{ .builtin = "Array", .method = "of", .length = 0 },
        .{ .builtin = "ArrayBuffer", .method = "isView", .length = 1 },
        .{ .builtin = "ArrayBuffer", .method = "resize", .length = 1 },
        .{ .builtin = "ArrayBuffer", .method = "slice", .length = 2 },
        .{ .builtin = "ArrayBuffer", .method = "transfer", .length = 0 },
        .{ .builtin = "ArrayBuffer", .method = "transferToFixedLength", .length = 0 },
        .{ .builtin = "ArrayBufferPrototype", .method = "grow", .length = 1 },
        .{ .builtin = "ArrayBufferPrototype", .method = "resize", .length = 1 },
        .{ .builtin = "ArrayBufferPrototype", .method = "slice", .length = 2 },
        .{ .builtin = "ArrayBufferPrototype", .method = "transfer", .length = 0 },
        .{ .builtin = "ArrayBufferPrototype", .method = "transferToFixedLength", .length = 0 },
        .{ .builtin = "AsyncDisposableStack", .method = "adopt", .length = 2 },
        .{ .builtin = "AsyncDisposableStack", .method = "defer", .length = 1 },
        .{ .builtin = "AsyncDisposableStack", .method = "disposeAsync", .length = 0 },
        .{ .builtin = "AsyncDisposableStack", .method = "move", .length = 0 },
        .{ .builtin = "AsyncDisposableStack", .method = "use", .length = 1 },
        .{ .builtin = "Atomics", .method = "add", .length = 3 },
        .{ .builtin = "Atomics", .method = "and", .length = 3 },
        .{ .builtin = "Atomics", .method = "compareExchange", .length = 4 },
        .{ .builtin = "Atomics", .method = "exchange", .length = 3 },
        .{ .builtin = "Atomics", .method = "isLockFree", .length = 1 },
        .{ .builtin = "Atomics", .method = "load", .length = 2 },
        .{ .builtin = "Atomics", .method = "notify", .length = 3 },
        .{ .builtin = "Atomics", .method = "or", .length = 3 },
        .{ .builtin = "Atomics", .method = "pause", .length = 0 },
        .{ .builtin = "Atomics", .method = "store", .length = 3 },
        .{ .builtin = "Atomics", .method = "sub", .length = 3 },
        .{ .builtin = "Atomics", .method = "wait", .length = 4 },
        .{ .builtin = "Atomics", .method = "waitAsync", .length = 4 },
        .{ .builtin = "Atomics", .method = "xor", .length = 3 },
        .{ .builtin = "BigInt", .method = "asIntN", .length = 2 },
        .{ .builtin = "BigInt", .method = "asUintN", .length = 2 },
        .{ .builtin = "BigInt", .method = "toLocaleString", .length = 0 },
        .{ .builtin = "BigInt", .method = "toString", .length = 0 },
        .{ .builtin = "BigInt", .method = "valueOf", .length = 0 },
        .{ .builtin = "Boolean", .method = "toString", .length = 0 },
        .{ .builtin = "Boolean", .method = "valueOf", .length = 0 },
        .{ .builtin = "Collator", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Collator", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "DataView", .method = "getBigInt64", .length = 1 },
        .{ .builtin = "DataView", .method = "getBigUint64", .length = 1 },
        .{ .builtin = "DataView", .method = "getFloat16", .length = 1 },
        .{ .builtin = "DataView", .method = "getFloat32", .length = 1 },
        .{ .builtin = "DataView", .method = "getFloat64", .length = 1 },
        .{ .builtin = "DataView", .method = "getInt16", .length = 1 },
        .{ .builtin = "DataView", .method = "getInt32", .length = 1 },
        .{ .builtin = "DataView", .method = "getInt8", .length = 1 },
        .{ .builtin = "DataView", .method = "getUint16", .length = 1 },
        .{ .builtin = "DataView", .method = "getUint32", .length = 1 },
        .{ .builtin = "DataView", .method = "getUint8", .length = 1 },
        .{ .builtin = "DataView", .method = "setBigInt64", .length = 2 },
        .{ .builtin = "DataView", .method = "setBigUint64", .length = 2 },
        .{ .builtin = "DataView", .method = "setFloat16", .length = 2 },
        .{ .builtin = "DataView", .method = "setFloat32", .length = 2 },
        .{ .builtin = "DataView", .method = "setFloat64", .length = 2 },
        .{ .builtin = "DataView", .method = "setInt16", .length = 2 },
        .{ .builtin = "DataView", .method = "setInt32", .length = 2 },
        .{ .builtin = "DataView", .method = "setInt8", .length = 2 },
        .{ .builtin = "DataView", .method = "setUint16", .length = 2 },
        .{ .builtin = "DataView", .method = "setUint32", .length = 2 },
        .{ .builtin = "DataView", .method = "setUint8", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "getBigInt64", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getBigUint64", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getFloat16", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getFloat32", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getFloat64", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getInt16", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getInt32", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getInt8", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getUint16", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getUint32", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "getUint8", .length = 1 },
        .{ .builtin = "DataViewPrototype", .method = "setBigInt64", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setBigUint64", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setFloat16", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setFloat32", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setFloat64", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setInt16", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setInt32", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setInt8", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setUint16", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setUint32", .length = 2 },
        .{ .builtin = "DataViewPrototype", .method = "setUint8", .length = 2 },
        .{ .builtin = "Date", .method = "UTC", .length = 7 },
        .{ .builtin = "Date", .method = "getDate", .length = 0 },
        .{ .builtin = "Date", .method = "getDay", .length = 0 },
        .{ .builtin = "Date", .method = "getFullYear", .length = 0 },
        .{ .builtin = "Date", .method = "getHours", .length = 0 },
        .{ .builtin = "Date", .method = "getMilliseconds", .length = 0 },
        .{ .builtin = "Date", .method = "getMinutes", .length = 0 },
        .{ .builtin = "Date", .method = "getMonth", .length = 0 },
        .{ .builtin = "Date", .method = "getSeconds", .length = 0 },
        .{ .builtin = "Date", .method = "getTime", .length = 0 },
        .{ .builtin = "Date", .method = "getTimezoneOffset", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCDate", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCDay", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCFullYear", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCHours", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCMilliseconds", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCMinutes", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCMonth", .length = 0 },
        .{ .builtin = "Date", .method = "getUTCSeconds", .length = 0 },
        .{ .builtin = "Date", .method = "getYear", .length = 0 },
        .{ .builtin = "Date", .method = "now", .length = 0 },
        .{ .builtin = "Date", .method = "parse", .length = 1 },
        .{ .builtin = "Date", .method = "setDate", .length = 1 },
        .{ .builtin = "Date", .method = "setFullYear", .length = 3 },
        .{ .builtin = "Date", .method = "setHours", .length = 4 },
        .{ .builtin = "Date", .method = "setMilliseconds", .length = 1 },
        .{ .builtin = "Date", .method = "setMinutes", .length = 3 },
        .{ .builtin = "Date", .method = "setMonth", .length = 2 },
        .{ .builtin = "Date", .method = "setSeconds", .length = 2 },
        .{ .builtin = "Date", .method = "setTime", .length = 1 },
        .{ .builtin = "Date", .method = "setUTCDate", .length = 1 },
        .{ .builtin = "Date", .method = "setUTCFullYear", .length = 3 },
        .{ .builtin = "Date", .method = "setUTCHours", .length = 4 },
        .{ .builtin = "Date", .method = "setUTCMilliseconds", .length = 1 },
        .{ .builtin = "Date", .method = "setUTCMinutes", .length = 3 },
        .{ .builtin = "Date", .method = "setUTCMonth", .length = 2 },
        .{ .builtin = "Date", .method = "setUTCSeconds", .length = 2 },
        .{ .builtin = "Date", .method = "setYear", .length = 1 },
        .{ .builtin = "Date", .method = "toDateString", .length = 0 },
        .{ .builtin = "Date", .method = "toGMTString", .length = 0 },
        .{ .builtin = "Date", .method = "toISOString", .length = 0 },
        .{ .builtin = "Date", .method = "toJSON", .length = 1 },
        .{ .builtin = "Date", .method = "toLocaleDateString", .length = 0 },
        .{ .builtin = "Date", .method = "toLocaleString", .length = 0 },
        .{ .builtin = "Date", .method = "toLocaleTimeString", .length = 0 },
        .{ .builtin = "Date", .method = "toString", .length = 0 },
        .{ .builtin = "Date", .method = "toTimeString", .length = 0 },
        .{ .builtin = "Date", .method = "toUTCString", .length = 0 },
        .{ .builtin = "Date", .method = "valueOf", .length = 0 },
        .{ .builtin = "DateTimeFormat", .method = "formatRange", .length = 2 },
        .{ .builtin = "DateTimeFormat", .method = "formatRangeToParts", .length = 2 },
        .{ .builtin = "DateTimeFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "DateTimeFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "DateTimeFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "DisplayNames", .method = "of", .length = 1 },
        .{ .builtin = "DisplayNames", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "DisplayNames", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "DisposableStack", .method = "adopt", .length = 2 },
        .{ .builtin = "DisposableStack", .method = "defer", .length = 1 },
        .{ .builtin = "DisposableStack", .method = "dispose", .length = 0 },
        .{ .builtin = "DisposableStack", .method = "move", .length = 0 },
        .{ .builtin = "DisposableStack", .method = "use", .length = 1 },
        .{ .builtin = "DurationFormat", .method = "format", .length = 1 },
        .{ .builtin = "DurationFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "DurationFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "DurationFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Error", .method = "captureStackTrace", .length = 2 },
        .{ .builtin = "Error", .method = "isError", .length = 1 },
        .{ .builtin = "Error", .method = "prepareStackTrace", .length = 2 },
        .{ .builtin = "Error", .method = "toString", .length = 0 },
        .{ .builtin = "FinalizationRegistry", .method = "register", .length = 2 },
        .{ .builtin = "FinalizationRegistry", .method = "unregister", .length = 1 },
        .{ .builtin = "Function", .method = "apply", .length = 2 },
        .{ .builtin = "Function", .method = "bind", .length = 1 },
        .{ .builtin = "Function", .method = "call", .length = 1 },
        .{ .builtin = "Function", .method = "toString", .length = 0 },
        .{ .builtin = "Intl.Collator", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.Collator", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.DateTimeFormat", .method = "formatRange", .length = 2 },
        .{ .builtin = "Intl.DateTimeFormat", .method = "formatRangeToParts", .length = 2 },
        .{ .builtin = "Intl.DateTimeFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "Intl.DateTimeFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.DateTimeFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.DisplayNames", .method = "of", .length = 1 },
        .{ .builtin = "Intl.DisplayNames", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.DisplayNames", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.DurationFormat", .method = "format", .length = 1 },
        .{ .builtin = "Intl.DurationFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "Intl.DurationFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.DurationFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.ListFormat", .method = "format", .length = 1 },
        .{ .builtin = "Intl.ListFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "Intl.ListFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.ListFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.Locale", .method = "getCalendars", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "getCollations", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "getHourCycles", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "getNumberingSystems", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "getTextInfo", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "getTimeZones", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "getWeekInfo", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "maximize", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "minimize", .length = 0 },
        .{ .builtin = "Intl.Locale", .method = "toString", .length = 0 },
        .{ .builtin = "Intl.NumberFormat", .method = "formatRange", .length = 2 },
        .{ .builtin = "Intl.NumberFormat", .method = "formatRangeToParts", .length = 2 },
        .{ .builtin = "Intl.NumberFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "Intl.NumberFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.NumberFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.PluralRules", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.PluralRules", .method = "select", .length = 1 },
        .{ .builtin = "Intl.PluralRules", .method = "selectRange", .length = 2 },
        .{ .builtin = "Intl.PluralRules", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.RelativeTimeFormat", .method = "format", .length = 2 },
        .{ .builtin = "Intl.RelativeTimeFormat", .method = "formatToParts", .length = 2 },
        .{ .builtin = "Intl.RelativeTimeFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.RelativeTimeFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Intl.Segmenter", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Intl.Segmenter", .method = "segment", .length = 1 },
        .{ .builtin = "Intl.Segmenter", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Iterator", .method = "drop", .length = 1 },
        .{ .builtin = "Iterator", .method = "every", .length = 1 },
        .{ .builtin = "Iterator", .method = "filter", .length = 1 },
        .{ .builtin = "Iterator", .method = "find", .length = 1 },
        .{ .builtin = "Iterator", .method = "flatMap", .length = 1 },
        .{ .builtin = "Iterator", .method = "forEach", .length = 1 },
        .{ .builtin = "Iterator", .method = "from", .length = 1 },
        .{ .builtin = "Iterator", .method = "map", .length = 1 },
        .{ .builtin = "Iterator", .method = "reduce", .length = 1 },
        .{ .builtin = "Iterator", .method = "some", .length = 1 },
        .{ .builtin = "Iterator", .method = "take", .length = 1 },
        .{ .builtin = "Iterator", .method = "toArray", .length = 0 },
        .{ .builtin = "JSON", .method = "isRawJSON", .length = 1 },
        .{ .builtin = "JSON", .method = "parse", .length = 2 },
        .{ .builtin = "JSON", .method = "rawJSON", .length = 1 },
        .{ .builtin = "JSON", .method = "stringify", .length = 3 },
        .{ .builtin = "ListFormat", .method = "format", .length = 1 },
        .{ .builtin = "ListFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "ListFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "ListFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Locale", .method = "getCalendars", .length = 0 },
        .{ .builtin = "Locale", .method = "getCollations", .length = 0 },
        .{ .builtin = "Locale", .method = "getHourCycles", .length = 0 },
        .{ .builtin = "Locale", .method = "getNumberingSystems", .length = 0 },
        .{ .builtin = "Locale", .method = "getTextInfo", .length = 0 },
        .{ .builtin = "Locale", .method = "getTimeZones", .length = 0 },
        .{ .builtin = "Locale", .method = "getWeekInfo", .length = 0 },
        .{ .builtin = "Locale", .method = "maximize", .length = 0 },
        .{ .builtin = "Locale", .method = "minimize", .length = 0 },
        .{ .builtin = "Locale", .method = "toString", .length = 0 },
        .{ .builtin = "Map", .method = "clear", .length = 0 },
        .{ .builtin = "Map", .method = "delete", .length = 1 },
        .{ .builtin = "Map", .method = "entries", .length = 0 },
        .{ .builtin = "Map", .method = "forEach", .length = 1 },
        .{ .builtin = "Map", .method = "get", .length = 1 },
        .{ .builtin = "Map", .method = "groupBy", .length = 2 },
        .{ .builtin = "Map", .method = "has", .length = 1 },
        .{ .builtin = "Map", .method = "keys", .length = 0 },
        .{ .builtin = "Map", .method = "set", .length = 2 },
        .{ .builtin = "Map", .method = "values", .length = 0 },
        .{ .builtin = "Math", .method = "abs", .length = 1 },
        .{ .builtin = "Math", .method = "acos", .length = 1 },
        .{ .builtin = "Math", .method = "acosh", .length = 1 },
        .{ .builtin = "Math", .method = "asin", .length = 1 },
        .{ .builtin = "Math", .method = "asinh", .length = 1 },
        .{ .builtin = "Math", .method = "atan", .length = 1 },
        .{ .builtin = "Math", .method = "atan2", .length = 2 },
        .{ .builtin = "Math", .method = "atanh", .length = 1 },
        .{ .builtin = "Math", .method = "cbrt", .length = 1 },
        .{ .builtin = "Math", .method = "ceil", .length = 1 },
        .{ .builtin = "Math", .method = "clz32", .length = 1 },
        .{ .builtin = "Math", .method = "cos", .length = 1 },
        .{ .builtin = "Math", .method = "cosh", .length = 1 },
        .{ .builtin = "Math", .method = "exp", .length = 1 },
        .{ .builtin = "Math", .method = "expm1", .length = 1 },
        .{ .builtin = "Math", .method = "f16round", .length = 1 },
        .{ .builtin = "Math", .method = "floor", .length = 1 },
        .{ .builtin = "Math", .method = "fround", .length = 1 },
        .{ .builtin = "Math", .method = "hypot", .length = 2 },
        .{ .builtin = "Math", .method = "imul", .length = 2 },
        .{ .builtin = "Math", .method = "log", .length = 1 },
        .{ .builtin = "Math", .method = "log10", .length = 1 },
        .{ .builtin = "Math", .method = "log1p", .length = 1 },
        .{ .builtin = "Math", .method = "log2", .length = 1 },
        .{ .builtin = "Math", .method = "max", .length = 2 },
        .{ .builtin = "Math", .method = "min", .length = 2 },
        .{ .builtin = "Math", .method = "pow", .length = 2 },
        .{ .builtin = "Math", .method = "random", .length = 0 },
        .{ .builtin = "Math", .method = "round", .length = 1 },
        .{ .builtin = "Math", .method = "sign", .length = 1 },
        .{ .builtin = "Math", .method = "sin", .length = 1 },
        .{ .builtin = "Math", .method = "sinh", .length = 1 },
        .{ .builtin = "Math", .method = "sqrt", .length = 1 },
        .{ .builtin = "Math", .method = "tan", .length = 1 },
        .{ .builtin = "Math", .method = "tanh", .length = 1 },
        .{ .builtin = "Math", .method = "trunc", .length = 1 },
        .{ .builtin = "Number", .method = "isFinite", .length = 1 },
        .{ .builtin = "Number", .method = "isInteger", .length = 1 },
        .{ .builtin = "Number", .method = "isNaN", .length = 1 },
        .{ .builtin = "Number", .method = "isSafeInteger", .length = 1 },
        .{ .builtin = "Number", .method = "parseFloat", .length = 1 },
        .{ .builtin = "Number", .method = "parseInt", .length = 2 },
        .{ .builtin = "Number", .method = "toExponential", .length = 1 },
        .{ .builtin = "Number", .method = "toFixed", .length = 1 },
        .{ .builtin = "Number", .method = "toLocaleString", .length = 0 },
        .{ .builtin = "Number", .method = "toPrecision", .length = 1 },
        .{ .builtin = "Number", .method = "toString", .length = 1 },
        .{ .builtin = "Number", .method = "valueOf", .length = 0 },
        .{ .builtin = "NumberFormat", .method = "formatRange", .length = 2 },
        .{ .builtin = "NumberFormat", .method = "formatRangeToParts", .length = 2 },
        .{ .builtin = "NumberFormat", .method = "formatToParts", .length = 1 },
        .{ .builtin = "NumberFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "NumberFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Object", .method = "__defineGetter__", .length = 2 },
        .{ .builtin = "Object", .method = "__defineSetter__", .length = 2 },
        .{ .builtin = "Object", .method = "__lookupGetter__", .length = 1 },
        .{ .builtin = "Object", .method = "__lookupSetter__", .length = 1 },
        .{ .builtin = "Object", .method = "assign", .length = 2 },
        .{ .builtin = "Object", .method = "create", .length = 2 },
        .{ .builtin = "Object", .method = "defineProperties", .length = 2 },
        .{ .builtin = "Object", .method = "defineProperty", .length = 3 },
        .{ .builtin = "Object", .method = "entries", .length = 1 },
        .{ .builtin = "Object", .method = "freeze", .length = 1 },
        .{ .builtin = "Object", .method = "fromEntries", .length = 1 },
        .{ .builtin = "Object", .method = "getOwnPropertyDescriptor", .length = 2 },
        .{ .builtin = "Object", .method = "getOwnPropertyDescriptors", .length = 1 },
        .{ .builtin = "Object", .method = "getOwnPropertyNames", .length = 1 },
        .{ .builtin = "Object", .method = "getOwnPropertySymbols", .length = 1 },
        .{ .builtin = "Object", .method = "getPrototypeOf", .length = 1 },
        .{ .builtin = "Object", .method = "groupBy", .length = 2 },
        .{ .builtin = "Object", .method = "hasOwn", .length = 2 },
        .{ .builtin = "Object", .method = "hasOwnProperty", .length = 1 },
        .{ .builtin = "Object", .method = "is", .length = 2 },
        .{ .builtin = "Object", .method = "isExtensible", .length = 1 },
        .{ .builtin = "Object", .method = "isFrozen", .length = 1 },
        .{ .builtin = "Object", .method = "isPrototypeOf", .length = 1 },
        .{ .builtin = "Object", .method = "isSealed", .length = 1 },
        .{ .builtin = "Object", .method = "keys", .length = 1 },
        .{ .builtin = "Object", .method = "preventExtensions", .length = 1 },
        .{ .builtin = "Object", .method = "propertyIsEnumerable", .length = 1 },
        .{ .builtin = "Object", .method = "seal", .length = 1 },
        .{ .builtin = "Object", .method = "setPrototypeOf", .length = 2 },
        .{ .builtin = "Object", .method = "toLocaleString", .length = 0 },
        .{ .builtin = "Object", .method = "toString", .length = 0 },
        .{ .builtin = "Object", .method = "valueOf", .length = 0 },
        .{ .builtin = "Object", .method = "values", .length = 1 },
        .{ .builtin = "PluralRules", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "PluralRules", .method = "select", .length = 1 },
        .{ .builtin = "PluralRules", .method = "selectRange", .length = 2 },
        .{ .builtin = "PluralRules", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Promise", .method = "all", .length = 1 },
        .{ .builtin = "Promise", .method = "allSettled", .length = 1 },
        .{ .builtin = "Promise", .method = "any", .length = 1 },
        .{ .builtin = "Promise", .method = "catch", .length = 1 },
        .{ .builtin = "Promise", .method = "finally", .length = 1 },
        .{ .builtin = "Promise", .method = "race", .length = 1 },
        .{ .builtin = "Promise", .method = "reject", .length = 1 },
        .{ .builtin = "Promise", .method = "resolve", .length = 1 },
        .{ .builtin = "Promise", .method = "then", .length = 2 },
        .{ .builtin = "Promise", .method = "try", .length = 1 },
        .{ .builtin = "Promise", .method = "withResolvers", .length = 0 },
        .{ .builtin = "Proxy", .method = "revocable", .length = 2 },
        .{ .builtin = "Reflect", .method = "apply", .length = 3 },
        .{ .builtin = "Reflect", .method = "construct", .length = 2 },
        .{ .builtin = "Reflect", .method = "defineProperty", .length = 3 },
        .{ .builtin = "Reflect", .method = "deleteProperty", .length = 2 },
        .{ .builtin = "Reflect", .method = "get", .length = 2 },
        .{ .builtin = "Reflect", .method = "getOwnPropertyDescriptor", .length = 2 },
        .{ .builtin = "Reflect", .method = "getPrototypeOf", .length = 1 },
        .{ .builtin = "Reflect", .method = "has", .length = 2 },
        .{ .builtin = "Reflect", .method = "isExtensible", .length = 1 },
        .{ .builtin = "Reflect", .method = "ownKeys", .length = 1 },
        .{ .builtin = "Reflect", .method = "preventExtensions", .length = 1 },
        .{ .builtin = "Reflect", .method = "set", .length = 3 },
        .{ .builtin = "Reflect", .method = "setPrototypeOf", .length = 2 },
        .{ .builtin = "RegExp", .method = "compile", .length = 2 },
        .{ .builtin = "RegExp", .method = "escape", .length = 1 },
        .{ .builtin = "RegExp", .method = "exec", .length = 1 },
        .{ .builtin = "RegExp", .method = "test", .length = 1 },
        .{ .builtin = "RegExp", .method = "toString", .length = 0 },
        .{ .builtin = "RelativeTimeFormat", .method = "format", .length = 2 },
        .{ .builtin = "RelativeTimeFormat", .method = "formatToParts", .length = 2 },
        .{ .builtin = "RelativeTimeFormat", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "RelativeTimeFormat", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Segmenter", .method = "resolvedOptions", .length = 0 },
        .{ .builtin = "Segmenter", .method = "segment", .length = 1 },
        .{ .builtin = "Segmenter", .method = "supportedLocalesOf", .length = 1 },
        .{ .builtin = "Set", .method = "add", .length = 1 },
        .{ .builtin = "Set", .method = "clear", .length = 0 },
        .{ .builtin = "Set", .method = "delete", .length = 1 },
        .{ .builtin = "Set", .method = "difference", .length = 1 },
        .{ .builtin = "Set", .method = "entries", .length = 0 },
        .{ .builtin = "Set", .method = "forEach", .length = 1 },
        .{ .builtin = "Set", .method = "has", .length = 1 },
        .{ .builtin = "Set", .method = "intersection", .length = 1 },
        .{ .builtin = "Set", .method = "isDisjointFrom", .length = 1 },
        .{ .builtin = "Set", .method = "isSubsetOf", .length = 1 },
        .{ .builtin = "Set", .method = "isSupersetOf", .length = 1 },
        .{ .builtin = "Set", .method = "keys", .length = 0 },
        .{ .builtin = "Set", .method = "symmetricDifference", .length = 1 },
        .{ .builtin = "Set", .method = "union", .length = 1 },
        .{ .builtin = "Set", .method = "values", .length = 0 },
        .{ .builtin = "SharedArrayBuffer", .method = "grow", .length = 1 },
        .{ .builtin = "SharedArrayBuffer", .method = "slice", .length = 2 },
        .{ .builtin = "String", .method = "anchor", .length = 1 },
        .{ .builtin = "String", .method = "at", .length = 1 },
        .{ .builtin = "String", .method = "big", .length = 0 },
        .{ .builtin = "String", .method = "blink", .length = 0 },
        .{ .builtin = "String", .method = "bold", .length = 0 },
        .{ .builtin = "String", .method = "charAt", .length = 1 },
        .{ .builtin = "String", .method = "charCodeAt", .length = 1 },
        .{ .builtin = "String", .method = "codePointAt", .length = 1 },
        .{ .builtin = "String", .method = "concat", .length = 1 },
        .{ .builtin = "String", .method = "endsWith", .length = 1 },
        .{ .builtin = "String", .method = "fixed", .length = 0 },
        .{ .builtin = "String", .method = "fontcolor", .length = 1 },
        .{ .builtin = "String", .method = "fontsize", .length = 1 },
        .{ .builtin = "String", .method = "fromCharCode", .length = 1 },
        .{ .builtin = "String", .method = "fromCodePoint", .length = 1 },
        .{ .builtin = "String", .method = "includes", .length = 1 },
        .{ .builtin = "String", .method = "indexOf", .length = 1 },
        .{ .builtin = "String", .method = "isWellFormed", .length = 0 },
        .{ .builtin = "String", .method = "italics", .length = 0 },
        .{ .builtin = "String", .method = "lastIndexOf", .length = 1 },
        .{ .builtin = "String", .method = "link", .length = 1 },
        .{ .builtin = "String", .method = "localeCompare", .length = 1 },
        .{ .builtin = "String", .method = "match", .length = 1 },
        .{ .builtin = "String", .method = "matchAll", .length = 1 },
        .{ .builtin = "String", .method = "normalize", .length = 0 },
        .{ .builtin = "String", .method = "padEnd", .length = 1 },
        .{ .builtin = "String", .method = "padStart", .length = 1 },
        .{ .builtin = "String", .method = "raw", .length = 1 },
        .{ .builtin = "String", .method = "repeat", .length = 1 },
        .{ .builtin = "String", .method = "replace", .length = 2 },
        .{ .builtin = "String", .method = "replaceAll", .length = 2 },
        .{ .builtin = "String", .method = "search", .length = 1 },
        .{ .builtin = "String", .method = "slice", .length = 2 },
        .{ .builtin = "String", .method = "small", .length = 0 },
        .{ .builtin = "String", .method = "split", .length = 2 },
        .{ .builtin = "String", .method = "startsWith", .length = 1 },
        .{ .builtin = "String", .method = "strike", .length = 0 },
        .{ .builtin = "String", .method = "sub", .length = 0 },
        .{ .builtin = "String", .method = "substr", .length = 2 },
        .{ .builtin = "String", .method = "substring", .length = 2 },
        .{ .builtin = "String", .method = "sup", .length = 0 },
        .{ .builtin = "String", .method = "toLocaleLowerCase", .length = 0 },
        .{ .builtin = "String", .method = "toLocaleUpperCase", .length = 0 },
        .{ .builtin = "String", .method = "toLowerCase", .length = 0 },
        .{ .builtin = "String", .method = "toString", .length = 0 },
        .{ .builtin = "String", .method = "toUpperCase", .length = 0 },
        .{ .builtin = "String", .method = "toWellFormed", .length = 0 },
        .{ .builtin = "String", .method = "trim", .length = 0 },
        .{ .builtin = "String", .method = "trimEnd", .length = 0 },
        .{ .builtin = "String", .method = "trimLeft", .length = 0 },
        .{ .builtin = "String", .method = "trimRight", .length = 0 },
        .{ .builtin = "String", .method = "trimStart", .length = 0 },
        .{ .builtin = "String", .method = "valueOf", .length = 0 },
        .{ .builtin = "Symbol", .method = "for", .length = 1 },
        .{ .builtin = "Symbol", .method = "keyFor", .length = 1 },
        .{ .builtin = "Symbol", .method = "toString", .length = 0 },
        .{ .builtin = "Symbol", .method = "valueOf", .length = 0 },
        .{ .builtin = "TypedArray", .method = "setFromBase64", .length = 1 },
        .{ .builtin = "TypedArray", .method = "setFromHex", .length = 1 },
        .{ .builtin = "TypedArray", .method = "toBase64", .length = 0 },
        .{ .builtin = "TypedArray", .method = "toHex", .length = 0 },
        .{ .builtin = "Uint8Array", .method = "fromBase64", .length = 1 },
        .{ .builtin = "Uint8Array", .method = "fromHex", .length = 1 },
        .{ .builtin = "Uint8Array", .method = "setFromBase64", .length = 1 },
        .{ .builtin = "Uint8Array", .method = "setFromHex", .length = 1 },
        .{ .builtin = "Uint8Array", .method = "toBase64", .length = 0 },
        .{ .builtin = "Uint8Array", .method = "toHex", .length = 0 },
        .{ .builtin = "WeakMap", .method = "delete", .length = 1 },
        .{ .builtin = "WeakMap", .method = "get", .length = 1 },
        .{ .builtin = "WeakMap", .method = "has", .length = 1 },
        .{ .builtin = "WeakMap", .method = "set", .length = 2 },
        .{ .builtin = "WeakRef", .method = "deref", .length = 0 },
        .{ .builtin = "WeakSet", .method = "add", .length = 1 },
        .{ .builtin = "WeakSet", .method = "delete", .length = 1 },
        .{ .builtin = "WeakSet", .method = "has", .length = 1 },
    };
    for (table) |e| {
        if (std.mem.eql(u8, builtin, e.builtin) and std.mem.eql(u8, method, e.method)) return e.length;
    }
    return builtinMethodLengthByName(method);
}

fn builtinMethodLengthByName(method: []const u8) ?u8 {
    const Entry = struct { method: []const u8, length: u8 };
    const table = [_]Entry{
        .{ .method = "UTC", .length = 7 },
        .{ .method = "__defineGetter__", .length = 2 },
        .{ .method = "__defineSetter__", .length = 2 },
        .{ .method = "__lookupGetter__", .length = 1 },
        .{ .method = "__lookupSetter__", .length = 1 },
        .{ .method = "abs", .length = 1 },
        .{ .method = "acos", .length = 1 },
        .{ .method = "acosh", .length = 1 },
        .{ .method = "adopt", .length = 2 },
        .{ .method = "all", .length = 1 },
        .{ .method = "allSettled", .length = 1 },
        .{ .method = "anchor", .length = 1 },
        .{ .method = "and", .length = 3 },
        .{ .method = "any", .length = 1 },
        .{ .method = "asIntN", .length = 2 },
        .{ .method = "asUintN", .length = 2 },
        .{ .method = "asin", .length = 1 },
        .{ .method = "asinh", .length = 1 },
        .{ .method = "assign", .length = 2 },
        .{ .method = "at", .length = 1 },
        .{ .method = "atan", .length = 1 },
        .{ .method = "atan2", .length = 2 },
        .{ .method = "atanh", .length = 1 },
        .{ .method = "big", .length = 0 },
        .{ .method = "bind", .length = 1 },
        .{ .method = "blink", .length = 0 },
        .{ .method = "bold", .length = 0 },
        .{ .method = "call", .length = 1 },
        .{ .method = "captureStackTrace", .length = 2 },
        .{ .method = "catch", .length = 1 },
        .{ .method = "cbrt", .length = 1 },
        .{ .method = "ceil", .length = 1 },
        .{ .method = "charAt", .length = 1 },
        .{ .method = "charCodeAt", .length = 1 },
        .{ .method = "clear", .length = 0 },
        .{ .method = "clz32", .length = 1 },
        .{ .method = "codePointAt", .length = 1 },
        .{ .method = "compareExchange", .length = 4 },
        .{ .method = "compile", .length = 2 },
        .{ .method = "concat", .length = 1 },
        .{ .method = "construct", .length = 2 },
        .{ .method = "cos", .length = 1 },
        .{ .method = "cosh", .length = 1 },
        .{ .method = "create", .length = 2 },
        .{ .method = "defer", .length = 1 },
        .{ .method = "defineProperties", .length = 2 },
        .{ .method = "defineProperty", .length = 3 },
        .{ .method = "delete", .length = 1 },
        .{ .method = "deleteProperty", .length = 2 },
        .{ .method = "deref", .length = 0 },
        .{ .method = "difference", .length = 1 },
        .{ .method = "dispose", .length = 0 },
        .{ .method = "disposeAsync", .length = 0 },
        .{ .method = "drop", .length = 1 },
        .{ .method = "endsWith", .length = 1 },
        .{ .method = "escape", .length = 1 },
        .{ .method = "every", .length = 1 },
        .{ .method = "exchange", .length = 3 },
        .{ .method = "exec", .length = 1 },
        .{ .method = "exp", .length = 1 },
        .{ .method = "expm1", .length = 1 },
        .{ .method = "f16round", .length = 1 },
        .{ .method = "filter", .length = 1 },
        .{ .method = "finally", .length = 1 },
        .{ .method = "find", .length = 1 },
        .{ .method = "fixed", .length = 0 },
        .{ .method = "flatMap", .length = 1 },
        .{ .method = "floor", .length = 1 },
        .{ .method = "fontcolor", .length = 1 },
        .{ .method = "fontsize", .length = 1 },
        .{ .method = "for", .length = 1 },
        .{ .method = "forEach", .length = 1 },
        .{ .method = "formatRange", .length = 2 },
        .{ .method = "formatRangeToParts", .length = 2 },
        .{ .method = "freeze", .length = 1 },
        .{ .method = "from", .length = 1 },
        .{ .method = "fromAsync", .length = 1 },
        .{ .method = "fromBase64", .length = 1 },
        .{ .method = "fromCharCode", .length = 1 },
        .{ .method = "fromCodePoint", .length = 1 },
        .{ .method = "fromEntries", .length = 1 },
        .{ .method = "fromHex", .length = 1 },
        .{ .method = "fround", .length = 1 },
        .{ .method = "getBigInt64", .length = 1 },
        .{ .method = "getBigUint64", .length = 1 },
        .{ .method = "getCalendars", .length = 0 },
        .{ .method = "getCollations", .length = 0 },
        .{ .method = "getDate", .length = 0 },
        .{ .method = "getDay", .length = 0 },
        .{ .method = "getFloat16", .length = 1 },
        .{ .method = "getFloat32", .length = 1 },
        .{ .method = "getFloat64", .length = 1 },
        .{ .method = "getFullYear", .length = 0 },
        .{ .method = "getHourCycles", .length = 0 },
        .{ .method = "getHours", .length = 0 },
        .{ .method = "getInt16", .length = 1 },
        .{ .method = "getInt32", .length = 1 },
        .{ .method = "getInt8", .length = 1 },
        .{ .method = "getMilliseconds", .length = 0 },
        .{ .method = "getMinutes", .length = 0 },
        .{ .method = "getMonth", .length = 0 },
        .{ .method = "getNumberingSystems", .length = 0 },
        .{ .method = "getOwnPropertyDescriptor", .length = 2 },
        .{ .method = "getOwnPropertyDescriptors", .length = 1 },
        .{ .method = "getOwnPropertyNames", .length = 1 },
        .{ .method = "getOwnPropertySymbols", .length = 1 },
        .{ .method = "getPrototypeOf", .length = 1 },
        .{ .method = "getSeconds", .length = 0 },
        .{ .method = "getTextInfo", .length = 0 },
        .{ .method = "getTime", .length = 0 },
        .{ .method = "getTimeZones", .length = 0 },
        .{ .method = "getTimezoneOffset", .length = 0 },
        .{ .method = "getUTCDate", .length = 0 },
        .{ .method = "getUTCDay", .length = 0 },
        .{ .method = "getUTCFullYear", .length = 0 },
        .{ .method = "getUTCHours", .length = 0 },
        .{ .method = "getUTCMilliseconds", .length = 0 },
        .{ .method = "getUTCMinutes", .length = 0 },
        .{ .method = "getUTCMonth", .length = 0 },
        .{ .method = "getUTCSeconds", .length = 0 },
        .{ .method = "getUint16", .length = 1 },
        .{ .method = "getUint32", .length = 1 },
        .{ .method = "getUint8", .length = 1 },
        .{ .method = "getWeekInfo", .length = 0 },
        .{ .method = "getYear", .length = 0 },
        .{ .method = "groupBy", .length = 2 },
        .{ .method = "grow", .length = 1 },
        .{ .method = "hasOwn", .length = 2 },
        .{ .method = "hasOwnProperty", .length = 1 },
        .{ .method = "hypot", .length = 2 },
        .{ .method = "imul", .length = 2 },
        .{ .method = "includes", .length = 1 },
        .{ .method = "indexOf", .length = 1 },
        .{ .method = "intersection", .length = 1 },
        .{ .method = "is", .length = 2 },
        .{ .method = "isArray", .length = 1 },
        .{ .method = "isDisjointFrom", .length = 1 },
        .{ .method = "isError", .length = 1 },
        .{ .method = "isExtensible", .length = 1 },
        .{ .method = "isFinite", .length = 1 },
        .{ .method = "isFrozen", .length = 1 },
        .{ .method = "isInteger", .length = 1 },
        .{ .method = "isLockFree", .length = 1 },
        .{ .method = "isNaN", .length = 1 },
        .{ .method = "isPrototypeOf", .length = 1 },
        .{ .method = "isRawJSON", .length = 1 },
        .{ .method = "isSafeInteger", .length = 1 },
        .{ .method = "isSealed", .length = 1 },
        .{ .method = "isSubsetOf", .length = 1 },
        .{ .method = "isSupersetOf", .length = 1 },
        .{ .method = "isView", .length = 1 },
        .{ .method = "isWellFormed", .length = 0 },
        .{ .method = "italics", .length = 0 },
        .{ .method = "keyFor", .length = 1 },
        .{ .method = "lastIndexOf", .length = 1 },
        .{ .method = "link", .length = 1 },
        .{ .method = "load", .length = 2 },
        .{ .method = "localeCompare", .length = 1 },
        .{ .method = "log", .length = 1 },
        .{ .method = "log10", .length = 1 },
        .{ .method = "log1p", .length = 1 },
        .{ .method = "log2", .length = 1 },
        .{ .method = "map", .length = 1 },
        .{ .method = "match", .length = 1 },
        .{ .method = "matchAll", .length = 1 },
        .{ .method = "max", .length = 2 },
        .{ .method = "maximize", .length = 0 },
        .{ .method = "min", .length = 2 },
        .{ .method = "minimize", .length = 0 },
        .{ .method = "move", .length = 0 },
        .{ .method = "normalize", .length = 0 },
        .{ .method = "notify", .length = 3 },
        .{ .method = "now", .length = 0 },
        .{ .method = "or", .length = 3 },
        .{ .method = "ownKeys", .length = 1 },
        .{ .method = "padEnd", .length = 1 },
        .{ .method = "padStart", .length = 1 },
        .{ .method = "parseFloat", .length = 1 },
        .{ .method = "parseInt", .length = 2 },
        .{ .method = "pause", .length = 0 },
        .{ .method = "pow", .length = 2 },
        .{ .method = "prepareStackTrace", .length = 2 },
        .{ .method = "preventExtensions", .length = 1 },
        .{ .method = "propertyIsEnumerable", .length = 1 },
        .{ .method = "race", .length = 1 },
        .{ .method = "random", .length = 0 },
        .{ .method = "raw", .length = 1 },
        .{ .method = "rawJSON", .length = 1 },
        .{ .method = "reduce", .length = 1 },
        .{ .method = "register", .length = 2 },
        .{ .method = "reject", .length = 1 },
        .{ .method = "repeat", .length = 1 },
        .{ .method = "replace", .length = 2 },
        .{ .method = "replaceAll", .length = 2 },
        .{ .method = "resize", .length = 1 },
        .{ .method = "resolve", .length = 1 },
        .{ .method = "resolvedOptions", .length = 0 },
        .{ .method = "revocable", .length = 2 },
        .{ .method = "round", .length = 1 },
        .{ .method = "seal", .length = 1 },
        .{ .method = "search", .length = 1 },
        .{ .method = "segment", .length = 1 },
        .{ .method = "select", .length = 1 },
        .{ .method = "selectRange", .length = 2 },
        .{ .method = "setBigInt64", .length = 2 },
        .{ .method = "setBigUint64", .length = 2 },
        .{ .method = "setDate", .length = 1 },
        .{ .method = "setFloat16", .length = 2 },
        .{ .method = "setFloat32", .length = 2 },
        .{ .method = "setFloat64", .length = 2 },
        .{ .method = "setFromBase64", .length = 1 },
        .{ .method = "setFromHex", .length = 1 },
        .{ .method = "setFullYear", .length = 3 },
        .{ .method = "setHours", .length = 4 },
        .{ .method = "setInt16", .length = 2 },
        .{ .method = "setInt32", .length = 2 },
        .{ .method = "setInt8", .length = 2 },
        .{ .method = "setMilliseconds", .length = 1 },
        .{ .method = "setMinutes", .length = 3 },
        .{ .method = "setMonth", .length = 2 },
        .{ .method = "setPrototypeOf", .length = 2 },
        .{ .method = "setSeconds", .length = 2 },
        .{ .method = "setTime", .length = 1 },
        .{ .method = "setUTCDate", .length = 1 },
        .{ .method = "setUTCFullYear", .length = 3 },
        .{ .method = "setUTCHours", .length = 4 },
        .{ .method = "setUTCMilliseconds", .length = 1 },
        .{ .method = "setUTCMinutes", .length = 3 },
        .{ .method = "setUTCMonth", .length = 2 },
        .{ .method = "setUTCSeconds", .length = 2 },
        .{ .method = "setUint16", .length = 2 },
        .{ .method = "setUint32", .length = 2 },
        .{ .method = "setUint8", .length = 2 },
        .{ .method = "setYear", .length = 1 },
        .{ .method = "sign", .length = 1 },
        .{ .method = "sin", .length = 1 },
        .{ .method = "sinh", .length = 1 },
        .{ .method = "slice", .length = 2 },
        .{ .method = "small", .length = 0 },
        .{ .method = "some", .length = 1 },
        .{ .method = "split", .length = 2 },
        .{ .method = "sqrt", .length = 1 },
        .{ .method = "startsWith", .length = 1 },
        .{ .method = "store", .length = 3 },
        .{ .method = "strike", .length = 0 },
        .{ .method = "stringify", .length = 3 },
        .{ .method = "substr", .length = 2 },
        .{ .method = "substring", .length = 2 },
        .{ .method = "sup", .length = 0 },
        .{ .method = "supportedLocalesOf", .length = 1 },
        .{ .method = "symmetricDifference", .length = 1 },
        .{ .method = "take", .length = 1 },
        .{ .method = "tan", .length = 1 },
        .{ .method = "tanh", .length = 1 },
        .{ .method = "test", .length = 1 },
        .{ .method = "then", .length = 2 },
        .{ .method = "toArray", .length = 0 },
        .{ .method = "toBase64", .length = 0 },
        .{ .method = "toDateString", .length = 0 },
        .{ .method = "toExponential", .length = 1 },
        .{ .method = "toFixed", .length = 1 },
        .{ .method = "toGMTString", .length = 0 },
        .{ .method = "toHex", .length = 0 },
        .{ .method = "toISOString", .length = 0 },
        .{ .method = "toJSON", .length = 1 },
        .{ .method = "toLocaleDateString", .length = 0 },
        .{ .method = "toLocaleLowerCase", .length = 0 },
        .{ .method = "toLocaleString", .length = 0 },
        .{ .method = "toLocaleTimeString", .length = 0 },
        .{ .method = "toLocaleUpperCase", .length = 0 },
        .{ .method = "toLowerCase", .length = 0 },
        .{ .method = "toPrecision", .length = 1 },
        .{ .method = "toTimeString", .length = 0 },
        .{ .method = "toUTCString", .length = 0 },
        .{ .method = "toUpperCase", .length = 0 },
        .{ .method = "toWellFormed", .length = 0 },
        .{ .method = "transfer", .length = 0 },
        .{ .method = "transferToFixedLength", .length = 0 },
        .{ .method = "trim", .length = 0 },
        .{ .method = "trimEnd", .length = 0 },
        .{ .method = "trimLeft", .length = 0 },
        .{ .method = "trimRight", .length = 0 },
        .{ .method = "trimStart", .length = 0 },
        .{ .method = "trunc", .length = 1 },
        .{ .method = "try", .length = 1 },
        .{ .method = "union", .length = 1 },
        .{ .method = "unregister", .length = 1 },
        .{ .method = "use", .length = 1 },
        .{ .method = "valueOf", .length = 0 },
        .{ .method = "wait", .length = 4 },
        .{ .method = "waitAsync", .length = 4 },
        .{ .method = "withResolvers", .length = 0 },
        .{ .method = "xor", .length = 3 },
    };
    for (table) |e| {
        if (std.mem.eql(u8, method, e.method)) return e.length;
    }
    return null;
}

/// The `name` carried by each Error prototype (`Error.prototype.name`
/// is `"Error"`, `TypeError.prototype.name` is `"TypeError"`, ...).
/// Null for non-Error constructors. Error instances resolve `name`
/// through their prototype instead of carrying an own property.
pub fn errorPrototypeName(name: []const u8) ?[]const u8 {
    const names = [_][]const u8{ "Error", "TypeError", "RangeError", "ReferenceError", "SyntaxError", "EvalError", "URIError", "AggregateError", "SuppressedError" };
    for (names) |n| {
        if (std.mem.eql(u8, name, n)) return n;
    }
    return null;
}

pub const BuiltinMethod = struct {
    name: []const u8,
    func: BuiltinFn,
    /// Declared `length` of the JS function, when known. Stubs created
    /// without a declared length keep `undefined` length (pre-existing
    /// behaviour) instead of guessing an arity.
    length: ?u8 = null,
    /// Whether a stub for this method is installed on the builtin
    /// prototype. False for methods that only exist on instances
    /// (e.g. `next`, which lives on iterator instances but not on
    /// `Iterator.prototype`); the entry stays resolvable for dispatch.
    on_prototype: bool = true,
};

pub const BuiltinProperty = struct {
    name: []const u8,
    value: Value,
};

pub const BuiltinObjectImpl = struct {
    name: []const u8,
    methods: []const BuiltinMethod,
    properties: []const BuiltinProperty = &.{},
    /// Static constructor methods (`Array.of`, `String.raw`, `Promise.try`).
    /// These are reachable through the constructor object only; unlike
    /// `methods`, they are not installed on the prototype.
    statics: []const BuiltinMethod = &.{},

    /// Full registration entry (name + length metadata) for a static or
    /// instance method, statics winning like `getStaticMethod`.
    pub fn getMethodEntry(self: *const BuiltinObjectImpl, method_name: []const u8) ?BuiltinMethod {
        for (self.statics) |method| {
            if (std.mem.eql(u8, method.name, method_name)) return method;
        }
        for (self.methods) |method| {
            if (std.mem.eql(u8, method.name, method_name)) return method;
        }
        return null;
    }

    pub fn getMethod(self: *const BuiltinObjectImpl, method_name: []const u8) ?BuiltinFn {
        for (self.methods) |method| {
            if (std.mem.eql(u8, method.name, method_name)) {
                return method.func;
            }
        }
        return null;
    }

    /// Resolve a property on the constructor object. Static slots win over
    /// legacy instance slots so migrated methods behave as statics first.
    pub fn getStaticMethod(self: *const BuiltinObjectImpl, method_name: []const u8) ?BuiltinFn {
        for (self.statics) |method| {
            if (std.mem.eql(u8, method.name, method_name)) {
                return method.func;
            }
        }
        return self.getMethod(method_name);
    }

    pub fn getProperty(self: *const BuiltinObjectImpl, prop_name: []const u8) ?Value {
        for (self.properties) |prop| {
            if (std.mem.eql(u8, prop.name, prop_name)) {
                return prop.value;
            }
        }
        return null;
    }
};
