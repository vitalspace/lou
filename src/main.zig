const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;

const Ast = @import("ast.zig");
const Types = @import("types/types.zig");
const Environment = @import("evaluator.zig").Environment;
const evaluate = @import("evaluator.zig").evaluate;
const drainPromiseJobs = @import("evaluator.zig").drainPromiseJobs;
const runEventLoop = @import("event_loop.zig").runEventLoop;
const platform = @import("platform.zig");
const predeclareLexicals = @import("evaluator.zig").predeclareLexicals;
const disposePendingDisposables = @import("evaluator.zig").disposePendingDisposables;
const Lexer = @import("lexer.zig").Lexer;
const Parser = @import("parser.zig").Parser;
const VM = @import("vm.zig").VM;
const Compiler = @import("vm.zig").Compiler;
const Chunk = @import("vm.zig").Chunk;
const initSymbolObject = @import("builtins/symbol.zig").initSymbolObject;
const objectPrototypeMod = @import("builtins/object/prototype.zig");
const typedarrayMod = @import("builtins/typedarray.zig");
const setMod = @import("builtins/set/set.zig");
const mapMod = @import("builtins/map/map.zig");
const regexpMod = @import("builtins/regex/regexp.zig");
const intlMod = @import("builtins/intl/intl.zig");
const TypeChecker = @import("type_checker.zig").TypeChecker;
const TsConfig = @import("tsconfig.zig");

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

/// Install `get size()` on a collection prototype. The getter is a builtin
/// method stub, so it stays first-class:
/// `Object.getOwnPropertyDescriptor(Set.prototype, "size").get.call(set)`.
fn installSizeAccessor(allocator: std.mem.Allocator, env_: anytype, proto: *Ast.ObjectValue, builtin_name: []const u8) !void {
    const getter = try Ast.ObjectValue.init(allocator);
    try env_.objects.append(allocator, getter);
    getter.prototype = env_.functionPrototype();
    try getter.slotSet("@@native", .{ .string = "BuiltinMethod" });
    try getter.slotSet("@@callable", .{ .boolean = true });
    try getter.slotSet("@@builtin", .{ .string = builtin_name });
    try getter.slotSet("@@method", .{ .string = "get" });
    const accessor = try Ast.ObjectValue.init(allocator);
    try env_.objects.append(allocator, accessor);
    try accessor.slotSet("@@native", .{ .string = "Accessor" });
    try accessor.properties.put("get", .{ .js_object = getter });
    try accessor.properties.put("set", .{ .void = {} });
    try proto.properties.put("size", .{ .js_object = accessor });
}

/// Install one prototype accessor whose getter is a builtin method stub
/// dispatching to `builtin_name.method_name` (name `get <prop>`).
fn installPrototypeAccessor(allocator: std.mem.Allocator, env_: anytype, proto: *Ast.ObjectValue, prop: []const u8, builtin_name: []const u8, method_name: []const u8) !void {
    const getter = try Ast.ObjectValue.init(allocator);
    try env_.objects.append(allocator, getter);
    getter.prototype = env_.functionPrototype();
    try getter.slotSet("@@native", .{ .string = "BuiltinMethod" });
    try getter.slotSet("@@callable", .{ .boolean = true });
    try getter.slotSet("@@builtin", .{ .string = builtin_name });
    try getter.slotSet("@@method", .{ .string = method_name });
    const getter_name = try std.fmt.allocPrint(allocator, "get {s}", .{prop});
    try env_.owned_strings.append(allocator, getter_name);
    try getter.properties.put("name", .{ .string = getter_name });
    try getter.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
    try getter.properties.put("length", .{ .integer = 0 });
    try getter.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
    const accessor = try Ast.ObjectValue.init(allocator);
    try env_.objects.append(allocator, accessor);
    try accessor.slotSet("@@native", .{ .string = "Accessor" });
    try accessor.properties.put("get", .{ .js_object = getter });
    try accessor.properties.put("set", .{ .void = {} });
    try proto.properties.put(prop, .{ .js_object = accessor });
    try proto.setDescriptor(prop, .{ .writable = false, .enumerable = false, .configurable = true });
}

/// Install the `Intl.Locale` data getters (`baseName`, `language`, ...)
/// on its prototype. The values live in `@@` slots on the instance.
fn installLocaleAccessors(allocator: std.mem.Allocator, env_: anytype, proto: *Ast.ObjectValue) !void {
    const props = [_][2][]const u8{
        .{ "baseName", "getBaseName" },
        .{ "language", "getLanguage" },
        .{ "script", "getScript" },
        .{ "region", "getRegion" },
        .{ "calendar", "getCalendar" },
        .{ "hourCycle", "getHourCycle" },
        .{ "numberingSystem", "getNumberingSystem" },
    };
    for (props) |pair| {
        try installPrototypeAccessor(allocator, env_, proto, pair[0], "LocaleGetter", pair[1]);
    }
}

/// Function.prototype is itself a callable function that returns undefined.
fn emptyFunction(_: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    return .{ .value = .{ .void = {} } };
}

fn bootstrapBuiltinPrototype(allocator: std.mem.Allocator, env_: anytype, name: []const u8) !void {
    const builtin_obj = env_.getBuiltinObject(name) orelse return;
    const proto = try objectPrototypeMod.createBuiltinPrototype(allocator, &env_.objects, env_.object_prototype, name);
    try env_.registerBuiltinPrototype(name, proto);
    var method_names = try allocator.alloc([]const u8, builtin_obj.methods.len);
    defer allocator.free(method_names);
    var method_lengths = try allocator.alloc(?u8, builtin_obj.methods.len);
    defer allocator.free(method_lengths);
    var method_count: usize = 0;
    for (builtin_obj.methods) |method| {
        if (!method.on_prototype) continue;
        method_names[method_count] = method.name;
        method_lengths[method_count] = method.length;
        method_count += 1;
    }
    try objectPrototypeMod.addMethodStubsWithLengths(allocator, proto, &env_.objects, name, method_names[0..method_count], method_lengths[0..method_count]);
    try proto.properties.put("constructor", .{ .object = @ptrCast(@alignCast(builtin_obj)) });
    if (Types.errorPrototypeName(name)) |err_name| {
        try proto.properties.put("name", .{ .string = err_name });
        try proto.setDescriptor("name", .{ .writable = true, .enumerable = false, .configurable = true });
        try proto.properties.put("message", .{ .string = "" });
        try proto.setDescriptor("message", .{ .writable = true, .enumerable = false, .configurable = true });
    }
}

fn runMainWrapped(init: std.process.Init, result: *?anyerror) void {
    runMain(init) catch |err| {
        result.* = err;
    };
}

/// Entry point: the tree-walking evaluator and VM recurse in proportion
/// to JS call depth, so run the program on a thread with a large stack
/// instead of overflowing the default main-thread stack on moderately
/// deep (but legitimate) JS recursion.
pub fn main(init: std.process.Init) !void {
    var result: ?anyerror = null;
    const sizes = [_]usize{ 1 << 30, 1 << 28, 1 << 26 };
    for (sizes) |stack_size| {
        var thread = std.Thread.spawn(.{ .stack_size = stack_size }, runMainWrapped, .{ init, &result }) catch continue;
        thread.join();
        if (result) |err| return err;
        return;
    }
    return runMain(init);
}

fn runMain(init: std.process.Init) !void {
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

    var tsconfig_path: ?[]const u8 = null;
    var no_tsconfig = false;
    var filePath: ?[]const u8 = null;

    var argv = try std.ArrayList([]const u8).initCapacity(allocator, 4);
    defer argv.deinit(allocator);
    try argv.append(allocator, "lou");
    while (args_it.next()) |arg| {
        if (filePath == null and std.mem.eql(u8, arg, "--tsconfig")) {
            tsconfig_path = args_it.next() orelse {
                std.debug.print("Usage: lou run [--tsconfig <path>] [--no-tsconfig] <filename>\n", .{});
                return;
            };
            continue;
        }
        if (filePath == null and std.mem.eql(u8, arg, "--no-tsconfig")) {
            no_tsconfig = true;
            continue;
        }
        try argv.append(allocator, arg);
        if (filePath == null) filePath = arg;
    }
    const entry_path = filePath orelse {
        std.debug.print("Usage: lou run <filename>\n", .{});
        return;
    };
    // .tsx/.jsx are rejected explicitly (no JSX parser in Lou).
    if (std.mem.endsWith(u8, entry_path, ".tsx") or std.mem.endsWith(u8, entry_path, ".jsx")) {
        std.debug.print("{s}: error: JSX syntax is not supported by Lou; remove JSX or rename the file to .ts without JSX\n", .{entry_path});
        std.process.exit(1);
    }

    const content = try openFile(entry_path, allocator, io);
    defer allocator.free(content);

    // --- tsconfig.json (discovery + warnings; invalid config aborts) ---
    var ts_cfg = TsConfig.load(allocator, io, entry_path, tsconfig_path, no_tsconfig) catch std.process.exit(1);
    defer ts_cfg.deinit();
    for (ts_cfg.warnings) |w| std.debug.print("{s}\n", .{w});

    var lexer = Lexer.initWithAllocator(content, allocator);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();

    // --- Type checking pass ---
    // File extension policy:
    //   .lou, .ts → run type checking pass
    //   .js       → skip type checking (plain JavaScript interop)
    //   other     → skip type checking
    const ext = if (std.mem.lastIndexOfScalar(u8, entry_path, '.')) |dot_idx| entry_path[dot_idx..] else "";
    const should_typecheck = std.mem.eql(u8, ext, ".lou") or std.mem.eql(u8, ext, ".ts") or
        (std.mem.eql(u8, ext, ".js") and ts_cfg.check_js);

    if (should_typecheck) {
        var type_checker = TypeChecker.init(allocator, entry_path);
        defer type_checker.deinit();
        type_checker.check(program);
        if (type_checker.has_errors) {
            std.debug.print("Type checking failed for: {s}\n", .{entry_path});
            std.process.exit(1);
        }
    }

    var env_ = try Environment.initWithIo(allocator, null, io);
    env_.source_name = entry_path;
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
        "toSpliced",  "toString",   "toLocaleString",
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
    {
        // Function.prototype is callable (returns undefined), so
        // `typeof Function.prototype` is "function".
        const fn_proto = env_.function_prototype.?;
        try fn_proto.slotSet("@@native", .{ .string = "BuiltinFunction" });
        try fn_proto.slotSet("@@callable", .{ .boolean = true });
        try fn_proto.slotSet("@@builtin", .{ .string = "EmptyFunction" });
        try fn_proto.properties.put("name", .{ .string = "" });
        try fn_proto.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
        try fn_proto.properties.put("length", .{ .integer = 0 });
        try fn_proto.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
        try env_.builtins.put("EmptyFunction", emptyFunction);
    }
    // Object.prototype.__proto__ accessor (Annex B).
    {
        const obj_proto = env_.object_prototype.?;
        const getter = try Ast.ObjectValue.init(allocator);
        try env_.objects.append(allocator, getter);
        getter.prototype = env_.function_prototype;
        try getter.slotSet("@@native", .{ .string = "BuiltinMethod" });
        try getter.slotSet("@@callable", .{ .boolean = true });
        try getter.slotSet("@@builtin", .{ .string = "ObjectProtoAccessors" });
        try getter.slotSet("@@method", .{ .string = "get __proto__" });
        try getter.properties.put("name", .{ .string = "get __proto__" });
        try getter.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
        try getter.properties.put("length", .{ .integer = 0 });
        try getter.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
        const setter = try Ast.ObjectValue.init(allocator);
        try env_.objects.append(allocator, setter);
        setter.prototype = env_.function_prototype;
        try setter.slotSet("@@native", .{ .string = "BuiltinMethod" });
        try setter.slotSet("@@callable", .{ .boolean = true });
        try setter.slotSet("@@builtin", .{ .string = "ObjectProtoAccessors" });
        try setter.slotSet("@@method", .{ .string = "set __proto__" });
        try setter.properties.put("name", .{ .string = "set __proto__" });
        try setter.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
        try setter.properties.put("length", .{ .integer = 1 });
        try setter.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
        const accessor = try Ast.ObjectValue.init(allocator);
        try env_.objects.append(allocator, accessor);
        try accessor.slotSet("@@native", .{ .string = "Accessor" });
        try accessor.properties.put("get", .{ .js_object = getter });
        try accessor.properties.put("set", .{ .js_object = setter });
        try obj_proto.properties.put("__proto__", .{ .js_object = accessor });
        try obj_proto.setDescriptor("__proto__", .{ .writable = false, .enumerable = false, .configurable = true });
    }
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
        "AggregateError", "SuppressedError", "AsyncDisposableStack", "Iterator",
        "DisposableStack", "ArrayBuffer", "SharedArrayBuffer", "DataView",
        "Int8Array",    "Uint8Array",    "Uint8ClampedArray", "Int16Array",
        "Uint16Array",  "Int32Array",    "Uint32Array",  "Float32Array",
        "Float64Array", "Float16Array",  "BigInt64Array", "BigUint64Array",
    };
    for (extra_prototypes) |name| try bootstrapBuiltinPrototype(allocator, &env_, name);
    // Date.prototype.toGMTString is the very same function as toUTCString.
    if (env_.getBuiltinPrototype("Date")) |date_proto| {
        if (date_proto.properties.get("toUTCString")) |utc_stub| {
            try date_proto.properties.put("toGMTString", utc_stub);
            try date_proto.setDescriptor("toGMTString", .{ .writable = true, .enumerable = false, .configurable = true });
        }
    }
    // Intl / web / Temporal instances also resolve their methods through a
    // real prototype chain instead of the generic @@type dispatch.
    const platform_prototypes = [_][]const u8{
        "NumberFormat",         "DateTimeFormat",        "Collator",
        "PluralRules",          "Segmenter",             "RelativeTimeFormat",
        "ListFormat",           "DisplayNames",          "Locale",
        "DurationFormat",
        "TextEncoder",
        "TextDecoder",          "AbortController",       "AbortSignal",
        "URL",                  "URLSearchParams",       "Blob",
        "File",                 "FormData",              "Temporal.PlainDate",
        "Temporal.PlainTime",   "Temporal.PlainDateTime", "Temporal.PlainYearMonth",
        "Temporal.PlainMonthDay", "Temporal.Duration",   "Temporal.Instant",
        "Temporal.ZonedDateTime", "Temporal.Calendar",   "Temporal.TimeZone",
        "Headers",              "Request",               "Response",
        "Stream",               "Readable",              "Writable",
        "Duplex",               "Transform",             "PassThrough",
        "Server",               "ClientRequest",         "IncomingMessage",
        "ServerResponse",       "WebSocket",
    };
    for (platform_prototypes) |name| try bootstrapBuiltinPrototype(allocator, &env_, name);
    // Intl prototype objects carry their @@toStringTag (e.g.
    // Intl.NumberFormat.prototype[Symbol.toStringTag] === "Intl.NumberFormat").
    for ([_][]const u8{ "NumberFormat", "DateTimeFormat", "Collator", "PluralRules", "Segmenter", "RelativeTimeFormat", "ListFormat", "DisplayNames", "Locale", "DurationFormat" }) |name| {
        if (env_.getBuiltinPrototype(name)) |proto| {
            const tag = try std.fmt.allocPrint(allocator, "Intl.{s}", .{name});
            try env_.owned_strings.append(allocator, tag);
            try proto.slotSet("@@toStringTag", .{ .string = tag });
        }
    }
    if (env_.getBuiltinPrototype("Iterator")) |proto| {
        try proto.slotSet("@@toStringTag", .{ .string = "Iterator" });
    }
    // Error subtypes inherit from Error.prototype so `e.toString()` resolves
    // to Error.prototype.toString instead of Object.prototype.toString.
    if (env_.getBuiltinPrototype("Error")) |error_proto| {
        for ([_][]const u8{ "TypeError", "RangeError", "ReferenceError", "SyntaxError", "EvalError", "URIError", "AggregateError", "SuppressedError" }) |name| {
            if (env_.getBuiltinPrototype(name)) |proto| proto.prototype = error_proto;
        }
    }
    // Set/Map `.size` are accessors backed by internal method tables.
    try env_.builtin_objects.put("SetSizeGetter", &setMod.SET_SIZE_GETTER);
    try env_.builtin_objects.put("MapSizeGetter", &mapMod.MAP_SIZE_GETTER);
    if (env_.getBuiltinPrototype("Set")) |proto| {
        try installSizeAccessor(allocator, &env_, proto, "SetSizeGetter");
    }
    if (env_.getBuiltinPrototype("Map")) |proto| {
        try installSizeAccessor(allocator, &env_, proto, "MapSizeGetter");
    }
    // RegExp.prototype accessors (source/flags/global/...) backed by an
    // internal method table; lexical values on real regexps still
    // resolve through the regexp slot fast path.
    try env_.builtin_objects.put("RegExpAccessors", &regexpMod.REGEXP_ACCESSORS);
    if (env_.getBuiltinPrototype("RegExp")) |proto| {
        for ([_][]const u8{ "source", "flags", "global", "ignoreCase", "multiline", "dotAll", "unicode", "unicodeSets", "sticky", "hasIndices" }) |prop| {
            const method_name = try std.fmt.allocPrint(allocator, "get {s}", .{prop});
            try env_.owned_strings.append(allocator, method_name);
            try installPrototypeAccessor(allocator, &env_, proto, prop, "RegExpAccessors", method_name);
        }
    }
    try env_.builtin_objects.put("LocaleGetter", &intlMod.LOCALE_GETTER_OBJECT);
    if (env_.getBuiltinPrototype("Locale")) |proto| {
        try installLocaleAccessors(allocator, &env_, proto);
    }
    // DisposableStack[/Async].prototype.disposed getters.
    if (env_.getBuiltinPrototype("DisposableStack")) |proto| {
        try installPrototypeAccessor(allocator, &env_, proto, "disposed", "DisposableStack", "getDisposed");
    }
    if (env_.getBuiltinPrototype("AsyncDisposableStack")) |proto| {
        try installPrototypeAccessor(allocator, &env_, proto, "disposed", "AsyncDisposableStack", "getDisposed");
    }
    // ECMA-402 bound-format getters replace the plain method stubs for
    // NumberFormat.format, DateTimeFormat.format and Collator.compare.
    try env_.builtin_objects.put("IntlFormatGetter", &intlMod.INTL_FORMAT_GETTER_OBJECT);
    if (env_.getBuiltinPrototype("NumberFormat")) |proto| {
        try installPrototypeAccessor(allocator, &env_, proto, "format", "IntlFormatGetter", "getNumberFormatFormat");
    }
    if (env_.getBuiltinPrototype("DateTimeFormat")) |proto| {
        try installPrototypeAccessor(allocator, &env_, proto, "format", "IntlFormatGetter", "getDateTimeFormatFormat");
    }
    if (env_.getBuiltinPrototype("Collator")) |proto| {
        try installPrototypeAccessor(allocator, &env_, proto, "compare", "IntlFormatGetter", "getCollatorCompare");
    }

    // Typed arrays share one method table (TypedArray.prototype); the
    // constructors themselves expose no methods, so bootstrap each
    // concrete prototype from that shared table.
    const typed_array_names = [_][]const u8{
        "Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array",
        "Uint16Array", "Int32Array", "Uint32Array", "Float32Array",
        "Float64Array", "Float16Array", "BigInt64Array", "BigUint64Array",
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
        try getter.slotSet("@@native", .{ .string = "BuiltinMethod" });
        try getter.slotSet("@@callable", .{ .boolean = true });
        try getter.slotSet("@@builtin", .{ .string = "TypedArray" });
        try getter.slotSet("@@method", .{ .string = "byteLength" });
        const accessor = try Ast.ObjectValue.init(allocator);
        try env_.objects.append(allocator, accessor);
        try accessor.slotSet("@@native", .{ .string = "Accessor" });
        try accessor.properties.put("get", .{ .js_object = getter });
        try accessor.properties.put("set", .{ .void = {} });
        try typed_array_proto.properties.put("byteLength", .{ .js_object = accessor });
    }
    for (typed_array_names) |name| {
        const proto = env_.getBuiltinPrototype(name) orelse continue;
        proto.prototype = typed_array_proto;
        if (env_.getBuiltinObject(name)) |impl| {
            if (impl.getProperty("BYTES_PER_ELEMENT")) |bpe| {
                try proto.properties.put("BYTES_PER_ELEMENT", bpe);
            }
        }
        try objectPrototypeMod.addMethodStubs(allocator, proto, &env_.objects, "TypedArray", &typed_array_methods);
    }
    if (env_.getBuiltinPrototype("Uint8Array")) |proto| {
        const methods = [_][]const u8{ "toHex", "setFromHex", "toBase64", "setFromBase64" };
        try objectPrototypeMod.addMethodStubs(allocator, proto, &env_.objects, "TypedArray", &methods);
    }
    if (env_.getBuiltinPrototype("ArrayBuffer")) |proto| {
        const methods = [_][]const u8{ "slice", "transfer", "transferToFixedLength", "resize" };
        try objectPrototypeMod.addMethodStubs(allocator, proto, &env_.objects, "ArrayBufferPrototype", &methods);
    }
    if (env_.getBuiltinPrototype("SharedArrayBuffer")) |proto| {
        const methods = [_][]const u8{ "slice", "grow" };
        try objectPrototypeMod.addMethodStubs(allocator, proto, &env_.objects, "ArrayBufferPrototype", &methods);
    }
    if (env_.getBuiltinPrototype("DataView")) |proto| {
        var names: std.ArrayList([]const u8) = .empty;
        defer names.deinit(allocator);
        for (typedarrayMod.DATAVIEW_METHODS_OBJECT.methods) |m| try names.append(allocator, m.name);
        try objectPrototypeMod.addMethodStubs(allocator, proto, &env_.objects, "DataViewPrototype", names.items);
    }
    defer env_.deinit();

    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    const cwd_len = std.Io.Dir.cwd().realPath(io, &cwd_buf) catch 1;
    const cwd = if (cwd_len > 0) cwd_buf[0..cwd_len] else ".";
    const module_abs = try std.fs.path.resolve(allocator, &.{ cwd, entry_path });
    try env_.owned_strings.append(allocator, module_abs);
    env_.module_path = module_abs;
    env_.module_dir = std.fs.path.dirname(module_abs) orelse ".";
    argv.items[1] = module_abs;

    const symbol_obj = try initSymbolObject(&env_);
    {
        const symbol_proto = try objectPrototypeMod.createBuiltinPrototype(allocator, &env_.objects, env_.object_prototype, "Symbol");
        try env_.registerBuiltinPrototype("Symbol", symbol_proto);
        const symbol_proto_methods = [_][]const u8{ "toString", "valueOf" };
        try objectPrototypeMod.addMethodStubs(allocator, symbol_proto, &env_.objects, "Symbol", &symbol_proto_methods);
        try symbol_proto.properties.put("constructor", .{ .js_object = symbol_obj });
        try symbol_obj.properties.put("prototype", .{ .js_object = symbol_proto });
    }
    // Builtin method placeholders are function objects: inherit from
    // Function.prototype, not from the prototype that owns them.
    if (env_.function_prototype) |fn_proto| {
        for (env_.builtin_prototypes.items) |proto| {
            objectPrototypeMod.linkMethodStubsToFunctionPrototype(proto, fn_proto);
        }
    }

    // Register eval builtin
    try env_.builtins.put("eval", @import("evaluator.zig").evalFn);

    // ES global constants (sloppy assignment is a silent no-op, strict
    // assignment throws — they are non-writable global data properties).
    try env_.setConstant("NaN", .{ .float = std.math.nan(f64) });
    try env_.setConstant("Infinity", .{ .float = std.math.inf(f64) });
    try env_.sloppy_constants.put("NaN", {});
    try env_.sloppy_constants.put("Infinity", {});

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
    for ([_][]const u8{ "crypto", "performance", "Headers", "Request", "Response", "Intl", "URL", "URLSearchParams", "TextEncoder", "TextDecoder", "WebSocket" }) |name| {
        if (env_.getBuiltinObject(name)) |obj| {
            try global_this_obj.properties.put(name, .{ .object = @ptrCast(@alignCast(obj)) });
        }
    }
    try global_this_obj.properties.put("fetch", try @import("evaluator.zig").createBuiltinFunctionStub(&env_, "fetch"));
    // `globalThis.eval` is the intrinsic eval; calling it is indirect eval.
    try global_this_obj.properties.put("eval", try @import("evaluator.zig").createBuiltinFunctionStub(&env_, "eval"));
    try global_this_obj.setDescriptor("eval", .{ .writable = true, .enumerable = false, .configurable = true });
    try global_this_obj.properties.put("Symbol", .{ .js_object = symbol_obj });
    try env_.setConstant("globalThis", .{ .js_object = global_this_obj });
    try env_.set("this", .{ .js_object = global_this_obj });
    try platform.installGlobals(&env_, argv.items, init.environ_map);
    if (!std.mem.endsWith(u8, entry_path, ".mjs")) {
        try env_.set("__filename", .{ .string = module_abs });
        try env_.set("__dirname", .{ .string = env_.module_dir.? });
    }
    try env_.builtins.put("require", @import("evaluator.zig").requireFn);
    try env_.builtins.put("require.resolve", @import("evaluator.zig").requireResolveFn);
    try @import("evaluator.zig").installRequire(&env_);

    // Script-level strict mode directive (directive prologue). Template
    // literals and parenthesized strings do not count as directives.
    for (program) |stmt| {
        if (stmt.* != .StringLiteral) break;
        if (stmt.StringLiteral.from_template or stmt.StringLiteral.parenthesized or stmt.StringLiteral.has_escape) break;
        if (std.mem.eql(u8, stmt.StringLiteral.value, "use strict")) {
            env_.strict = true;
            break;
        }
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
        std.mem.indexOf(u8, content, "eval(") != null or
        // `with` bodies run in the evaluator (object environment records
        // and break/continue/return propagation across the with scope).
        std.mem.indexOf(u8, content, "with (") != null or
        std.mem.indexOf(u8, content, "with(") != null or
        std.mem.indexOf(u8, content, "import") != null or
        std.mem.indexOf(u8, content, "export") != null;

    const entry_key = try allocator.dupe(u8, module_abs);
    try env_.module_cache.put(entry_key, .{
        .exports = @TypeOf(env_.exports).init(allocator),
        .functions = @TypeOf(env_.functions).init(allocator),
    });

    // Make the entry module's exported functions visible to modules that
    // import it while it is still evaluating (cycle support).
    for (program) |stmt| {
        var decl: ?*Ast.Node = null;
        if (stmt.* == .FunctionDeclaration) {
            decl = stmt;
        } else if (stmt.* == .ExportStatement and !stmt.ExportStatement.is_default and stmt.ExportStatement.from_module == null) {
            if (stmt.ExportStatement.declaration.* == .FunctionDeclaration) decl = stmt.ExportStatement.declaration;
        }
        if (decl) |function_node| {
            const value = evaluate(function_node, &env_) catch continue;
            if (env_.module_cache.getPtr(entry_key)) |entry| {
                entry.exports.put(function_node.FunctionDeclaration.name, value) catch {};
                entry.functions.put(function_node.FunctionDeclaration.name, function_node) catch {};
            }
        }
    }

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
            if (env_.throw_hit) break;
        }
    }
    disposePendingDisposables(&env_);
    if (env_.throw_hit) return error.Thrown;
    if (env_.module_cache.getPtr(entry_key)) |entry| {
        var export_it = env_.exports.iterator();
        while (export_it.next()) |item| {
            entry.exports.put(item.key_ptr.*, item.value_ptr.*) catch {};
            if (env_.functions.get(item.key_ptr.*)) |function_node| {
                entry.functions.put(item.key_ptr.*, function_node) catch {};
            }
        }
        entry.status = .evaluated;
    }
    drainPromiseJobs(&env_);
    runEventLoop(&env_);
    const exit_code = env_.exit_code orelse platform.processExitCode(&env_);
    if (exit_code != 0) std.process.exit(exit_code);
}
