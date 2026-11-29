const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;

const Ast = @import("ast.zig");
const Environment = @import("evaluator.zig").Environment;
const evaluate = @import("evaluator.zig").evaluate;
const drainPromiseJobs = @import("evaluator.zig").drainPromiseJobs;
const predeclareLexicals = @import("evaluator.zig").predeclareLexicals;
const Lexer = @import("lexer.zig").Lexer;
const Parser = @import("parser.zig").Parser;
const VM = @import("vm.zig").VM;
const Compiler = @import("vm.zig").Compiler;
const Chunk = @import("vm.zig").Chunk;
const initSymbolObject = @import("builtins/symbol.zig").initSymbolObject;
const objectPrototypeMod = @import("builtins/object/prototype.zig");
const typedarrayMod = @import("builtins/typedarray.zig");
const TypeChecker = @import("type_checker.zig").TypeChecker;

const use_vm = true;

test {
    _ = @import("builtins/console/log.zig");
    _ = @import("builtins/console/error.zig");
    _ = @import("builtins/console/clear.zig");
    _ = @import("builtins/console/time.zig");
}

test {
    _ = @import("builtins/array/length.zig");
    _ = @import("builtins/array/at.zig");
    _ = @import("builtins/array/pop.zig");
    _ = @import("builtins/array/push.zig");
    _ = @import("builtins/array/concat.zig");
    _ = @import("builtins/array/copyWithin.zig");
    _ = @import("builtins/array/entries.zig");
    _ = @import("builtins/array/every.zig");
    _ = @import("builtins/array/fill.zig");
    _ = @import("builtins/array/filter.zig");
    _ = @import("builtins/array/find.zig");
    _ = @import("builtins/array/findIndex.zig");
}

test {
    _ = @import("builtins/math/math.zig");
    _ = @import("builtins/math/abs.zig");
}

test {
    _ = @import("builtins/string/string.zig");
    _ = @import("builtins/string/toUpperCase.zig");
    _ = @import("builtins/string/normalize.zig");
    _ = @import("builtins/string/padEnd.zig");
    _ = @import("builtins/string/padStart.zig");
    _ = @import("builtins/string/repeat.zig");
    _ = @import("builtins/string/replace.zig");
    _ = @import("builtins/string/replaceAll.zig");
    _ = @import("builtins/string/search.zig");
    _ = @import("builtins/string/slice.zig");
    _ = @import("builtins/string/split.zig");
    _ = @import("builtins/string/startsWith.zig");
}

test {
    _ = @import("builtins/set/set.zig");
    _ = @import("builtins/map/map.zig");
}

fn openFile(filePath: []const u8, allocator: std.mem.Allocator, io: Io) ![]const u8 {
    Dir.cwd().access(io, filePath, .{}) catch {
        return error.FileNotFound;
    };

    return try Dir.cwd().readFileAlloc(io, filePath, allocator, Io.Limit.limited(10 * 1024 * 1024));
}

fn bootstrapBuiltinPrototype(allocator: std.mem.Allocator, env_: anytype, name: []const u8) !void {
    const builtin_obj = env_.getBuiltinObject(name) orelse return;
    const proto = try objectPrototypeMod.createBuiltinPrototype(allocator, &env_.objects, env_.object_prototype, name);
    try env_.registerBuiltinPrototype(name, proto);
    var method_names = try allocator.alloc([]const u8, builtin_obj.methods.len);
    defer allocator.free(method_names);
    for (builtin_obj.methods, 0..) |method, i| method_names[i] = method.name;
    try objectPrototypeMod.addMethodStubs(allocator, proto, &env_.objects, name, method_names);
    try proto.properties.put("constructor", .{ .object = @ptrCast(@alignCast(builtin_obj)) });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    // Debug builds use the safety allocator with leak detection; release builds
    // use the fast general-purpose allocator.
    const Mode = @TypeOf(builtin.mode);
    const is_debug = if (@hasField(Mode, "debug")) builtin.mode == .debug else builtin.mode == .Debug;
    var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
    defer if (is_debug) {
        if (debug_allocator.deinit() == .leak) {
            @panic("MEMORY LEAK DETECTED");
        }
    };
    const allocator = if (is_debug) debug_allocator.allocator() else std.heap.smp_allocator;

    var args_it = std.process.Args.Iterator.init(init.minimal.args);
    defer args_it.deinit();

    _ = args_it.next();

    const cmd = args_it.next() orelse {
        std.debug.print("Usage: lou run <filename>\n", .{});
        return;
    };

    if (!std.mem.eql(u8, cmd, "run")) {
        std.debug.print("Usage: lou run <filename>\n", .{});
        return;
    }

    const filePath = args_it.next() orelse {
        std.debug.print("Usage: lou run <filename>\n", .{});
        return;
    };

    const content = try openFile(filePath, allocator, io);
    defer allocator.free(content);

    var lexer = Lexer.initWithAllocator(content, allocator);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();

    // --- Type checking pass ---
    // File extension policy:
    //   .lou, .ts → run type checking pass
    //   .js       → skip type checking (plain JavaScript interop)
    //   other     → skip type checking
    const ext = if (std.mem.lastIndexOfScalar(u8, filePath, '.')) |dot_idx| filePath[dot_idx..] else "";
    const should_typecheck = std.mem.eql(u8, ext, ".lou") or std.mem.eql(u8, ext, ".ts");

    if (should_typecheck) {
        var type_checker = TypeChecker.init(allocator, filePath);
        try type_checker.check(program);
        if (type_checker.has_errors) {
            std.debug.print("Type checking failed for: {s}\n", .{filePath});
            return;
        }
    }

    var env_ = try Environment.initWithIo(allocator, null, io);
    env_.source_name = filePath;
    env_.ansi_disabled =
        if (init.environ_map.get("NO_COLOR")) |value| value.len > 0
        else if (init.environ_map.get("TERM")) |term| std.mem.eql(u8, term, "dumb")
        else false;
    // Bootstrap Object.prototype singleton so plain object literals
    // created later inherit it via their `.prototype` field.
    env_.object_prototype = try objectPrototypeMod.createObjectPrototype(allocator, &env_.objects);
    try env_.registerBuiltinPrototype("Object", env_.object_prototype.?);
    env_.array_prototype = try objectPrototypeMod.createBuiltinPrototype(allocator, &env_.objects, env_.object_prototype, "Array");
    try env_.registerBuiltinPrototype("Array", env_.array_prototype.?);
    const array_proto_methods = [_][]const u8{
        "at",         "concat",    "copyWithin", "entries",  "every",
        "fill",       "filter",    "find",       "findIndex", "findLast",
        "findLastIndex", "flat",    "flatMap",    "forEach",  "includes",
        "indexOf",    "join",      "keys",       "lastIndexOf", "map",
        "pop",        "push",      "reduce",     "reduceRight", "reverse",
        "shift",      "slice",     "some",       "sort",     "splice",
        "unshift",    "values",    "with",       "toReversed", "toSorted",
        "toSpliced",  "toString",
    };
    try objectPrototypeMod.addMethodStubs(allocator, env_.array_prototype.?, &env_.objects, "Array", &array_proto_methods);
    if (env_.array_prototype.?.properties.get("values")) |array_values_stub| {
        try env_.array_prototype.?.properties.put("@@iterator", array_values_stub);
    }
    if (env_.getBuiltinObject("Array")) |array_ctor| {
        try env_.array_prototype.?.properties.put("constructor", .{ .object = @ptrCast(@alignCast(array_ctor)) });
    }
    env_.function_prototype = try objectPrototypeMod.createBuiltinPrototype(allocator, &env_.objects, env_.object_prototype, "Function");
    try env_.registerBuiltinPrototype("Function", env_.function_prototype.?);
    const function_proto_methods = [_][]const u8{ "toString", "call", "apply", "bind" };
    try objectPrototypeMod.addMethodStubs(allocator, env_.function_prototype.?, &env_.objects, "Function", &function_proto_methods);
    if (env_.getBuiltinObject("Function")) |function_ctor| {
        try env_.function_prototype.?.properties.put("constructor", .{ .object = @ptrCast(@alignCast(function_ctor)) });
    }
    if (env_.getBuiltinObject("Object")) |object_ctor| {
        try env_.object_prototype.?.properties.put("constructor", .{ .object = @ptrCast(@alignCast(object_ctor)) });
    }
    const extra_prototypes = [_][]const u8{
        "String",       "Number",        "Boolean",      "BigInt",
        "Date",         "RegExp",        "Map",          "Set",
        "Promise",      "Error",         "TypeError",    "RangeError",
        "ReferenceError", "SyntaxError", "EvalError",    "URIError",
        "WeakMap",      "WeakSet",       "WeakRef",      "FinalizationRegistry",
        "DisposableStack", "ArrayBuffer", "SharedArrayBuffer", "DataView",
        "Int8Array",    "Uint8Array",    "Uint8ClampedArray", "Int16Array",
        "Uint16Array",  "Int32Array",    "Uint32Array",  "Float32Array",
        "Float64Array", "BigInt64Array", "BigUint64Array",
    };
    for (extra_prototypes) |name| try bootstrapBuiltinPrototype(allocator, &env_, name);
    // Typed arrays share one method table (TypedArray.prototype); the
    // constructors themselves expose no methods, so bootstrap each
    // concrete prototype from that shared table.
    const typed_array_names = [_][]const u8{
        "Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array",
        "Uint16Array", "Int32Array", "Uint32Array", "Float32Array",
        "Float64Array", "BigInt64Array", "BigUint64Array",
    };
    const typed_array_methods = [_][]const u8{
        "set", "subarray", "slice", "fill", "copyWithin", "map", "filter",
        "reduce", "reduceRight", "forEach", "find", "findIndex", "some",
        "every", "includes", "indexOf", "join", "reverse", "sort", "at",
        "keys", "values", "entries", "toString", "@@iterator",
    };
    const typed_array_proto = try objectPrototypeMod.createBuiltinPrototype(allocator, &env_.objects, env_.object_prototype, "TypedArray");
    {
        const getter = try Ast.ObjectValue.init(allocator);
        try env_.objects.append(allocator, getter);
        try getter.properties.put("@@native", .{ .string = "BuiltinMethod" });
        try getter.properties.put("@@callable", .{ .boolean = true });
        try getter.properties.put("@@builtin", .{ .string = "TypedArray" });
        try getter.properties.put("@@method", .{ .string = "byteLength" });
        const accessor = try Ast.ObjectValue.init(allocator);
        try env_.objects.append(allocator, accessor);
        try accessor.properties.put("@@native", .{ .string = "Accessor" });
        try accessor.properties.put("get", .{ .js_object = getter });
        try accessor.properties.put("set", .{ .void = {} });
        try typed_array_proto.properties.put("byteLength", .{ .js_object = accessor });
    }
    for (typed_array_names) |name| {
        const proto = env_.getBuiltinPrototype(name) orelse continue;
        proto.prototype = typed_array_proto;
        try objectPrototypeMod.addMethodStubs(allocator, proto, &env_.objects, "TypedArray", &typed_array_methods);
    }
    defer env_.deinit();

    var dir_buf: []const u8 = ".";
    if (std.mem.lastIndexOfScalar(u8, filePath, '/')) |idx| {
        dir_buf = filePath[0..idx];
    }

    env_.module_dir = dir_buf;

    const symbol_obj = try initSymbolObject(&env_);
    {
        const symbol_proto = try objectPrototypeMod.createBuiltinPrototype(allocator, &env_.objects, env_.object_prototype, "Symbol");
        try env_.registerBuiltinPrototype("Symbol", symbol_proto);
        const symbol_proto_methods = [_][]const u8{ "toString", "valueOf" };
        try objectPrototypeMod.addMethodStubs(allocator, symbol_proto, &env_.objects, "Symbol", &symbol_proto_methods);
        try symbol_proto.properties.put("constructor", .{ .js_object = symbol_obj });
        try symbol_obj.properties.put("prototype", .{ .js_object = symbol_proto });
    }

    // Register eval builtin
    try env_.builtins.put("eval", @import("evaluator.zig").evalFn);

    // ES global constants
    try env_.setConstant("NaN", .{ .float = std.math.nan(f64) });
    try env_.setConstant("Infinity", .{ .float = std.math.inf(f64) });

    // globalThis — the global object (js_object wrapper for the root environment).
    // Set a self-referencing "globalThis" property so globalThis.globalThis === globalThis.
    const global_this_obj = try Ast.ObjectValue.init(allocator);
    try env_.objects.append(allocator, global_this_obj);
    env_.global_this = global_this_obj;
    try global_this_obj.properties.put("globalThis", .{ .js_object = global_this_obj });
    try global_this_obj.properties.put("NaN", .{ .float = std.math.nan(f64) });
    try global_this_obj.properties.put("Infinity", .{ .float = std.math.inf(f64) });
    try global_this_obj.properties.put("undefined", .{ .void = {} });
    for ([_][]const u8{ "NaN", "Infinity", "undefined" }) |const_name| {
        try global_this_obj.setDescriptor(const_name, .{ .writable = false, .enumerable = false, .configurable = false });
    }
    if (env_.getBuiltinObject("Function")) |function_ctor| {
        try global_this_obj.properties.put("Function", .{ .object = @ptrCast(@alignCast(function_ctor)) });
    }
    try global_this_obj.properties.put("Symbol", .{ .js_object = symbol_obj });
    try env_.setConstant("globalThis", .{ .js_object = global_this_obj });
    try env_.set("this", .{ .js_object = global_this_obj });

    // Script-level strict mode directive.
    if (program.len > 0 and program[0].* == .StringLiteral and std.mem.eql(u8, program[0].StringLiteral.value, "use strict")) {
        env_.strict = true;
    }

    // Reserve top-level lexical bindings and instantiate `var`/function
    // declarations before the first statement runs.
    predeclareLexicals(&env_, program);

    // Async/await and Promise need evaluator-level continuations and the
    // promise job queue; run those programs through the evaluator so the VM
    // does not need a suspension opcode.
    const needs_evaluator = std.mem.indexOf(u8, content, "async") != null or
        std.mem.indexOf(u8, content, "await") != null or
        std.mem.indexOf(u8, content, "Promise") != null or
        std.mem.indexOf(u8, content, "Proxy") != null or
        // Direct eval needs the evaluator frame environment; the VM cannot
        // yet carry a first-class reference across the RHS of an assignment.
        std.mem.indexOf(u8, content, "eval(") != null;

    if (use_vm and !needs_evaluator) {
        var chunk = Chunk.init(allocator);
        defer chunk.deinit();
        var comp = Compiler.init(&env_);
        comp.compile(program, &chunk);
        if (comp.compile_error) |err| {
            comp.deinit();
            if (comp.compile_error_line > 0) {
                std.debug.print("Error at line {d}: {s}\n", .{ comp.compile_error_line, err });
            } else {
                std.debug.print("Error: {s}\n", .{err});
            }
            return error.CompileError;
        }
        var vm = VM.init(&env_);
        vm.compiled_chunks = comp.compiled_chunks; // Transfer ownership
        // Prevent Compiler deinit from double-freeing the chunks
        comp.compiled_chunks = std.StringHashMap(*Chunk).init(allocator);
        comp.deinit();
        defer vm.deinit();
        try vm.interpret(&chunk);
    } else {
        for (program) |stmt| {
            _ = try evaluate(stmt, &env_);
        }
    }
    drainPromiseJobs(&env_);
}
