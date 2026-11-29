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

fn truthyDone(value: Value) bool {
    return switch (value) {
        .boolean => |b| b,
        .void, .null => false,
        .integer => |n| n != 0,
        .float => |f| f != 0.0,
        else => true,
    };
}

fn rememberRecord(env: *Environment, rec: *ast.ObjectValue, key: []const u8) Value {
    if (key.len == 0) return .{ .js_object = rec };
    rec.properties.put("@@key", .{ .string = key }) catch {};
    const gen_env = env.generatorEnv();
    if (gen_env.pattern_record_count < gen_env.pattern_records.len) {
        const i = gen_env.pattern_record_count;
        gen_env.pattern_records[i] = rec;
        gen_env.pattern_record_keys[i] = key;
        gen_env.pattern_record_count += 1;
    }
    return .{ .js_object = rec };
}

fn findRecord(env: *Environment, key: []const u8) ?*ast.ObjectValue {
    if (key.len == 0) return null;
    const gen_env = env.generatorEnv();
    var i: usize = 0;
    while (i < gen_env.pattern_record_count) : (i += 1) {
        if (gen_env.pattern_record_keys[i]) |k| {
            if (std.mem.eql(u8, k, key)) return gen_env.pattern_records[i];
        }
    }
    return null;
}

fn makeRecord(env: *Environment, iterator: Value, next_fn: Value) !*ast.ObjectValue {
    var rec = try ast.ObjectValue.init(env.allocator);
    errdefer rec.deinit();
    try rec.properties.put("@@iter", iterator);
    try rec.properties.put("@@next", next_fn);
    try rec.properties.put("@@done", .{ .boolean = false });
    try rec.properties.put("@@kind", .{ .string = "object" });
    try env.objects.append(env.allocator, rec);
    return rec;
}

fn makeStringRecord(env: *Environment, source: []const u8) !*ast.ObjectValue {
    var rec = try ast.ObjectValue.init(env.allocator);
    errdefer rec.deinit();
    try rec.properties.put("@@kind", .{ .string = "string" });
    try rec.properties.put("@@string", .{ .string = source });
    try rec.properties.put("@@index", .{ .integer = 0 });
    try rec.properties.put("@@done", .{ .boolean = false });
    try env.objects.append(env.allocator, rec);
    return rec;
}

fn recordKind(rec: *ast.ObjectValue) []const u8 {
    const kind = rec.properties.get("@@kind") orelse return "object";
    return switch (kind) {
        .string => |s| s,
        else => "object",
    };
}

fn nextFromString(env: *Environment, rec: *ast.ObjectValue) !Step {
    _ = env;
    const source = switch (rec.properties.get("@@string") orelse return .{ .done = true, .value = .{ .void = {} } }) {
        .string => |s| s,
        else => "",
    };
    const index = switch (rec.properties.get("@@index") orelse Value{ .integer = 0 }) {
        .integer => |n| if (n >= 0) @as(usize, @intCast(n)) else 0,
        else => 0,
    };
    if (index >= source.len) {
        try rec.properties.put("@@done", .{ .boolean = true });
        return .{ .done = true, .value = .{ .void = {} } };
    }
    const cp_len = std.unicode.utf8ByteSequenceLength(source[index]) catch 1;
    const end = @min(index + cp_len, source.len);
    try rec.properties.put("@@index", .{ .integer = @intCast(end) });
    return .{ .done = false, .value = .{ .string = source[index..end] } };
}

const Step = struct { done: bool, value: Value };

fn nextInternal(env: *Environment, rec: *ast.ObjectValue) anyerror!Step {
    if (rec.properties.get("@@done")) |done| {
        if (truthyDone(done)) return .{ .done = true, .value = .{ .void = {} } };
    }
    if (std.mem.eql(u8, recordKind(rec), "string")) return try nextFromString(env, rec);
    const iterator = rec.properties.get("@@iter") orelse {
        _ = throwType(env, "Iterator record is invalid");
        return error.Thrown;
    };
    var step: Value = undefined;
    if (iterator == .generator) {
        step = evaluator.evaluateGeneratorNext(iterator.generator, env) catch |err| {
            rec.properties.put("@@done", .{ .boolean = true }) catch {};
            return err;
        };
    } else if (iterator == .iterator) {
        step = iterator.iterator.next(env.allocator, &env.arrays, &env.objects);
    } else {
        const next_fn = rec.properties.get("@@next") orelse {
            _ = throwType(env, "Iterator has no next method");
            return error.Thrown;
        };
        step = evaluator.callFunctionValue(next_fn, &[_]Value{}, env, iterator) catch |err| {
            rec.properties.put("@@done", .{ .boolean = true }) catch {};
            return err;
        };
    }
    if (step != .js_object) {
        _ = throwType(env, "Iterator result is not an object");
        return error.Thrown;
    }
    const done_val = (try getProp(env, step.js_object, "done")) orelse Value{ .void = {} };
    if (truthyDone(done_val)) {
        try rec.properties.put("@@done", .{ .boolean = true });
        return .{ .done = true, .value = .{ .void = {} } };
    }
    const value = (try getProp(env, step.js_object, "value")) orelse Value{ .void = {} };
    return .{ .done = false, .value = value };
}

pub fn DestructureOpen(args: []Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return throwType(env, "Destructuring requires a value");
    const source = args[0];
    const key: []const u8 = if (args.len > 1 and args[1] == .string) args[1].string else "";
    if (findRecord(env, key)) |existing| return .{ .value = .{ .js_object = existing } };
    switch (source) {
        .string => |s| {
            const rec = makeStringRecord(env, s) catch return .{ .value = .{ .void = {} } };
            return .{ .value = rememberRecord(env, rec, key) };
        },
        .generator, .iterator => {
            const rec = makeRecord(env, source, .{ .void = {} }) catch return .{ .value = .{ .void = {} } };
            return .{ .value = rememberRecord(env, rec, key) };
        },
        .array => {
            const proto = env.getBuiltinPrototype("Array") orelse return throwType(env, "Array is not iterable");
            const method = (getProp(env, proto, "@@iterator") catch return .{ .value = .{ .void = {} } }) orelse
                return throwType(env, "Array is not iterable");
            const iterator = evaluator.callFunctionValue(method, &[_]Value{}, env, source) catch return .{ .value = .{ .void = {} } };
            const rec = makeRecord(env, iterator, .{ .void = {} }) catch return .{ .value = .{ .void = {} } };
            return .{ .value = rememberRecord(env, rec, key) };
        },
        .js_object => |obj| {
            const method = (getProp(env, obj, "@@iterator") catch return .{ .value = .{ .void = {} } }) orelse
                return throwType(env, "Value is not iterable");
            const iterator = evaluator.callFunctionValue(method, &[_]Value{}, env, source) catch return .{ .value = .{ .void = {} } };
            const next_fn: Value = if (iterator == .js_object)
                (getProp(env, iterator.js_object, "next") catch return .{ .value = .{ .void = {} } }) orelse .{ .void = {} }
            else
                .{ .void = {} };
            const rec = makeRecord(env, iterator, next_fn) catch return .{ .value = .{ .void = {} } };
            return .{ .value = rememberRecord(env, rec, key) };
        },
        .void, .null => return throwType(env, "Cannot destructure null or undefined"),
        else => return throwType(env, "Value is not iterable"),
    }
}

pub fn DestructureNext(args: []Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return throwType(env, "Iterator record is invalid");
    const rec = args[0].js_object;
    const index: usize = if (args.len > 1 and args[1] == .integer and args[1].integer >= 0) @intCast(args[1].integer) else 0;
    const cache_key = std.fmt.allocPrint(env.allocator, "@@step{d}", .{index}) catch return .{ .value = .{ .void = {} } };
    env.root().owned_strings.append(env.allocator, cache_key) catch {};
    if (rec.properties.get(cache_key)) |cached| return .{ .value = cached };
    const step = nextInternal(env, rec) catch return .{ .value = .{ .void = {} } };
    var arr = ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    errdefer arr.deinit();
    arr.elements.append(env.allocator, .{ .boolean = step.done }) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    arr.elements.append(env.allocator, step.value) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const out = Value{ .array = arr };
    rec.properties.put(cache_key, out) catch {};
    return .{ .value = out };
}

pub fn DestructureRest(args: []Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return throwType(env, "Iterator record is invalid");
    const rec = args[0].js_object;
    const index: usize = if (args.len > 1 and args[1] == .integer and args[1].integer >= 0) @intCast(args[1].integer) else 0;
    const cache_key = std.fmt.allocPrint(env.allocator, "@@rest{d}", .{index}) catch return .{ .value = .{ .void = {} } };
    env.root().owned_strings.append(env.allocator, cache_key) catch {};
    if (rec.properties.get(cache_key)) |cached| return .{ .value = cached };
    var arr = ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    errdefer arr.deinit();
    while (true) {
        const step = nextInternal(env, rec) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
        if (step.done) break;
        arr.elements.append(env.allocator, step.value) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
    }
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const out = Value{ .array = arr };
    rec.properties.put(cache_key, out) catch {};
    return .{ .value = out };
}

fn restoreThrow(env: *Environment, value: Value) void {
    env.throw_hit = true;
    env.throw_value = value;
}

fn forgetRecord(env: *Environment, rec: *ast.ObjectValue) void {
    const key = switch (rec.properties.get("@@key") orelse return) {
        .string => |s| s,
        else => return,
    };
    const gen_env = env.generatorEnv();
    var i: usize = 0;
    while (i < gen_env.pattern_record_count) : (i += 1) {
        if (gen_env.pattern_records[i] == rec) {
            var j = i;
            while (j + 1 < gen_env.pattern_record_count) : (j += 1) {
                gen_env.pattern_records[j] = gen_env.pattern_records[j + 1];
                gen_env.pattern_record_keys[j] = gen_env.pattern_record_keys[j + 1];
            }
            gen_env.pattern_record_count -= 1;
            gen_env.pattern_records[gen_env.pattern_record_count] = null;
            gen_env.pattern_record_keys[gen_env.pattern_record_count] = null;
            _ = key;
            return;
        }
    }
}

pub fn DestructureClose(args: []Value, env: *Environment) BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const rec = args[0].js_object;
    forgetRecord(env, rec);
    if (rec.properties.get("@@done")) |done| {
        if (truthyDone(done)) return .{ .value = .{ .void = {} } };
    }
    rec.properties.put("@@done", .{ .boolean = true }) catch return .{ .value = .{ .void = {} } };
    const had_throw = env.throw_hit;
    const original = env.throw_value;
    const iterator = rec.properties.get("@@iter") orelse return .{ .value = .{ .void = {} } };
    if (iterator != .js_object) {
        if (had_throw) restoreThrow(env, original);
        return .{ .value = .{ .void = {} } };
    }
    const return_get = getProp(env, iterator.js_object, "return") catch {
        if (had_throw) restoreThrow(env, original);
        return .{ .value = .{ .void = {} } };
    };
    const return_fn = return_get orelse {
        if (had_throw) restoreThrow(env, original);
        return .{ .value = .{ .void = {} } };
    };
    if (return_fn == .void or return_fn == .null) {
        if (had_throw) restoreThrow(env, original);
        return .{ .value = .{ .void = {} } };
    }
    if (!evaluator.isCallableValue(return_fn)) {
        if (had_throw) {
            restoreThrow(env, original);
            return .{ .value = .{ .void = {} } };
        }
        return throwType(env, "Iterator return method is not callable");
    }
    const result = evaluator.callFunctionValue(return_fn, &[_]Value{}, env, iterator) catch {
        if (had_throw) restoreThrow(env, original);
        return .{ .value = .{ .void = {} } };
    };
    if (had_throw) {
        restoreThrow(env, original);
        return .{ .value = .{ .void = {} } };
    }
    if (result == .void or result == .null) return throwType(env, "Iterator return method did not return an object");
    return .{ .value = .{ .void = {} } };
}

pub fn DestructureToPropertyKey(args: []Value, env: *Environment) BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    const key = evaluator.ocKeyString(args[0], env) catch return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = key } };
}
