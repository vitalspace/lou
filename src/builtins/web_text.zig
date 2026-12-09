const std = @import("std");
const Types = @import("../types/types.zig");
const typed = @import("typedarray.zig");
const throwError = @import("error.zig").throwError;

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

pub fn TextEncoderConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = args;
    const obj = newObject(env, "TextEncoder") orelse return .{ .value = .{ .void = {} } };
    obj.properties.put("encoding", .{ .string = "utf-8" }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

pub fn TextEncoderEncode(args: []Value, env: *Environment) Types.BuiltinResult {
    const text: []const u8 = if (args.len > 1 and args[1] == .string) args[1].string else "";
    const temp = newArray(env) orelse return .{ .value = .{ .void = {} } };
    for (text) |byte| temp.elements.append(env.allocator, .{ .integer = byte }) catch return .{ .value = .{ .void = {} } };
    var source = [_]Value{.{ .array = temp }};
    return typed.Uint8ArrayConstructor(&source, env);
}

pub fn TextDecoderConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = newObject(env, "TextDecoder") orelse return .{ .value = .{ .void = {} } };
    var label: []const u8 = "utf-8";
    if (args.len > 0 and args[0] == .string and args[0].string.len > 0) label = args[0].string;
    const encoding = if (std.ascii.eqlIgnoreCase(label, "utf-8") or std.ascii.eqlIgnoreCase(label, "utf8")) "utf-8" else "utf-8";
    obj.properties.put("encoding", .{ .string = encoding }) catch {};
    obj.properties.put("fatal", .{ .boolean = false }) catch {};
    obj.properties.put("ignoreBOM", .{ .boolean = false }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

fn bytesOf(env: *Environment, value: Value, out: *std.ArrayList(u8)) !void {
    if (typed.isTypedArray(value)) {
        const len = typed.getLength(value);
        var i: usize = 0;
        while (i < len) : (i += 1) {
            const byte = typed.getElement(value, i, env);
            const n: i64 = switch (byte) {
                .integer => |v| v,
                .float => |v| @as(i64, @intFromFloat(v)),
                else => 0,
            };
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
                return;
            }
        }
    }
    if (value == .array) for (value.array.elements.items) |item| {
        const n: i64 = switch (item) { .integer => |v| v, .float => |v| @as(i64, @intFromFloat(v)), else => 0 };
        try out.append(env.allocator, @intCast(n & 0xff));
    };
}

fn utf8Lossy(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    var out = std.ArrayList(u8).initCapacity(allocator, bytes.len) catch return error.OutOfMemory;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < bytes.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(bytes[i]) catch {
            try out.appendSlice(allocator, "\xef\xbf\xbd");
            i += 1;
            continue;
        };
        if (i + seq_len > bytes.len) {
            try out.appendSlice(allocator, "\xef\xbf\xbd");
            i += 1;
            continue;
        }
        const codepoint = std.unicode.utf8Decode(bytes[i .. i + seq_len]) catch {
            try out.appendSlice(allocator, "\xef\xbf\xbd");
            i += 1;
            continue;
        };
        _ = codepoint;
        try out.appendSlice(allocator, bytes[i .. i + seq_len]);
        i += seq_len;
    }
    return out.toOwnedSlice(allocator);
}

pub fn TextDecoderDecode(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[1] == .void or args[1] == .null) return .{ .value = .{ .string = "" } };
    var bytes = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return .{ .value = .{ .void = {} } };
    defer bytes.deinit(env.allocator);
    bytesOf(env, args[1], &bytes) catch return .{ .value = .{ .void = {} } };
    var slice: []const u8 = bytes.items;
    if (slice.len >= 3 and slice[0] == 0xef and slice[1] == 0xbb and slice[2] == 0xbf) slice = slice[3..];
    if (std.unicode.utf8ValidateSlice(slice)) return .{ .value = .{ .string = owned(env, slice) } };
    const lossy = utf8Lossy(env.allocator, slice) catch return .{ .value = .{ .void = {} } };
    defer env.allocator.free(lossy);
    return .{ .value = .{ .string = owned(env, lossy) } };
}

pub fn Btoa(args: []Value, env: *Environment) Types.BuiltinResult {
    const text: []const u8 = if (args.len > 0 and args[0] == .string) args[0].string else "";
    for (text) |c| {
        if (c > 0xff) {
            _ = throwError(env, "Error", .{ .string = "InvalidCharacterError: The string to be encoded contains characters outside of the Latin1 range." });
            return .{ .value = .{ .void = {} } };
        }
    }
    const encoder = std.base64.standard.Encoder;
    const size = encoder.calcSize(text.len);
    const out = env.allocator.alloc(u8, size) catch return .{ .value = .{ .void = {} } };
    defer env.allocator.free(out);
    _ = encoder.encode(out, text);
    return .{ .value = .{ .string = owned(env, out) } };
}

pub fn Atob(args: []Value, env: *Environment) Types.BuiltinResult {
    const text: []const u8 = if (args.len > 0 and args[0] == .string) args[0].string else "";
    var compact = std.ArrayList(u8).initCapacity(env.allocator, text.len) catch return .{ .value = .{ .void = {} } };
    defer compact.deinit(env.allocator);
    for (text) |c| if (!std.ascii.isWhitespace(c)) compact.append(env.allocator, c) catch {};
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(compact.items) catch {
        _ = throwError(env, "Error", .{ .string = "InvalidCharacterError: The string to be decoded is not correctly encoded." });
        return .{ .value = .{ .void = {} } };
    };
    const out = env.allocator.alloc(u8, size) catch return .{ .value = .{ .void = {} } };
    defer env.allocator.free(out);
    decoder.decode(out, compact.items) catch {
        _ = throwError(env, "Error", .{ .string = "InvalidCharacterError: The string to be decoded is not correctly encoded." });
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .string = owned(env, out) } };
}

pub const TEXTENCODER_METHODS = [_]Types.BuiltinMethod{ .{ .name = "encode", .func = TextEncoderEncode } };
pub const TEXTENCODER_OBJECT = Types.BuiltinObjectImpl{ .name = "TextEncoder", .methods = &TEXTENCODER_METHODS };
pub const TEXTDECODER_METHODS = [_]Types.BuiltinMethod{ .{ .name = "decode", .func = TextDecoderDecode } };
pub const TEXTDECODER_OBJECT = Types.BuiltinObjectImpl{ .name = "TextDecoder", .methods = &TEXTDECODER_METHODS };
