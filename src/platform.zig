const std = @import("std");
const Types = @import("types/types.zig");
const Ast = @import("ast.zig");
const environment = @import("environment.zig");
const evaluator = @import("evaluator.zig");
const runtime = @import("types/runtime.zig");
const eventLoop = @import("event_loop.zig");
const consoleFormat = @import("builtins/console/format.zig");
const throwError = @import("builtins/error.zig").throwError;

const Value = Types.Value;
const Environment = Types.Environment;

fn appendOwned(env: *Environment, bytes: []const u8) []const u8 {
    env.owned_strings.append(env.allocator, bytes) catch {};
    return bytes;
}

pub fn isBuffer(value: Value) bool {
    if (value != .js_object) return false;
    const tag = value.js_object.properties.get("@@type") orelse return false;
    return tag == .string and std.mem.eql(u8, tag.string, "Buffer");
}

fn bufferBytes(value: Value) ?*Ast.ArrayObject {
    if (!isBuffer(value)) return null;
    const bytes = value.js_object.properties.get("@@bytes") orelse return null;
    return if (bytes == .array) bytes.array else null;
}

pub fn createBuffer(env: *Environment, bytes: []const u8) Value {
    const array = Ast.ArrayObject.init(env.allocator) catch return .{ .void = {} };
    env.arrays.append(env.allocator, array) catch {};
    for (bytes) |byte| array.elements.append(env.allocator, .{ .integer = byte }) catch {};
    const object = Ast.ObjectValue.init(env.allocator) catch return .{ .void = {} };
    env.objects.append(env.allocator, object) catch {};
    object.properties.put("@@type", .{ .string = "Buffer" }) catch {};
    object.properties.put("@@buffer", .{ .boolean = true }) catch {};
    object.properties.put("@@bytes", .{ .array = array }) catch {};
    object.properties.put("length", .{ .integer = @intCast(bytes.len) }) catch {};
    for ([_][]const u8{ "toString", "slice", "subarray", "equals", "compare", "write", "fill" }) |method_name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "Buffer", method_name) catch continue;
        object.properties.put(method_name, stub) catch {};
    }
    return .{ .js_object = object };
}

fn arrayBytes(env: *Environment, array: *Ast.ArrayObject) ![]u8 {
    const out = try env.allocator.alloc(u8, array.elements.items.len);
    for (array.elements.items, 0..) |item, i| out[i] = valueToByte(item);
    return out;
}

fn valueToByte(value: Value) u8 {
    const n: f64 = switch (value) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) 1 else 0,
        .null, .void => 0,
        .string => |s| if (s.len > 0) @floatFromInt(s[0]) else 0,
        else => 0,
    };
    if (std.math.isNan(n)) return 0;
    if (n <= 0) return 0;
    if (n >= 255) return 255;
    return @intFromFloat(n);
}

fn toSize(value: ?Value, fallback: usize) usize {
    const v = value orelse return fallback;
    const n: f64 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => return fallback,
    };
    if (std.math.isNan(n) or n < 0) return 0;
    if (n > 9007199254740991.0) return 9007199254740991;
    return @intFromFloat(n);
}

fn sliceBounds(start: usize, end: usize, len: usize) struct { start: usize, end: usize } {
    const a = @min(start, len);
    const b = @min(@max(end, a), len);
    return .{ .start = a, .end = b };
}

fn encodingName(value: ?Value) []const u8 {
    const v = value orelse return "utf8";
    return if (v == .string) v.string else "utf8";
}

pub fn encodeString(allocator: std.mem.Allocator, input: []const u8, encoding: []const u8) ![]u8 {
    if (std.ascii.eqlIgnoreCase(encoding, "utf8") or std.ascii.eqlIgnoreCase(encoding, "utf-8")) {
        return allocator.dupe(u8, input);
    }
    if (std.ascii.eqlIgnoreCase(encoding, "hex")) {
        var out = try std.ArrayList(u8).initCapacity(allocator, input.len / 2 + 1);
        errdefer out.deinit(allocator);
        var i: usize = 0;
        while (i + 1 < input.len) : (i += 2) {
            const hi = std.fmt.charToDigit(input[i], 16) catch 0;
            const lo = std.fmt.charToDigit(input[i + 1], 16) catch 0;
            try out.append(allocator, hi * 16 + lo);
        }
        return out.toOwnedSlice(allocator);
    }
    if (std.ascii.eqlIgnoreCase(encoding, "base64")) {
        const encoder = std.base64.standard.Encoder;
        const size = encoder.calcSize(input.len);
        const out = try allocator.alloc(u8, size);
        errdefer allocator.free(out);
        _ = encoder.encode(out, input);
        return out;
    }
    if (std.ascii.eqlIgnoreCase(encoding, "latin1") or std.ascii.eqlIgnoreCase(encoding, "binary")) {
        return allocator.dupe(u8, input);
    }
    if (std.ascii.eqlIgnoreCase(encoding, "ascii")) {
        const out = try allocator.dupe(u8, input);
        for (out) |*byte| byte.* &= 0x7f;
        return out;
    }
    if (std.ascii.eqlIgnoreCase(encoding, "utf16le") or std.ascii.eqlIgnoreCase(encoding, "utf-16le") or std.ascii.eqlIgnoreCase(encoding, "ucs2") or std.ascii.eqlIgnoreCase(encoding, "ucs-2")) {
        const units = try std.unicode.utf8ToUtf16LeAlloc(allocator, input);
        defer allocator.free(units);
        const out = try allocator.alloc(u8, units.len * 2);
        for (units, 0..) |unit, i| std.mem.writeInt(u16, out[i * 2 ..][0..2], unit, .little);
        return out;
    }
    return allocator.dupe(u8, input);
}

pub fn decodeBytes(allocator: std.mem.Allocator, bytes: []const u8, encoding: []const u8) ![]u8 {
    if (std.ascii.eqlIgnoreCase(encoding, "utf8") or std.ascii.eqlIgnoreCase(encoding, "utf-8") or
        std.ascii.eqlIgnoreCase(encoding, "latin1") or std.ascii.eqlIgnoreCase(encoding, "binary"))
    {
        return allocator.dupe(u8, bytes);
    }
    if (std.ascii.eqlIgnoreCase(encoding, "ascii")) {
        const out = try allocator.dupe(u8, bytes);
        for (out) |*byte| byte.* &= 0x7f;
        return out;
    }
    if (std.ascii.eqlIgnoreCase(encoding, "utf16le") or std.ascii.eqlIgnoreCase(encoding, "utf-16le") or std.ascii.eqlIgnoreCase(encoding, "ucs2") or std.ascii.eqlIgnoreCase(encoding, "ucs-2")) {
        const units = try allocator.alloc(u16, bytes.len / 2);
        defer allocator.free(units);
        for (units, 0..) |*unit, i| unit.* = std.mem.readInt(u16, bytes[i * 2 ..][0..2], .little);
        return std.unicode.utf16LeToUtf8Alloc(allocator, units);
    }
    if (std.ascii.eqlIgnoreCase(encoding, "hex")) {
        const out = try allocator.alloc(u8, bytes.len * 2);
        const hex = "0123456789abcdef";
        for (bytes, 0..) |byte, i| {
            out[i * 2] = hex[byte >> 4];
            out[i * 2 + 1] = hex[byte & 0x0f];
        }
        return out;
    }
    if (std.ascii.eqlIgnoreCase(encoding, "base64")) {
        const encoder = std.base64.standard.Encoder;
        const size = encoder.calcSize(bytes.len);
        const out = try allocator.alloc(u8, size);
        _ = encoder.encode(out, bytes);
        return out;
    }
    return allocator.dupe(u8, bytes);
}

fn stringBytes(env: *Environment, value: Value) ?[]u8 {
    if (value != .string) return null;
    return encodeString(env.allocator, value.string, "utf8") catch null;
}

pub fn BufferConstructor(args: []const Value, env: *Environment) Types.BuiltinResult {
    return BufferFrom(args, env);
}

pub fn BufferFrom(args: []const Value, env: *Environment) Types.BuiltinResult {
    const source = if (args.len > 0) args[0] else Value{ .void = {} };
    if (source == .string) {
        const encoding = encodingName(if (args.len > 1) args[1] else null);
        const bytes = encodeString(env.allocator, source.string, encoding) catch return .{ .value = .{ .void = {} } };
        defer env.allocator.free(bytes);
        return .{ .value = createBuffer(env, bytes) };
    }
    if (source == .array) {
        const bytes = arrayBytes(env, source.array) catch return .{ .value = .{ .void = {} } };
        defer env.allocator.free(bytes);
        return .{ .value = createBuffer(env, bytes) };
    }
    if (bufferBytes(source)) |array| {
        var out = std.ArrayList(u8).initCapacity(env.allocator, array.elements.items.len) catch return .{ .value = .{ .void = {} } };
        defer out.deinit(env.allocator);
        for (array.elements.items) |item| out.append(env.allocator, valueToByte(item)) catch {};
        return .{ .value = createBuffer(env, out.items) };
    }
    {
        const typed = @import("builtins/typedarray.zig");
        if (typed.rawBytes(source)) |raw| {
            return .{ .value = createBuffer(env, raw) };
        }
        if (typed.bufferBytes(source)) |raw| {
            return .{ .value = createBuffer(env, raw) };
        }
    }
    return .{ .value = throwError(env, "TypeError", .{ .string = "Buffer.from: first argument must be a string, array or Buffer" }) };
}

pub fn BufferAlloc(args: []const Value, env: *Environment) Types.BuiltinResult {
    const size = toSize(if (args.len > 0) args[0] else null, 0);
    const fill = if (args.len > 1) args[1] else Value{ .integer = 0 };
    const bytes = env.allocator.alloc(u8, size) catch return .{ .value = .{ .void = {} } };
    defer env.allocator.free(bytes);
    @memset(bytes, valueToByte(fill));
    return .{ .value = createBuffer(env, bytes) };
}

pub fn BufferAllocUnsafe(args: []const Value, env: *Environment) Types.BuiltinResult {
    return BufferAlloc(args, env);
}

pub fn BufferConcat(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .array) {
        return .{ .value = throwError(env, "TypeError", .{ .string = "Buffer.concat: list must be an array" }) };
    }
    var out = std.ArrayList(u8).initCapacity(env.allocator, 16) catch return .{ .value = .{ .void = {} } };
    defer out.deinit(env.allocator);
    for (args[0].array.elements.items) |item| {
        if (bufferBytes(item)) |array| {
            for (array.elements.items) |byte| out.append(env.allocator, valueToByte(byte)) catch {};
        }
    }
    const total = if (args.len > 1 and args[1] != .void) toSize(args[1], out.items.len) else out.items.len;
    if (total < out.items.len) out.shrinkRetainingCapacity(total);
    while (out.items.len < total) out.append(env.allocator, 0) catch break;
    return .{ .value = createBuffer(env, out.items) };
}

pub fn BufferByteLength(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .string) {
        return .{ .value = throwError(env, "TypeError", .{ .string = "Buffer.byteLength: first argument must be a string" }) };
    }
    const encoding = encodingName(if (args.len > 1) args[1] else null);
    const bytes = encodeString(env.allocator, args[0].string, encoding) catch return .{ .value = .{ .integer = 0 } };
    defer env.allocator.free(bytes);
    return .{ .value = .{ .integer = @intCast(bytes.len) } };
}

pub fn BufferIsBuffer(args: []const Value, _: *Environment) Types.BuiltinResult {
    return .{ .value = .{ .boolean = args.len > 0 and isBuffer(args[0]) } };
}

fn compareBuffers(a: Value, b: Value) i64 {
    const aa = bufferBytes(a) orelse return 0;
    const bb = bufferBytes(b) orelse return 0;
    const len = @min(aa.elements.items.len, bb.elements.items.len);
    var i: usize = 0;
    while (i < len) : (i += 1) {
        const x = valueToByte(aa.elements.items[i]);
        const y = valueToByte(bb.elements.items[i]);
        if (x < y) return -1;
        if (x > y) return 1;
    }
    if (aa.elements.items.len < bb.elements.items.len) return -1;
    if (aa.elements.items.len > bb.elements.items.len) return 1;
    return 0;
}

pub fn BufferCompareStatic(args: []const Value, _: *Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .integer = 0 } };
    return .{ .value = .{ .integer = compareBuffers(args[0], args[1]) } };
}

pub fn BufferCompare(args: []const Value, _: *Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .integer = 0 } };
    return .{ .value = .{ .integer = compareBuffers(args[0], args[1]) } };
}

pub fn BufferEquals(args: []const Value, _: *Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = compareBuffers(args[0], args[1]) == 0 } };
}

pub fn BufferToString(args: []const Value, env: *Environment) Types.BuiltinResult {
    const array = if (args.len > 0) bufferBytes(args[0]) orelse return .{ .value = .{ .string = "" } } else return .{ .value = .{ .string = "" } };
    const encoding = encodingName(if (args.len > 1) args[1] else null);
    const len = array.elements.items.len;
    const start = @min(toSize(if (args.len > 2) args[2] else null, 0), len);
    const end = @min(toSize(if (args.len > 3) args[3] else null, len), len);
    const bounds = sliceBounds(start, end, len);
    var bytes = std.ArrayList(u8).initCapacity(env.allocator, bounds.end - bounds.start) catch return .{ .value = .{ .string = "" } };
    defer bytes.deinit(env.allocator);
    for (array.elements.items[bounds.start..bounds.end]) |item| bytes.append(env.allocator, valueToByte(item)) catch {};
    const out = decodeBytes(env.allocator, bytes.items, encoding) catch return .{ .value = .{ .string = "" } };
    return .{ .value = .{ .string = appendOwned(env, out) } };
}

pub fn BufferSlice(args: []const Value, env: *Environment) Types.BuiltinResult {
    const array = if (args.len > 0) bufferBytes(args[0]) orelse return .{ .value = .{ .void = {} } } else return .{ .value = .{ .void = {} } };
    const len = array.elements.items.len;
    var start: i64 = if (args.len > 1) switch (args[1]) { .integer => |i| i, .float => |f| @intFromFloat(f), else => 0 } else 0;
    var end: i64 = if (args.len > 2 and args[2] != .void) switch (args[2]) { .integer => |i| i, .float => |f| @intFromFloat(f), else => @intCast(len) } else @intCast(len);
    if (start < 0) start = @max(@as(i64, @intCast(len)) + start, 0);
    if (end < 0) end = @max(@as(i64, @intCast(len)) + end, 0);
    const s: usize = @min(@as(usize, @intCast(@max(start, 0))), len);
    const e: usize = @min(@as(usize, @intCast(@max(end, 0))), len);
    const bounds = sliceBounds(s, e, len);
    var bytes = std.ArrayList(u8).initCapacity(env.allocator, bounds.end - bounds.start) catch return .{ .value = .{ .void = {} } };
    defer bytes.deinit(env.allocator);
    for (array.elements.items[bounds.start..bounds.end]) |item| bytes.append(env.allocator, valueToByte(item)) catch {};
    return .{ .value = createBuffer(env, bytes.items) };
}

pub fn BufferWrite(args: []const Value, env: *Environment) Types.BuiltinResult {
    const array = if (args.len > 0) bufferBytes(args[0]) orelse return .{ .value = .{ .integer = 0 } } else return .{ .value = .{ .integer = 0 } };
    const text = if (args.len > 1 and args[1] == .string) args[1].string else "";
    const encoding = encodingName(if (args.len > 4) args[4] else null);
    const encoded = encodeString(env.allocator, text, encoding) catch return .{ .value = .{ .integer = 0 } };
    defer env.allocator.free(encoded);
    const offset = @min(toSize(if (args.len > 2) args[2] else null, 0), array.elements.items.len);
    const max_len = if (args.len > 3 and args[3] != .void) @min(toSize(args[3], encoded.len), array.elements.items.len - offset) else array.elements.items.len - offset;
    const count = @min(encoded.len, max_len);
    var i: usize = 0;
    while (i < count) : (i += 1) {
        if (offset + i < array.elements.items.len) array.elements.items[offset + i] = .{ .integer = encoded[i] };
    }
    return .{ .value = .{ .integer = @intCast(count) } };
}

pub fn BufferFill(args: []const Value, _: *Environment) Types.BuiltinResult {
    const array = if (args.len > 0) bufferBytes(args[0]) orelse return .{ .value = .{ .void = {} } } else return .{ .value = .{ .void = {} } };
    const fill = if (args.len > 1) args[1] else Value{ .integer = 0 };
    const len = array.elements.items.len;
    const start = @min(toSize(if (args.len > 2) args[2] else null, 0), len);
    const end = @min(toSize(if (args.len > 3) args[3] else null, len), len);
    const byte = valueToByte(fill);
    var i = start;
    while (i < end) : (i += 1) array.elements.items[i] = .{ .integer = byte };
    return .{ .value = args[0] };
}

pub fn BufferSubarray(args: []const Value, env: *Environment) Types.BuiltinResult {
    return BufferSlice(args, env);
}

pub const BUFFER_OBJECT = Types.BuiltinObjectImpl{
    .name = "Buffer",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "toString", .func = BufferToString },
        .{ .name = "slice", .func = BufferSlice },
        .{ .name = "subarray", .func = BufferSubarray },
        .{ .name = "equals", .func = BufferEquals },
        .{ .name = "compare", .func = BufferCompare },
        .{ .name = "write", .func = BufferWrite },
        .{ .name = "fill", .func = BufferFill },
    },
    .statics = &[_]Types.BuiltinMethod{
        .{ .name = "from", .func = BufferFrom },
        .{ .name = "alloc", .func = BufferAlloc },
        .{ .name = "allocUnsafe", .func = BufferAllocUnsafe },
        .{ .name = "concat", .func = BufferConcat },
        .{ .name = "byteLength", .func = BufferByteLength },
        .{ .name = "isBuffer", .func = BufferIsBuffer },
        .{ .name = "compare", .func = BufferCompareStatic },
    },
};

fn putStringArray(env: *Environment, values: []const []const u8) Value {
    const array = Ast.ArrayObject.init(env.allocator) catch return .{ .void = {} };
    env.arrays.append(env.allocator, array) catch {};
    for (values) |value| {
        const copy = env.allocator.dupe(u8, value) catch continue;
        env.owned_strings.append(env.allocator, copy) catch {};
        array.elements.append(env.allocator, .{ .string = copy }) catch {};
    }
    return .{ .array = array };
}

fn streamWrite(args: []const Value, env: *Environment, stream: consoleFormat.Stream) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .boolean = true } };
    if (args[0] == .string) {
        consoleFormat.writeRaw(env, stream, args[0].string);
        return .{ .value = .{ .boolean = true } };
    }
    if (bufferBytes(args[0])) |array| {
        var bytes = std.ArrayList(u8).initCapacity(env.allocator, array.elements.items.len) catch return .{ .value = .{ .boolean = true } };
        defer bytes.deinit(env.allocator);
        for (array.elements.items) |item| bytes.append(env.allocator, valueToByte(item)) catch {};
        consoleFormat.writeRaw(env, stream, bytes.items);
        return .{ .value = .{ .boolean = true } };
    }
    return .{ .value = throwError(env, "TypeError", .{ .string = "stream.write: chunk must be a string or Buffer" }) };
}

pub fn StdoutWrite(args: []const Value, env: *Environment) Types.BuiltinResult {
    return streamWrite(args, env, .stdout);
}

pub fn StderrWrite(args: []const Value, env: *Environment) Types.BuiltinResult {
    return streamWrite(args, env, .stderr);
}

fn createStream(env: *Environment, name: []const u8) !Value {
    const obj = try Ast.ObjectValue.init(env.allocator);
    try env.objects.append(env.allocator, obj);
    obj.prototype = env.objectPrototype();
    try obj.properties.put("write", try evaluator.createBuiltinFunctionStub(env, name));
    try obj.properties.put("isTTY", .{ .boolean = false });
    return .{ .js_object = obj };
}

pub fn installGlobals(env: *Environment, argv: []const []const u8, environ: *const std.process.Environ.Map) !void {
    // Buffer: a callable namespace with static helpers.
    const buffer_stub = try evaluator.createBuiltinFunctionStub(env, "Buffer");
    for ([_][]const u8{ "from", "alloc", "allocUnsafe", "concat", "byteLength", "isBuffer", "compare" }) |name| {
        const full_name = try std.fmt.allocPrint(env.allocator, "Buffer.{s}", .{name});
        try env.owned_strings.append(env.allocator, full_name);
        const stub = try evaluator.createBuiltinFunctionStub(env, full_name);
        try buffer_stub.js_object.properties.put(name, stub);
    }
    try env.setConstant("Buffer", buffer_stub);

    const process_obj = try Ast.ObjectValue.init(env.allocator);
    try env.objects.append(env.allocator, process_obj);
    process_obj.prototype = env.objectPrototype();
    try process_obj.properties.put("nextTick", try evaluator.createBuiltinFunctionStub(env, "process.nextTick"));
    try process_obj.properties.put("exit", try evaluator.createBuiltinFunctionStub(env, "process.exit"));
    try process_obj.properties.put("cwd", try evaluator.createBuiltinFunctionStub(env, "process.cwd"));
    try process_obj.properties.put("stdout", try createStream(env, "process.stdout.write"));
    try process_obj.properties.put("stderr", try createStream(env, "process.stderr.write"));
    try process_obj.properties.put("argv", putStringArray(env, argv));
    const process_platform = switch (@import("builtin").os.tag) {
        .macos => "darwin",
        .windows => "win32",
        else => @tagName(@import("builtin").os.tag),
    };
    try process_obj.properties.put("platform", .{ .string = process_platform });
    try process_obj.properties.put("arch", .{ .string = @tagName(@import("builtin").cpu.arch) });
    try process_obj.properties.put("version", .{ .string = "v0.1.0" });
    try process_obj.properties.put("exitCode", .{ .integer = 0 });
    try process_obj.properties.put("pid", .{ .integer = 1 });
    try process_obj.properties.put("title", .{ .string = "lou" });
    const versions_obj = try Ast.ObjectValue.init(env.allocator);
    try env.objects.append(env.allocator, versions_obj);
    versions_obj.prototype = env.objectPrototype();
    try versions_obj.properties.put("node", .{ .string = "0.1.0" });
    try versions_obj.properties.put("lou", .{ .string = "0.1.0" });
    try process_obj.properties.put("versions", .{ .js_object = versions_obj });
    const env_obj = try Ast.ObjectValue.init(env.allocator);
    try env.objects.append(env.allocator, env_obj);
    env_obj.prototype = env.objectPrototype();
    var it = environ.iterator();
    while (it.next()) |entry| {
        try env_obj.properties.put(entry.key_ptr.*, .{ .string = entry.value_ptr.* });
    }
    try process_obj.properties.put("env", .{ .js_object = env_obj });
    try env.setConstant("process", .{ .js_object = process_obj });

    if (env.globalObject()) |global| {
        try global.properties.put("Buffer", buffer_stub);
        try global.properties.put("process", .{ .js_object = process_obj });
    }
}

pub fn processExitCode(env: *Environment) u8 {
    const value = env.values.get("process") orelse return 0;
    if (value != .js_object) return 0;
    const code = value.js_object.properties.get("exitCode") orelse return 0;
    return switch (code) {
        .integer => |i| if (i < 0) 0 else if (i > 255) 255 else @intCast(i),
        .float => |f| if (f < 0) 0 else if (f > 255) 255 else @intFromFloat(f),
        else => 0,
    };
}