const std = @import("std");
const Types = @import("../types/types.zig");
const typedArrayMod = @import("typedarray.zig");

fn throwNamed(env: *Types.Environment, subtype: []const u8, message: []const u8) Types.BuiltinResult {
    _ = @import("error.zig").throwError(env, subtype, .{ .string = message });
    return .{ .value = .{ .void = {} } };
}

fn throwTypeError(env: *Types.Environment, message: []const u8) Types.BuiltinResult {
    return throwNamed(env, "TypeError", message);
}

fn fillRandom(env: *Types.Environment, buffer: []u8) void {
    const io = env.io orelse {
        @memset(buffer, 0);
        return;
    };
    std.Io.randomSecure(io, buffer) catch std.Io.random(io, buffer);
}

/// `crypto.randomUUID()`.
pub fn RandomUUID(_: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    var bytes = std.mem.zeroes([16]u8);
    fillRandom(env, &bytes);
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx

    const hex = "0123456789abcdef";
    var out: [36]u8 = undefined;
    var j: usize = 0;
    for (bytes, 0..) |byte, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            out[j] = '-';
            j += 1;
        }
        out[j] = hex[byte >> 4];
        out[j + 1] = hex[byte & 0x0f];
        j += 2;
    }
    const owned = env.allocator.dupe(u8, &out) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, owned) catch {};
    return .{ .value = .{ .string = owned } };
}

/// `crypto.getRandomValues(typedArray)`.
pub fn GetRandomValues(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1) return throwTypeError(env, "getRandomValues requires an ArrayBufferView");
    const target = args[0];
    if (typedArrayMod.isTypedArray(target)) {
        if (typedArrayMod.getKind(target)) |kind| {
            switch (kind) {
                .float32, .float64, .float16 => return throwNamed(env, "TypeMismatchError", "getRandomValues does not accept floating-point typed arrays"),
                else => {},
            }
        }
    }
    const bytes = typedArrayMod.rawBytes(target) orelse {
        return throwNamed(env, "TypeMismatchError", "getRandomValues requires an integer TypedArray or DataView");
    };
    if (bytes.len > 65536) return throwNamed(env, "QuotaExceededError", "getRandomValues quota exceeded (65536 bytes max)");
    fillRandom(env, bytes);
    return .{ .value = target };
}

fn algorithmName(value: Types.Value) ?[]const u8 {
    if (value == .string) return value.string;
    if (value == .js_object) {
        if (value.js_object.properties.get("name")) |name| {
            if (name == .string) return name.string;
        }
    }
    return null;
}

fn bufferSourceBytes(value: Types.Value) ?[]const u8 {
    if (typedArrayMod.isArrayBuffer(value)) return typedArrayMod.bufferBytes(value);
    return typedArrayMod.rawBytes(value);
}

fn errorValue(env: *Types.Environment, name: []const u8, message: []const u8) Types.Value {
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .void = {} };
    env.objects.append(env.allocator, obj) catch {};
    obj.properties.put("name", .{ .string = name }) catch {};
    obj.properties.put("message", .{ .string = message }) catch {};
    return .{ .js_object = obj };
}

/// `crypto.subtle.digest(algorithm, data)` → Promise<ArrayBuffer>.
pub fn SubtleDigest(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const promiseMod = @import("promise/promise.zig");
    const rejected = struct {
        fn make(e: *Types.Environment, name: []const u8, message: []const u8) Types.BuiltinResult {
            return .{ .value = @import("promise/promise.zig").createRejected(e, errorValue(e, name, message)) };
        }
    }.make;
    if (args.len < 2) return rejected(env, "TypeError", "digest requires an algorithm and data");
    const algorithm = algorithmName(args[0]) orelse return rejected(env, "TypeError", "digest algorithm must be a string or an object with a name");
    const data = bufferSourceBytes(args[1]) orelse return rejected(env, "TypeError", "digest data must be a BufferSource");

    var out: [64]u8 = undefined;
    var len: usize = 0;
    if (std.ascii.eqlIgnoreCase(algorithm, "SHA-256")) {
        std.crypto.hash.sha2.Sha256.hash(data, out[0..32], .{});
        len = 32;
    } else if (std.ascii.eqlIgnoreCase(algorithm, "SHA-1")) {
        std.crypto.hash.Sha1.hash(data, out[0..20], .{});
        len = 20;
    } else if (std.ascii.eqlIgnoreCase(algorithm, "SHA-384")) {
        std.crypto.hash.sha2.Sha384.hash(data, out[0..48], .{});
        len = 48;
    } else if (std.ascii.eqlIgnoreCase(algorithm, "SHA-512")) {
        std.crypto.hash.sha2.Sha512.hash(data, out[0..64], .{});
        len = 64;
    } else {
        return rejected(env, "NotSupportedError", "Unsupported digest algorithm");
    }

    var length_arg = [_]Types.Value{.{ .integer = @intCast(len) }};
    const buffer_res = typedArrayMod.ArrayBufferConstructor(&length_arg, env);
    const buffer: Types.Value = switch (buffer_res) {
        .value => |v| v,
        .void => return .{ .value = .{ .void = {} } },
    };
    const dest = @constCast(typedArrayMod.bufferBytes(buffer) orelse return .{ .value = .{ .void = {} } });
    @memcpy(dest[0..len], out[0..len]);
    return .{ .value = promiseMod.createResolved(env, buffer) };
}

const SUBTLE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "digest", .func = SubtleDigest },
};

pub const SUBTLE_OBJECT = Types.BuiltinObjectImpl{
    .name = "SubtleCrypto",
    .methods = &SUBTLE_METHODS,
};

const CRYPTO_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "randomUUID", .func = RandomUUID },
    .{ .name = "getRandomValues", .func = GetRandomValues },
};

const CRYPTO_PROPERTIES = [_]Types.BuiltinProperty{
    .{ .name = "subtle", .value = .{ .object = @ptrCast(@alignCast(&SUBTLE_OBJECT)) } },
};

pub const CRYPTO_OBJECT = Types.BuiltinObjectImpl{
    .name = "crypto",
    .methods = &CRYPTO_METHODS,
    .properties = &CRYPTO_PROPERTIES,
};
