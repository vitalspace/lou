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
    return null;
}

/// The `name` carried by each Error prototype (`Error.prototype.name`
/// is `"Error"`, `TypeError.prototype.name` is `"TypeError"`, ...).
/// Null for non-Error constructors. Error instances resolve `name`
/// through their prototype instead of carrying an own property.
pub fn errorPrototypeName(name: []const u8) ?[]const u8 {
    const names = [_][]const u8{ "Error", "TypeError", "RangeError", "ReferenceError", "SyntaxError", "EvalError", "URIError", "AggregateError" };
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
