//! Iterator helpers (ES2025): the `Iterator` global with `Iterator.from` and
//! the lazy helper methods `map`, `filter`, `take`, `drop`, `flatMap` plus the
//! terminal helpers `toArray`, `forEach`, `reduce`, `some`, `every` and `find`.
//!
//! Lou's existing iterators are internal values (`.iterator`, `.generator`) or
//! plain objects with a `next` method. Helper calls are normalised into a
//! wrapper object that stores the source iterator and the pipeline stage, so
//! the helpers stay lazy and can be chained.

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = @import("../evaluator.zig").Environment;
const callFunctionValue = @import("../evaluator.zig").callFunctionValue;
const evaluateGeneratorNext = @import("../evaluator.zig").evaluateGeneratorNext;
const throwError = @import("error.zig").throwError;
const objectPrototypeMod = @import("object/prototype.zig");
const runtime = @import("../types/runtime.zig");

const HELPER_KEY = "@@helper";
const SOURCE_KEY = "@@source";
const FN_KEY = "@@fn";
const COUNT_KEY = "@@count";
const INDEX_KEY = "@@index";
const INNER_KEY = "@@inner";

fn truthy(value: Types.Value) bool {
    return switch (value) {
        .boolean => |b| b,
        .integer => |i| i != 0,
        .float => |f| f != 0 and !std.math.isNan(f),
        .string => |s| s.len != 0,
        .void, .null => false,
        else => true,
    };
}

fn prop(obj: *Ast.ObjectValue, key: []const u8) ?Types.Value {
    return obj.properties.get(key);
}

fn setProp(obj: *Ast.ObjectValue, key: []const u8, value: Types.Value) void {
    obj.properties.put(key, value) catch {};
}

fn intProp(obj: *Ast.ObjectValue, key: []const u8) i64 {
    const v = prop(obj, key) orelse return 0;
    return switch (v) {
        .integer => |i| i,
        .float => |f| if (std.math.isNan(f)) 0 else @intFromFloat(@trunc(f)),
        else => 0,
    };
}

fn isWrapper(value: Types.Value) bool {
    if (value != .js_object) return false;
    const tag = prop(value.js_object, "@@type") orelse return false;
    return tag == .string and std.mem.eql(u8, tag.string, "Iterator");
}

fn makeResult(env: *Environment, value: Types.Value, done: bool) Types.Value {
    const obj = Ast.ObjectValue.init(env.allocator) catch return .{ .void = {} };
    env.objects.append(env.allocator, obj) catch return .{ .void = {} };
    obj.properties.put("value", value) catch {};
    obj.properties.put("done", .{ .boolean = done }) catch {};
    return .{ .js_object = obj };
}

/// Extract `{ value, done }` from an iterator result object.
fn extractResult(result: Types.Value) !?Types.Value {
    if (result != .js_object) return null;
    const done = prop(result.js_object, "done") orelse Types.Value{ .boolean = false };
    if (truthy(done)) return null;
    return prop(result.js_object, "value") orelse Types.Value{ .void = {} };
}

fn extractGenerator(result: Types.Value) !?Types.Value {
    if (result == .js_object) return extractResult(result);
    if (result == .void) return null;
    return result;
}

const HELPER_METHODS = [_][]const u8{
    "next", "@@iterator", "map", "filter", "take", "drop", "flatMap",
    "toArray", "forEach", "reduce", "some", "every", "find",
};

fn createWrapper(
    env: *Environment,
    source: Types.Value,
    helper: []const u8,
    fn_value: ?Types.Value,
    count: i64,
) !Types.Value {
    const obj = try Ast.ObjectValue.init(env.allocator);
    errdefer obj.deinit();
    try env.objects.append(env.allocator, obj);
    try obj.properties.put("@@type", .{ .string = "Iterator" });
    try obj.properties.put(HELPER_KEY, .{ .string = helper });
    try obj.properties.put(SOURCE_KEY, source);
    if (fn_value) |f| try obj.properties.put(FN_KEY, f);
    try obj.properties.put(COUNT_KEY, .{ .integer = count });
    try obj.properties.put(INDEX_KEY, .{ .integer = 0 });
    try obj.properties.put(INNER_KEY, .{ .void = {} });
    var lengths: [HELPER_METHODS.len]?u8 = undefined;
    @memset(&lengths, null);
    for (HELPER_METHODS, 0..) |m_name, i| {
        if (ITERATOR_OBJECT.getMethodEntry(m_name)) |entry| lengths[i] = entry.length;
    }
    try objectPrototypeMod.addMethodStubsWithLengths(env.allocator, obj, &env.objects, "Iterator", &HELPER_METHODS, &lengths);
    return .{ .js_object = obj };
}

pub fn fromValue(env: *Environment, value: Types.Value) anyerror!Types.Value {
    if (isWrapper(value)) return value;
    switch (value) {
        .iterator, .generator => return createWrapper(env, value, "source", null, 0),
        .js_object => |obj| {
            if (obj.properties.get("next")) |next| {
                if (runtime.isCallable(next)) return createWrapper(env, value, "source", null, 0);
            }
            if (obj.properties.get("@@iterator")) |iter_fn| {
                if (runtime.isCallable(iter_fn)) {
                    const result = try callFunctionValue(iter_fn, &[_]Types.Value{}, env, value);
                    return fromValue(env, result);
                }
            }
            return error.NotIterable;
        },
        .array => |arr| {
            const iter = try Ast.ArrayIterator.initValues(env.allocator, arr);
            try env.iterators.append(env.allocator, iter);
            return createWrapper(env, .{ .iterator = iter }, "source", null, 0);
        },
        .string => |s| {
            const arr = try Ast.ArrayObject.init(env.allocator);
            try env.arrays.append(env.allocator, arr);
            var i: usize = 0;
            while (i < s.len) {
                const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
                const end = @min(i + len, s.len);
                try arr.elements.append(env.allocator, .{ .string = s[i..end] });
                i = end;
            }
            const iter = try Ast.ArrayIterator.initValues(env.allocator, arr);
            try env.iterators.append(env.allocator, iter);
            return createWrapper(env, .{ .iterator = iter }, "source", null, 0);
        },
        else => return error.NotIterable,
    }
}

fn rawNext(env: *Environment, source: Types.Value) anyerror!?Types.Value {
    switch (source) {
        .iterator => |it| {
            const result = it.next(env.allocator, &env.arrays, &env.objects);
            return try extractResult(result);
        },
        .generator => |gen| {
            gen.sent = .{ .void = {} };
            const result = try evaluateGeneratorNext(gen, env);
            return try extractGenerator(result);
        },
        .js_object => |obj| {
            if (isWrapper(source)) return helperNext(env, obj);
            const next_fn = obj.properties.get("next") orelse return null;
            if (!runtime.isCallable(next_fn)) return null;
            const result = try callFunctionValue(next_fn, &[_]Types.Value{}, env, source);
            return try extractResult(result);
        },
        else => return null,
    }
}

fn callWithIndex(env: *Environment, obj: *Ast.ObjectValue, value: Types.Value) anyerror!Types.Value {
    const fn_value = prop(obj, FN_KEY) orelse return .{ .void = {} };
    const index = intProp(obj, INDEX_KEY);
    setProp(obj, INDEX_KEY, .{ .integer = index + 1 });
    var args = [_]Types.Value{ value, .{ .integer = index } };
    return try callFunctionValue(fn_value, &args, env, .{ .void = {} });
}

fn helperNext(env: *Environment, obj: *Ast.ObjectValue) anyerror!?Types.Value {
    const helper = prop(obj, HELPER_KEY) orelse return null;
    if (helper != .string) return null;
    const source = prop(obj, SOURCE_KEY) orelse return null;
    if (std.mem.eql(u8, helper.string, "source")) return rawNext(env, source);
    if (std.mem.eql(u8, helper.string, "map")) {
        const value = (try rawNext(env, source)) orelse return null;
        return try callWithIndex(env, obj, value);
    }
    if (std.mem.eql(u8, helper.string, "filter")) {
        while (true) {
            const value = (try rawNext(env, source)) orelse return null;
            const keep = try callWithIndex(env, obj, value);
            if (truthy(keep)) return value;
        }
    }
    if (std.mem.eql(u8, helper.string, "take")) {
        if (intProp(obj, COUNT_KEY) <= 0) return null;
        const value = (try rawNext(env, source)) orelse return null;
        setProp(obj, COUNT_KEY, .{ .integer = intProp(obj, COUNT_KEY) - 1 });
        return value;
    }
    if (std.mem.eql(u8, helper.string, "drop")) {
        var remaining = intProp(obj, COUNT_KEY);
        while (remaining > 0) : (remaining -= 1) {
            _ = (try rawNext(env, source)) orelse {
                setProp(obj, COUNT_KEY, .{ .integer = 0 });
                return null;
            };
        }
        setProp(obj, COUNT_KEY, .{ .integer = 0 });
        return rawNext(env, source);
    }
    if (std.mem.eql(u8, helper.string, "flatMap")) {
        while (true) {
            if (prop(obj, INNER_KEY)) |inner| {
                if (inner != .void) {
                    if (try rawNext(env, inner)) |value| return value;
                    setProp(obj, INNER_KEY, .{ .void = {} });
                }
            }
            const value = (try rawNext(env, source)) orelse return null;
            const mapped = try callWithIndex(env, obj, value);
            const inner = try fromValue(env, mapped);
            setProp(obj, INNER_KEY, inner);
        }
    }
    return null;
}

fn toCount(value: Types.Value) i64 {
    return switch (value) {
        .integer => |i| if (i < 0) 0 else i,
        .float => |f| if (std.math.isNan(f) or f <= 0) 0 else if (f == std.math.inf(f64)) std.math.maxInt(i64) else @intFromFloat(@trunc(f)),
        .void => 0,
        else => 0,
    };
}

fn terminalToArray(env: *Environment, receiver: Types.Value) anyerror!Types.Value {
    const arr = try Ast.ArrayObject.init(env.allocator);
    errdefer arr.deinit();
    try env.arrays.append(env.allocator, arr);
    while (try rawNext(env, receiver)) |value| {
        try arr.elements.append(env.allocator, value);
    }
    return .{ .array = arr };
}

fn dispatch(name: []const u8, args: []Types.Value, env: *Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    const receiver: Types.Value = if (args.len > 0) args[0] else .{ .void = {} };
    const rest: []Types.Value = if (args.len > 1) args[1..] else &[_]Types.Value{};

    if (std.mem.eql(u8, name, "next")) {
        if (!isWrapper(receiver)) return fail;
        const value = helperNext(env, receiver.js_object) catch {
            if (env.throw_hit) return fail;
            _ = throwError(env, "TypeError", .{ .string = "Iterator helper failed" });
            return fail;
        };
        return .{ .value = makeResult(env, value orelse .{ .void = {} }, value == null) };
    }
    if (std.mem.eql(u8, name, "@@iterator")) return .{ .value = receiver };

    if (std.mem.eql(u8, name, "map") or std.mem.eql(u8, name, "filter") or
        std.mem.eql(u8, name, "take") or std.mem.eql(u8, name, "drop") or
        std.mem.eql(u8, name, "flatMap"))
    {
        const source = fromValue(env, receiver) catch {
            _ = throwError(env, "TypeError", .{ .string = "Iterator helper called on a non-iterator" });
            return fail;
        };
        if (std.mem.eql(u8, name, "take") or std.mem.eql(u8, name, "drop")) {
            const count = if (rest.len > 0) toCount(rest[0]) else 0;
            const wrapper = createWrapper(env, source, name, null, count) catch return fail;
            return .{ .value = wrapper };
        }
        const fn_value: Types.Value = if (rest.len > 0) rest[0] else .{ .void = {} };
        if (!runtime.isCallable(fn_value)) {
            _ = throwError(env, "TypeError", .{ .string = "Iterator helper callback is not callable" });
            return fail;
        }
        const wrapper = createWrapper(env, source, name, fn_value, 0) catch return fail;
        return .{ .value = wrapper };
    }

    const source = fromValue(env, receiver) catch {
        _ = throwError(env, "TypeError", .{ .string = "Iterator helper called on a non-iterator" });
        return fail;
    };
    if (std.mem.eql(u8, name, "toArray")) {
        const value = terminalToArray(env, source) catch return fail;
        return .{ .value = value };
    }
    if (std.mem.eql(u8, name, "forEach") or std.mem.eql(u8, name, "some") or
        std.mem.eql(u8, name, "every") or std.mem.eql(u8, name, "find"))
    {
        const fn_value: Types.Value = if (rest.len > 0) rest[0] else .{ .void = {} };
        if (!runtime.isCallable(fn_value)) {
            _ = throwError(env, "TypeError", .{ .string = "Iterator helper callback is not callable" });
            return fail;
        }
        var index: i64 = 0;
        while (rawNext(env, source) catch return fail) |value| {
            var cb_args = [_]Types.Value{ value, .{ .integer = index } };
            const result = callFunctionValue(fn_value, &cb_args, env, .{ .void = {} }) catch return fail;
            index += 1;
            if (std.mem.eql(u8, name, "forEach")) continue;
            if (std.mem.eql(u8, name, "some")) {
                if (truthy(result)) return .{ .value = .{ .boolean = true } };
            } else if (std.mem.eql(u8, name, "every")) {
                if (!truthy(result)) return .{ .value = .{ .boolean = false } };
            } else if (std.mem.eql(u8, name, "find")) {
                if (truthy(result)) return .{ .value = value };
            }
        }
        if (std.mem.eql(u8, name, "some")) return .{ .value = .{ .boolean = false } };
        if (std.mem.eql(u8, name, "every")) return .{ .value = .{ .boolean = true } };
        if (std.mem.eql(u8, name, "find")) return .{ .value = .{ .void = {} } };
        return .{ .value = .{ .void = {} } };
    }
    if (std.mem.eql(u8, name, "reduce")) {
        const fn_value: Types.Value = if (rest.len > 0) rest[0] else .{ .void = {} };
        if (!runtime.isCallable(fn_value)) {
            _ = throwError(env, "TypeError", .{ .string = "Iterator helper callback is not callable" });
            return fail;
        }
        var accumulator: Types.Value = undefined;
        var index: i64 = 0;
        if (rest.len > 1) {
            accumulator = rest[1];
        } else {
            accumulator = (rawNext(env, source) catch return fail) orelse {
                _ = throwError(env, "TypeError", .{ .string = "Reduce of empty iterator with no initial value" });
                return fail;
            };
            index = 1;
        }
        while (rawNext(env, source) catch return fail) |value| {
            var cb_args = [_]Types.Value{ accumulator, value, .{ .integer = index } };
            accumulator = callFunctionValue(fn_value, &cb_args, env, .{ .void = {} }) catch return fail;
            index += 1;
        }
        return .{ .value = accumulator };
    }
    return fail;
}

fn makeMethod(comptime name: []const u8) Types.BuiltinFn {
    return struct {
        fn method(args: []Types.Value, env: *Environment) Types.BuiltinResult {
            return dispatch(name, args, env);
        }
    }.method;
}

/// The `Iterator` global is an abstract constructor: a plain call throws
/// (Node: "Constructor Iterator requires 'new'"). Direct `new Iterator()`
/// is rejected in the evaluator's NewExpression path with the abstract
/// message (which the `constructor` method entry below also carries for
/// aliased callees); the implicit/explicit `super()` paths special-case
/// `Iterator` so subclassing stays constructable like in Node.
pub fn iteratorConstructor(_: []Types.Value, env: *Environment) Types.BuiltinResult {
    _ = throwError(env, "TypeError", .{ .string = "Constructor Iterator requires 'new'" });
    return .{ .value = .{ .void = {} } };
}

pub fn iteratorAbstractConstructor(_: []Types.Value, env: *Environment) Types.BuiltinResult {
    _ = throwError(env, "TypeError", .{ .string = "Abstract class Iterator not directly constructable" });
    return .{ .value = .{ .void = {} } };
}

pub fn iteratorFrom(args: []Types.Value, env: *Environment) Types.BuiltinResult {
    const value: Types.Value = if (args.len > 0) args[0] else .{ .void = {} };
    const wrapper = fromValue(env, value) catch {
        _ = throwError(env, "TypeError", .{ .string = "Value is not an iterator" });
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = wrapper };
}

pub const ITERATOR_OBJECT = Types.BuiltinObjectImpl{
    .name = "Iterator",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "constructor", .func = iteratorAbstractConstructor, .length = 0 },
        .{ .name = "next", .func = makeMethod("next"), .length = 0, .on_prototype = false },
        .{ .name = "@@iterator", .func = makeMethod("@@iterator"), .length = 0 },
        .{ .name = "map", .func = makeMethod("map"), .length = 1 },
        .{ .name = "filter", .func = makeMethod("filter"), .length = 1 },
        .{ .name = "take", .func = makeMethod("take"), .length = 1 },
        .{ .name = "drop", .func = makeMethod("drop"), .length = 1 },
        .{ .name = "flatMap", .func = makeMethod("flatMap"), .length = 1 },
        .{ .name = "toArray", .func = makeMethod("toArray"), .length = 0 },
        .{ .name = "forEach", .func = makeMethod("forEach"), .length = 1 },
        .{ .name = "reduce", .func = makeMethod("reduce"), .length = 1 },
        .{ .name = "some", .func = makeMethod("some"), .length = 1 },
        .{ .name = "every", .func = makeMethod("every"), .length = 1 },
        .{ .name = "find", .func = makeMethod("find"), .length = 1 },
    },
    .statics = &[_]Types.BuiltinMethod{
        .{ .name = "from", .func = iteratorFrom, .length = 1 },
    },
};

/// Property access on an internal iterator (`it.map`): expose the wrapper's
/// helper as a first-class function.
pub fn getMember(env: *Environment, value: Types.Value, name: []const u8) Types.Value {
    const wrapper = fromValue(env, value) catch return .{ .void = {} };
    if (wrapper != .js_object) return .{ .void = {} };
    return wrapper.js_object.properties.get(name) orelse .{ .void = {} };
}

/// Method call on an internal iterator (`it.map(fn)`).
pub fn callMethod(env: *Environment, value: Types.Value, name: []const u8, args: []Types.Value) anyerror!Types.Value {
    const wrapper = fromValue(env, value) catch {
        _ = throwError(env, "TypeError", .{ .string = "Iterator helper called on a non-iterator" });
        return .{ .void = {} };
    };
    if (wrapper != .js_object) return .{ .void = {} };
    const method = wrapper.js_object.properties.get(name) orelse return .{ .void = {} };
    return try callFunctionValue(method, args, env, wrapper);
}
