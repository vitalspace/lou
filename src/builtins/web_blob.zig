const std = @import("std");
const Types = @import("../types/types.zig");
const typed = @import("typedarray.zig");
const promiseMod = @import("promise/promise.zig");
const callFunctionValue = @import("../evaluator.zig").callFunctionValue;

const Value = Types.Value;
const ObjectValue = Types.ObjectValue;
const Environment = Types.Environment;

fn owned(env: *Environment, text: []const u8) []const u8 {
    const copy = env.allocator.dupe(u8, text) catch return text;
    env.owned_strings.append(env.allocator, copy) catch {};
    return copy;
}

fn newObject(env: *Environment, tag: []const u8) ?*ObjectValue {
    const obj = ObjectValue.init(env.allocator) catch return null;
    obj.prototype = env.getBuiltinPrototype(tag);
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return null;
    };
    obj.properties.put("@@type", .{ .string = tag }) catch {};
    return obj;
}

fn newArray(env: *Environment) ?*Types.ArrayObject {
    const arr = Types.ArrayObject.init(env.allocator) catch return null;
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return null;
    };
    return arr;
}

fn bytesArray(env: *Environment, bytes: []const u8) ?*Types.ArrayObject {
    const arr = newArray(env) orelse return null;
    for (bytes) |byte| arr.elements.append(env.allocator, .{ .integer = byte }) catch return arr;
    return arr;
}

fn blobBytesOf(value: Value) ?*Types.ArrayObject {
    if (value != .js_object) return null;
    const tag = value.js_object.properties.get("@@type") orelse return null;
    if (tag != .string) return null;
    if (!std.mem.eql(u8, tag.string, "Blob") and !std.mem.eql(u8, tag.string, "File")) return null;
    const bytes = value.js_object.properties.get("@@bytes") orelse return null;
    return if (bytes == .array) bytes.array else null;
}

fn appendValueBytes(env: *Environment, out: *std.ArrayList(u8), value: Value) !void {
    if (value == .string) {
        try out.appendSlice(env.allocator, value.string);
        return;
    }
    if (typed.isTypedArray(value)) {
        const len = typed.getLength(value);
        var i: usize = 0;
        while (i < len) : (i += 1) {
            const item = typed.getElement(value, i, env);
            const n: i64 = switch (item) { .integer => |v| v, .float => |v| @as(i64, @intFromFloat(v)), else => 0 };
            try out.append(env.allocator, @intCast(n & 0xff));
        }
        return;
    }
    if (blobBytesOf(value)) |arr| {
        for (arr.elements.items) |item| {
            const n: i64 = switch (item) { .integer => |v| v, .float => |v| @as(i64, @intFromFloat(v)), else => 0 };
            try out.append(env.allocator, @intCast(n & 0xff));
        }
        return;
    }
    if (value == .js_object) {
        const tag = value.js_object.properties.get("@@type");
        if (tag != null and tag.? == .string and std.mem.eql(u8, tag.?.string, "Buffer")) {
            if (value.js_object.properties.get("@@bytes")) |bytes| {
                if (bytes == .array) for (bytes.array.elements.items) |item| {
                    const n: i64 = switch (item) { .integer => |v| v, .float => |v| @as(i64, @intFromFloat(v)), else => 0 };
                    try out.append(env.allocator, @intCast(n & 0xff));
                };
            }
        }
    }
}

fn mimeType(env: *Environment, options: Value) []const u8 {
    if (options != .js_object) return "";
    const type_val = options.js_object.properties.get("type") orelse return "";
    if (type_val != .string) return "";
    const lower = env.allocator.alloc(u8, type_val.string.len) catch return "";
    defer env.allocator.free(lower);
    for (type_val.string, 0..) |c, i| lower[i] = std.ascii.toLower(c);
    return owned(env, lower);
}

fn makeBlob(env: *Environment, bytes: []const u8, mime: []const u8, tag: []const u8) ?*ObjectValue {
    const obj = newObject(env, tag) orelse return null;
    const arr = bytesArray(env, bytes) orelse return obj;
    obj.properties.put("@@bytes", .{ .array = arr }) catch {};
    obj.properties.put("size", .{ .integer = @intCast(bytes.len) }) catch {};
    obj.properties.put("type", .{ .string = mime }) catch {};
    for ([_][]const u8{ "text", "arrayBuffer", "bytes", "slice" }) |name| {
        const stub = @import("../evaluator.zig").createBuiltinInstanceMethodStub(env, tag, name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    return obj;
}

pub fn BlobConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    var bytes = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return .{ .value = .{ .void = {} } };
    defer bytes.deinit(env.allocator);
    if (args.len > 0 and args[0] == .array) {
        for (args[0].array.elements.items) |part| appendValueBytes(env, &bytes, part) catch {};
    }
    const options: Value = if (args.len > 1) args[1] else .{ .void = {} };
    const obj = makeBlob(env, bytes.items, mimeType(env, options), "Blob") orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn FileConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    var bytes = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return .{ .value = .{ .void = {} } };
    defer bytes.deinit(env.allocator);
    if (args.len > 0 and args[0] == .array) {
        for (args[0].array.elements.items) |part| appendValueBytes(env, &bytes, part) catch {};
    }
    const options: Value = if (args.len > 2) args[2] else .{ .void = {} };
    const obj = makeBlob(env, bytes.items, mimeType(env, options), "File") orelse return .{ .value = .{ .void = {} } };
    const name = if (args.len > 1 and args[1] == .string) args[1].string else "";
    obj.properties.put("name", .{ .string = owned(env, name) }) catch {};
    var last_modified: i64 = 0;
    if (options == .js_object) {
        if (options.js_object.properties.get("lastModified")) |lm| {
            if (lm == .integer) last_modified = lm.integer else if (lm == .float) last_modified = @intFromFloat(lm.float);
        }
    }
    obj.properties.put("lastModified", .{ .integer = last_modified }) catch {};
    // File instances need the same instance-method table as Blob.
    for ([_][]const u8{ "text", "arrayBuffer", "bytes", "slice" }) |method_name| {
        const stub = @import("../evaluator.zig").createBuiltinInstanceMethodStub(env, "File", method_name) catch continue;
        obj.properties.put(method_name, stub) catch {};
    }
    return .{ .value = .{ .js_object = obj } };
}

fn textOfBlob(env: *Environment, blob: Value) Types.BuiltinResult {
    const arr = blobBytesOf(blob) orelse return .{ .value = .{ .string = "" } };
    var bytes = std.ArrayList(u8).initCapacity(env.allocator, arr.elements.items.len) catch return .{ .value = .{ .void = {} } };
    defer bytes.deinit(env.allocator);
    for (arr.elements.items) |item| {
        const n: i64 = switch (item) { .integer => |v| v, .float => |v| @as(i64, @intFromFloat(v)), else => 0 };
        bytes.append(env.allocator, @intCast(n & 0xff)) catch {};
    }
    return .{ .value = .{ .string = owned(env, bytes.items) } };
}

pub fn BlobText(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = promiseMod.createResolved(env, .{ .string = "" }) };
    const text_result = textOfBlob(env, args[0]);
    const text: Value = switch (text_result) { .value => |v| v, .void => .{ .void = {} } };
    return .{ .value = promiseMod.createResolved(env, text) };
}

fn viewOfBytes(env: *Environment, arr: *Types.ArrayObject) ?Value {
    var source = [_]Value{.{ .array = arr }};
    const result = typed.Uint8ArrayConstructor(&source, env);
    return switch (result) { .value => |v| v, .void => null };
}

pub fn BlobArrayBuffer(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = promiseMod.createResolved(env, .{ .void = {} }) };
    const arr = blobBytesOf(args[0]) orelse return .{ .value = promiseMod.createResolved(env, .{ .void = {} }) };
    const view = viewOfBytes(env, arr) orelse return .{ .value = promiseMod.createResolved(env, .{ .void = {} }) };
    const buffer = typed.getMember(view, "buffer");
    return .{ .value = promiseMod.createResolved(env, buffer) };
}

pub fn BlobBytesMethod(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    const arr = blobBytesOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    const view = viewOfBytes(env, arr) orelse return .{ .value = promiseMod.createResolved(env, .{ .void = {} }) };
    return .{ .value = promiseMod.createResolved(env, view) };
}

fn indexArg(value: Value) ?i64 {
    return switch (value) { .integer => |i| i, .float => |f| @intFromFloat(f), else => null };
}

pub fn BlobSlice(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    const arr = blobBytesOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    const len: i64 = @intCast(arr.elements.items.len);
    var start: i64 = if (args.len > 1) indexArg(args[1]) orelse 0 else 0;
    var end: i64 = if (args.len > 2) indexArg(args[2]) orelse len else len;
    if (start < 0) start = @max(0, len + start);
    if (end < 0) end = @max(0, len + end);
    start = @min(start, len);
    end = @min(end, len);
    if (end < start) end = start;
    const mime = if (args.len > 3 and args[3] == .string) args[3].string else "";
    var bytes = std.ArrayList(u8).initCapacity(env.allocator, @intCast(end - start)) catch return .{ .value = .{ .void = {} } };
    defer bytes.deinit(env.allocator);
    var i: usize = @intCast(start);
    while (i < @as(usize, @intCast(end))) : (i += 1) {
        const item = arr.elements.items[i];
        const n: i64 = switch (item) { .integer => |v| v, .float => |v| @as(i64, @intFromFloat(v)), else => 0 };
        bytes.append(env.allocator, @intCast(n & 0xff)) catch {};
    }
    const obj = makeBlob(env, bytes.items, owned(env, mime), "Blob") orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub const BLOB_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "text", .func = BlobText },
    .{ .name = "arrayBuffer", .func = BlobArrayBuffer },
    .{ .name = "bytes", .func = BlobBytesMethod },
    .{ .name = "slice", .func = BlobSlice },
};
pub const BLOB_OBJECT = Types.BuiltinObjectImpl{ .name = "Blob", .methods = &BLOB_METHODS };
pub const FILE_OBJECT = Types.BuiltinObjectImpl{ .name = "File", .methods = &BLOB_METHODS };

// === FormData ===

fn entriesOf(value: Value) ?*Types.ArrayObject {
    if (value != .js_object) return null;
    const entries = value.js_object.properties.get("@@entries") orelse return null;
    return if (entries == .array) entries.array else null;
}

fn entryName(pair: Value) []const u8 {
    if (pair != .array or pair.array.elements.items.len < 2) return "";
    const name = pair.array.elements.items[0];
    return if (name == .string) name.string else "";
}

fn entryValue(pair: Value) Value {
    if (pair != .array or pair.array.elements.items.len < 2) return .{ .void = {} };
    return pair.array.elements.items[1];
}

fn appendEntry(env: *Environment, entries: *Types.ArrayObject, name: []const u8, value: Value) void {
    const pair = newArray(env) orelse return;
    pair.elements.append(env.allocator, .{ .string = owned(env, name) }) catch return;
    pair.elements.append(env.allocator, value) catch return;
    entries.elements.append(env.allocator, .{ .array = pair }) catch return;
}

pub fn FormDataConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = args;
    const obj = newObject(env, "FormData") orelse return .{ .value = .{ .void = {} } };
    const entries = newArray(env) orelse return .{ .value = .{ .js_object = obj } };
    obj.properties.put("@@entries", .{ .array = entries }) catch {};
    for ([_][]const u8{ "append", "set", "delete", "get", "getAll", "has", "entries", "keys", "values", "forEach" }) |name| {
        const stub = @import("../evaluator.zig").createBuiltinInstanceMethodStub(env, "FormData", name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    return .{ .value = .{ .js_object = obj } };
}

pub fn FormDataAppend(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 3 or args[0] != .js_object or args[1] != .string) return .{ .value = .{ .void = {} } };
    const entries = entriesOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    appendEntry(env, entries, args[1].string, args[2]);
    return .{ .value = .{ .void = {} } };
}

pub fn FormDataSet(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 3 or args[0] != .js_object or args[1] != .string) return .{ .value = .{ .void = {} } };
    const entries = entriesOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    var found = false;
    var i: usize = 0;
    while (i < entries.elements.items.len) {
        const pair = entries.elements.items[i];
        if (!std.mem.eql(u8, entryName(pair), args[1].string)) { i += 1; continue; }
        if (!found) {
            if (pair == .array and pair.array.elements.items.len >= 2) pair.array.elements.items[1] = args[2];
            found = true;
            i += 1;
        } else {
            _ = entries.elements.orderedRemove(i);
        }
    }
    if (!found) appendEntry(env, entries, args[1].string, args[2]);
    return .{ .value = .{ .void = {} } };
}

pub fn FormDataDelete(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .string) return .{ .value = .{ .void = {} } };
    const entries = entriesOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    var i: usize = 0;
    while (i < entries.elements.items.len) {
        if (std.mem.eql(u8, entryName(entries.elements.items[i]), args[1].string)) _ = entries.elements.orderedRemove(i) else i += 1;
    }
    _ = env;
    return .{ .value = .{ .void = {} } };
}

pub fn FormDataGet(args: []Value, _: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .string) return .{ .value = .{ .null = {} } };
    const entries = entriesOf(args[0]) orelse return .{ .value = .{ .null = {} } };
    for (entries.elements.items) |pair| {
        if (std.mem.eql(u8, entryName(pair), args[1].string)) return .{ .value = entryValue(pair) };
    }
    return .{ .value = .{ .null = {} } };
}

pub fn FormDataGetAll(args: []Value, env: *Environment) Types.BuiltinResult {
    const arr = newArray(env) orelse return .{ .value = .{ .void = {} } };
    if (args.len >= 2 and args[0] == .js_object and args[1] == .string) {
        if (entriesOf(args[0])) |entries| for (entries.elements.items) |pair| {
            if (std.mem.eql(u8, entryName(pair), args[1].string)) arr.elements.append(env.allocator, entryValue(pair)) catch {};
        };
    }
    return .{ .value = .{ .array = arr } };
}

pub fn FormDataHas(args: []Value, _: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .string) return .{ .value = .{ .boolean = false } };
    const entries = entriesOf(args[0]) orelse return .{ .value = .{ .boolean = false } };
    for (entries.elements.items) |pair| {
        if (std.mem.eql(u8, entryName(pair), args[1].string)) return .{ .value = .{ .boolean = true } };
    }
    return .{ .value = .{ .boolean = false } };
}

fn copyEntries(env: *Environment, entries: *Types.ArrayObject, names_only: bool, values_only: bool) *Types.ArrayObject {
    const out = newArray(env) orelse return entries;
    for (entries.elements.items) |pair| {
        if (names_only) {
            out.elements.append(env.allocator, .{ .string = owned(env, entryName(pair)) }) catch {};
        } else if (values_only) {
            out.elements.append(env.allocator, entryValue(pair)) catch {};
        } else {
            const copy = newArray(env) orelse continue;
            copy.elements.append(env.allocator, .{ .string = owned(env, entryName(pair)) }) catch {};
            copy.elements.append(env.allocator, entryValue(pair)) catch {};
            out.elements.append(env.allocator, .{ .array = copy }) catch {};
        }
    }
    return out;
}

pub fn FormDataEntries(args: []Value, env: *Environment) Types.BuiltinResult {
    const entries = if (args.len > 0) entriesOf(args[0]) orelse return .{ .value = .{ .void = {} } } else return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .array = copyEntries(env, entries, false, false) } };
}

pub fn FormDataKeys(args: []Value, env: *Environment) Types.BuiltinResult {
    const entries = if (args.len > 0) entriesOf(args[0]) orelse return .{ .value = .{ .void = {} } } else return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .array = copyEntries(env, entries, true, false) } };
}

pub fn FormDataValues(args: []Value, env: *Environment) Types.BuiltinResult {
    const entries = if (args.len > 0) entriesOf(args[0]) orelse return .{ .value = .{ .void = {} } } else return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .array = copyEntries(env, entries, false, true) } };
}

pub fn FormDataForEach(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const entries = entriesOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    for (entries.elements.items) |pair| {
        var cb_args = [_]Value{ entryValue(pair), .{ .string = entryName(pair) }, args[0] };
        _ = callFunctionValue(args[1], &cb_args, env, .{ .void = {} }) catch return .{ .value = .{ .void = {} } };
    }
    return .{ .value = .{ .void = {} } };
}

pub const FORMDATA_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "append", .func = FormDataAppend },
    .{ .name = "set", .func = FormDataSet },
    .{ .name = "delete", .func = FormDataDelete },
    .{ .name = "get", .func = FormDataGet },
    .{ .name = "getAll", .func = FormDataGetAll },
    .{ .name = "has", .func = FormDataHas },
    .{ .name = "entries", .func = FormDataEntries },
    .{ .name = "keys", .func = FormDataKeys },
    .{ .name = "values", .func = FormDataValues },
    .{ .name = "forEach", .func = FormDataForEach },
};
pub const FORMDATA_OBJECT = Types.BuiltinObjectImpl{ .name = "FormData", .methods = &FORMDATA_METHODS };
