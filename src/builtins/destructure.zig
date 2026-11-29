const std = @import("std");
const Types = @import("../types/types.zig");
const ast = @import("../ast.zig");
const evaluator = @import("../evaluator.zig");
const throwError = @import("error.zig").throwError;

const Value = Types.Value;
const Environment = Types.Environment;
const BuiltinResult = Types.BuiltinResult;

fn throwType(env: *Environment, message: []const u8) BuiltinResult {
    _ = throwError(env, "TypeError", .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn getProp(env: *Environment, obj: *ast.ObjectValue, key: []const u8) anyerror!?Value {
    return evaluator.getObjectProperty(env, obj, key);
}

fn appendValue(env: *Environment, arr: *ast.ArrayObject, value: Value) !void {
    try arr.elements.append(env.allocator, value);
}

fn closeIterator(env: *Environment, iterator: Value) anyerror!void {
    if (iterator != .js_object) return;
    const return_fn = (try getProp(env, iterator.js_object, "return")) orelse return;
    if (return_fn == .void or return_fn == .null) return;
    const result = try evaluator.callFunctionValue(return_fn, &[_]Value{}, env, iterator);
    if (result == .void or result == .null) {
        _ = throwType(env, "Iterator return method did not return an object");
        return error.Thrown;
    }
}

fn consumeGenerator(env: *Environment, arr: *ast.ArrayObject, gen: *ast.GeneratorObject, limit: usize, consume_all: bool) anyerror!void {
    var done = false;
    var index: usize = 0;
    while (consume_all or index < limit) {
        const step = try evaluator.evaluateGeneratorNext(gen, env);
        if (step != .js_object) {
            _ = throwType(env, "Iterator result is not an object");
            return error.Thrown;
        }
        const done_val = (try getProp(env, step.js_object, "done")) orelse Value{ .void = {} };
        done = switch (done_val) {
            .boolean => |b| b,
            .void, .null => false,
            .integer => |n| n != 0,
            .float => |f| f != 0.0,
            else => true,
        };
        if (done) break;
        const value_val = (try getProp(env, step.js_object, "value")) orelse Value{ .void = {} };
        try appendValue(env, arr, value_val);
        index += 1;
    }
    if (!done and !consume_all) _ = try evaluator.evaluateGeneratorReturn(gen, env, &[_]Value{});
}

fn consumeIterator(env: *Environment, arr: *ast.ArrayObject, iterator: Value, limit: usize, consume_all: bool) anyerror!void {
    if (iterator == .iterator) {
        var index: usize = 0;
        while (consume_all or index < limit) {
            const step = iterator.iterator.next(env.allocator, &env.arrays, &env.objects);
            if (step != .js_object) break;
            const done_val = step.js_object.properties.get("done") orelse Value{ .boolean = true };
            const done = switch (done_val) {
                .boolean => |b| b,
                .void, .null => false,
                else => true,
            };
            if (done) break;
            const value_val = step.js_object.properties.get("value") orelse Value{ .void = {} };
            try appendValue(env, arr, value_val);
            index += 1;
        }
        return;
    }
    if (iterator != .js_object) {
        _ = throwType(env, "Iterator method did not return an object");
        return error.Thrown;
    }
    const next_method = try getProp(env, iterator.js_object, "next");
    const next_fn = next_method orelse {
        _ = throwType(env, "Iterator has no next method");
        return error.Thrown;
    };
    var done = false;
    var index: usize = 0;
    while (consume_all or index < limit) {
        const step = try evaluator.callFunctionValue(next_fn, &[_]Value{}, env, iterator);
        if (step != .js_object) {
            _ = throwType(env, "Iterator result is not an object");
            return error.Thrown;
        }
        const done_val = (try getProp(env, step.js_object, "done")) orelse Value{ .void = {} };
        done = switch (done_val) {
            .boolean => |b| b,
            .void, .null => false,
            .integer => |n| n != 0,
            .float => |f| f != 0.0,
            else => true,
        };
        if (done) break;
        const value_val = (try getProp(env, step.js_object, "value")) orelse Value{ .void = {} };
        try appendValue(env, arr, value_val);
        index += 1;
    }
    if (!done and !consume_all) try closeIterator(env, iterator);
}

pub fn DestructureToArray(args: []Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return throwType(env, "Destructuring requires a value");
    const source = args[0];
    var limit: usize = 0;
    if (args.len > 1) {
        switch (args[1]) {
            .integer => |n| if (n > 0) {
                limit = @intCast(n);
            },
            .float => |f| if (f > 0) {
                limit = @intFromFloat(f);
            },
            else => {},
        }
    }
    const consume_all = args.len > 2 and switch (args[2]) {
        .boolean => |b| b,
        else => false,
    };

    const arr = ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch return .{ .value = .{ .void = {} } };

    switch (source) {
        .array => |src| {
            if (env.getBuiltinPrototype("Array")) |proto| {
                const method = (getProp(env, proto, "@@iterator") catch return .{ .value = .{ .void = {} } }) orelse
                    return throwType(env, "Array is not iterable");
                const iterator = evaluator.callFunctionValue(method, &[_]Value{}, env, source) catch return .{ .value = .{ .void = {} } };
                if (iterator == .generator) {
                    consumeGenerator(env, arr, iterator.generator, limit, consume_all) catch return .{ .value = .{ .void = {} } };
                } else {
                    consumeIterator(env, arr, iterator, limit, consume_all) catch return .{ .value = .{ .void = {} } };
                }
                return .{ .value = .{ .array = arr } };
            }
            const count = if (consume_all) src.elements.items.len else @min(limit, src.elements.items.len);
            var i: usize = 0;
            while (i < count) : (i += 1) {
                const elem = src.elements.items[i];
                appendValue(env, arr, if (elem == .hole) .{ .void = {} } else elem) catch return .{ .value = .{ .void = {} } };
            }
            return .{ .value = .{ .array = arr } };
        },
        .string => |s| {
            const count = if (consume_all) s.len else @min(limit, s.len);
            var i: usize = 0;
            while (i < count) : (i += 1) {
                appendValue(env, arr, .{ .string = s[i .. i + 1] }) catch return .{ .value = .{ .void = {} } };
            }
            return .{ .value = .{ .array = arr } };
        },
        .void, .null => return throwType(env, "Cannot destructure null or undefined"),
        .integer, .float, .boolean, .big_int, .symbol => return throwType(env, "Value is not iterable"),
        .generator => |gen| {
            consumeGenerator(env, arr, gen, limit, consume_all) catch return .{ .value = .{ .void = {} } };
            return .{ .value = .{ .array = arr } };
        },
        .js_object => |obj| {
            const iterator_method = getProp(env, obj, "@@iterator") catch return .{ .value = .{ .void = {} } };
            const method = iterator_method orelse return throwType(env, "Value is not iterable");
            const iterator = evaluator.callFunctionValue(method, &[_]Value{}, env, source) catch return .{ .value = .{ .void = {} } };
            if (iterator == .generator) {
                consumeGenerator(env, arr, iterator.generator, limit, consume_all) catch return .{ .value = .{ .void = {} } };
            } else {
                consumeIterator(env, arr, iterator, limit, consume_all) catch return .{ .value = .{ .void = {} } };
            }
            return .{ .value = .{ .array = arr } };
        },
        .object => return throwType(env, "Value is not iterable"),
        else => return throwType(env, "Value is not iterable"),
    }
}