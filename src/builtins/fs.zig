const std = @import("std");
const builtin = @import("builtin");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = Types.Environment;
const Value = Types.Value;
const evaluator = @import("../evaluator.zig");
const platform = @import("../platform.zig");
const typedArray = @import("typedarray.zig");
const errorMod = @import("error.zig");

const MAX_FILE_SIZE: usize = 256 * 1024 * 1024;

fn ownString(env: *Environment, text: []const u8) Value {
    const owned = env.allocator.dupe(u8, text) catch return .{ .void = {} };
    env.owned_strings.append(env.allocator, owned) catch {
        env.allocator.free(owned);
        return .{ .void = {} };
    };
    return .{ .string = owned };
}

fn throwCodeError(env: *Environment, kind: []const u8, code: []const u8, message: []const u8) void {
    _ = errorMod.throwError(env, kind, .{ .string = message });
    if (env.throw_value == .js_object) env.throw_value.js_object.properties.put("code", .{ .string = code }) catch {};
}

const PathArg = struct {
    bytes: []const u8,
    owned: bool,

    fn deinit(self: PathArg, allocator: std.mem.Allocator) void {
        if (self.owned) allocator.free(self.bytes);
    }
};

fn bufferPathBytes(env: *Environment, value: Value) ?[]u8 {
    if (!platform.isBuffer(value)) return null;
    const raw = value.js_object.properties.get("@@bytes") orelse return null;
    if (raw != .array) return null;
    const bytes = env.allocator.alloc(u8, raw.array.elements.items.len) catch return null;
    for (raw.array.elements.items, 0..) |item, i| {
        bytes[i] = switch (item) {
            .integer => |n| @intCast(@mod(n, 256)),
            else => 0,
        };
    }
    return bytes;
}

fn pathArgNoThrow(env: *Environment, value: Value) ?PathArg {
    if (value == .string) {
        if (std.mem.indexOfScalar(u8, value.string, 0) != null) return null;
        return .{ .bytes = value.string, .owned = false };
    }
    if (platform.isBuffer(value)) {
        const bytes = bufferPathBytes(env, value) orelse return null;
        if (std.mem.indexOfScalar(u8, bytes, 0) != null) {
            env.allocator.free(bytes);
            return null;
        }
        return .{ .bytes = bytes, .owned = true };
    }
    return null;
}

fn pathArg(env: *Environment, value: Value, argument: []const u8) ?PathArg {
    if (value == .string) {
        if (std.mem.indexOfScalar(u8, value.string, 0) != null) {
            throwCodeError(env, "TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'path' must be a string, Buffer, or URL without null bytes");
            return null;
        }
        return .{ .bytes = value.string, .owned = false };
    }
    if (platform.isBuffer(value)) {
        const bytes = bufferPathBytes(env, value) orelse {
            throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The argument 'path' must be a string or Buffer");
            return null;
        };
        if (std.mem.indexOfScalar(u8, bytes, 0) != null) {
            env.allocator.free(bytes);
            throwCodeError(env, "TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'path' must not contain null bytes");
            return null;
        }
        return .{ .bytes = bytes, .owned = true };
    }
    var msg_buf: [128]u8 = undefined;
    const message = std.fmt.bufPrint(&msg_buf, "The \"{s}\" argument must be of type string or Buffer", .{argument}) catch "The path argument must be of type string or Buffer";
    throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", message);
    return null;
}

const Encoding = enum { utf8, hex, base64, latin1, ascii, utf16le };

fn parseEncoding(name: []const u8) ?Encoding {
    if (std.ascii.eqlIgnoreCase(name, "utf8") or std.ascii.eqlIgnoreCase(name, "utf-8")) return .utf8;
    if (std.ascii.eqlIgnoreCase(name, "hex")) return .hex;
    if (std.ascii.eqlIgnoreCase(name, "base64")) return .base64;
    if (std.ascii.eqlIgnoreCase(name, "latin1") or std.ascii.eqlIgnoreCase(name, "binary")) return .latin1;
    if (std.ascii.eqlIgnoreCase(name, "ascii")) return .ascii;
    if (std.ascii.eqlIgnoreCase(name, "utf16le") or std.ascii.eqlIgnoreCase(name, "utf-16le") or std.ascii.eqlIgnoreCase(name, "ucs2") or std.ascii.eqlIgnoreCase(name, "ucs-2")) return .utf16le;
    return null;
}

fn encodingName(encoding: Encoding) []const u8 {
    return switch (encoding) {
        .utf8 => "utf8",
        .hex => "hex",
        .base64 => "base64",
        .latin1 => "latin1",
        .ascii => "ascii",
        .utf16le => "utf16le",
    };
}

fn optionValue(args: []Value, index: usize, key: []const u8) ?Value {
    if (args.len <= index) return null;
    const options = args[index];
    if (options != .js_object) return null;
    return options.js_object.properties.get(key);
}

fn readEncoding(args: []Value, index: usize, env: *Environment) ?Encoding {
    if (args.len <= index) return null;
    const raw = blk: {
        if (args[index] == .string) break :blk args[index];
        break :blk optionValue(args, index, "encoding") orelse return null;
    };
    if (raw == .void or raw == .null) return null;
    if (raw != .string) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"encoding\" argument must be of type string");
        return null;
    }
    return parseEncoding(raw.string) orelse {
        var msg_buf: [256]u8 = undefined;
        const message = std.fmt.bufPrint(&msg_buf, "Unknown encoding: {s}", .{raw.string}) catch "Unknown encoding";
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_VALUE", message);
        return null;
    };
}

fn readFlag(args: []Value, index: usize) ?[]const u8 {
    if (args.len <= index) return null;
    if (args[index] == .string) return null;
    const raw = optionValue(args, index, "flag") orelse return null;
    return if (raw == .string) raw.string else null;
}

fn flagIs(flag: ?[]const u8, value: []const u8) bool {
    const actual = flag orelse return false;
    return std.mem.eql(u8, actual, value);
}

fn isAppendFlag(flag: ?[]const u8) bool {
    return flagIs(flag, "a") or flagIs(flag, "a+") or flagIs(flag, "as") or flagIs(flag, "as+");
}

fn isExclusiveFlag(flag: ?[]const u8) bool {
    return flagIs(flag, "wx") or flagIs(flag, "wx+") or flagIs(flag, "ax") or flagIs(flag, "ax+");
}

const DataBytes = struct {
    bytes: []const u8,
    owned: bool,

    fn deinit(self: DataBytes, allocator: std.mem.Allocator) void {
        if (self.owned) allocator.free(self.bytes);
    }
};

fn bufferDataBytes(env: *Environment, value: Value) ?[]u8 {
    const raw = value.js_object.properties.get("@@bytes") orelse return null;
    if (raw != .array) return null;
    const bytes = env.allocator.alloc(u8, raw.array.elements.items.len) catch return null;
    for (raw.array.elements.items, 0..) |item, i| {
        bytes[i] = switch (item) {
            .integer => |n| @intCast(@mod(n, 256)),
            .float => |f| if (f <= 0) 0 else if (f >= 255) 255 else @intFromFloat(f),
            .boolean => |b| if (b) 1 else 0,
            else => 0,
        };
    }
    return bytes;
}

fn dataBytes(env: *Environment, value: Value, encoding: Encoding) ?DataBytes {
    if (value == .string) {
        const bytes = platform.encodeString(env.allocator, value.string, encodingName(encoding)) catch return null;
        return .{ .bytes = bytes, .owned = true };
    }
    if (platform.isBuffer(value)) {
        const bytes = bufferDataBytes(env, value) orelse return null;
        return .{ .bytes = bytes, .owned = true };
    }
    if (typedArray.rawBytes(value)) |bytes| return .{ .bytes = bytes, .owned = false };
    return null;
}

const ErrorInfo = struct { code: []const u8, errno: i64, description: []const u8 };

fn errorInfo(err: anyerror) ErrorInfo {
    return switch (err) {
        error.FileNotFound => .{ .code = "ENOENT", .errno = -2, .description = "no such file or directory" },
        error.AccessDenied, error.PermissionDenied => .{ .code = "EACCES", .errno = -13, .description = "permission denied" },
        error.PathAlreadyExists => .{ .code = "EEXIST", .errno = -17, .description = "file already exists" },
        error.NotDir => .{ .code = "ENOTDIR", .errno = -20, .description = "not a directory" },
        error.IsDir => .{ .code = "EISDIR", .errno = -21, .description = "illegal operation on a directory" },
        error.DirNotEmpty => .{ .code = "ENOTEMPTY", .errno = -39, .description = "directory not empty" },
        error.SymLinkLoop => .{ .code = "ELOOP", .errno = -40, .description = "too many symbolic links encountered" },
        error.NameTooLong => .{ .code = "ENAMETOOLONG", .errno = -36, .description = "name too long" },
        error.NoSpaceLeft => .{ .code = "ENOSPC", .errno = -28, .description = "no space left on device" },
        error.ReadOnlyFileSystem => .{ .code = "EROFS", .errno = -30, .description = "read-only file system" },
        error.FileTooBig => .{ .code = "EFBIG", .errno = -27, .description = "file too large" },
        error.WouldBlock => .{ .code = "EAGAIN", .errno = -11, .description = "resource temporarily unavailable" },
        error.Busy => .{ .code = "EBUSY", .errno = -16, .description = "resource busy or locked" },
        error.SystemResources => .{ .code = "ENOMEM", .errno = -12, .description = "not enough memory" },
        error.InvalidArgument, error.BadPathName, error.InvalidUtf8 => .{ .code = "EINVAL", .errno = -22, .description = "invalid argument" },
        else => .{ .code = "EIO", .errno = -5, .description = "i/o error" },
    };
}

fn throwFsError(env: *Environment, err: anyerror, syscall_name: []const u8, path: []const u8) void {
    const info = errorInfo(err);
    const allocated = std.fmt.allocPrint(env.allocator, "{s}: {s}, {s} '{s}'", .{ info.code, info.description, syscall_name, path }) catch null;
    defer if (allocated) |message| env.allocator.free(message);
    const message = allocated orelse "filesystem error";
    _ = errorMod.throwError(env, "Error", .{ .string = message });
    if (env.throw_value != .js_object) return;
    const obj = env.throw_value.js_object;
    obj.properties.put("code", .{ .string = info.code }) catch {};
    obj.properties.put("errno", .{ .integer = info.errno }) catch {};
    obj.properties.put("syscall", .{ .string = syscall_name }) catch {};
    obj.properties.put("path", ownString(env, path)) catch {};
}

fn ioOf(env: *Environment) ?std.Io {
    return env.io;
}

pub fn ReadFileSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const encoding = readEncoding(args, 1, env);
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path.bytes, env.allocator, std.Io.Limit.limited(MAX_FILE_SIZE)) catch |err| {
        throwFsError(env, err, "open", path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    if (encoding) |enc| {
        defer env.allocator.free(bytes);
        const decoded = platform.decodeBytes(env.allocator, bytes, encodingName(enc)) catch return .{ .value = .{ .void = {} } };
        env.owned_strings.append(env.allocator, decoded) catch {};
        return .{ .value = .{ .string = decoded } };
    }
    defer env.allocator.free(bytes);
    return .{ .value = platform.createBuffer(env, bytes) };
}

fn writeBytes(env: *Environment, path: []const u8, bytes: []const u8, append: bool, exclusive: bool) !void {
    const io = env.io orelse return error.NoIo;
    if (append) {
        const existing = std.Io.Dir.cwd().readFileAlloc(io, path, env.allocator, std.Io.Limit.limited(MAX_FILE_SIZE)) catch |err| switch (err) {
            error.FileNotFound => try env.allocator.alloc(u8, 0),
            else => return err,
        };
        defer env.allocator.free(existing);
        const combined = try env.allocator.alloc(u8, existing.len + bytes.len);
        defer env.allocator.free(combined);
        @memcpy(combined[0..existing.len], existing);
        @memcpy(combined[existing.len..], bytes);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = combined });
        return;
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes, .flags = .{ .exclusive = exclusive } });
}

fn writeFileImpl(args: []Value, env: *Environment, force_append: bool) Types.BuiltinResult {
    if (args.len < 2) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"data\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const encoding = readEncoding(args, 2, env) orelse .utf8;
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    const data = dataBytes(env, args[1], encoding) orelse {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"data\" argument must be of type string, Buffer, Uint8Array or DataView");
        return .{ .value = .{ .void = {} } };
    };
    defer data.deinit(env.allocator);
    const flag = readFlag(args, 2);
    const append = force_append or isAppendFlag(flag);
    writeBytes(env, path.bytes, data.bytes, append, isExclusiveFlag(flag)) catch |err| {
        throwFsError(env, err, "open", path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .void = {} } };
}

pub fn WriteFileSync(args: []Value, env: *Environment) Types.BuiltinResult {
    return writeFileImpl(args, env, false);
}

pub fn AppendFileSync(args: []Value, env: *Environment) Types.BuiltinResult {
    return writeFileImpl(args, env, true);
}

pub fn ExistsSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .boolean = false } };
    const path = pathArgNoThrow(env, args[0]) orelse return .{ .value = .{ .boolean = false } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .boolean = false } };
    _ = std.Io.Dir.cwd().statFile(io, path.bytes, .{}) catch return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = true } };
}

pub fn ReaddirSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    var dir = std.Io.Dir.cwd().openDir(io, path.bytes, .{ .iterate = true }) catch |err| {
        throwFsError(env, err, "scandir", path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    defer dir.close(io);
    const out = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, out) catch {};
    var it = dir.iterate();
    while (it.next(io) catch |err| {
        throwFsError(env, err, "scandir", path.bytes);
        return .{ .value = .{ .void = {} } };
    }) |entry| {
        const name = env.allocator.dupe(u8, entry.name) catch continue;
        env.owned_strings.append(env.allocator, name) catch {};
        out.elements.append(env.allocator, .{ .string = name }) catch {};
    }
    return .{ .value = .{ .array = out } };
}

fn makeStat(env: *Environment, st: std.Io.File.Stat) Value {
    const obj = Ast.ObjectValue.init(env.allocator) catch return .{ .void = {} };
    env.objects.append(env.allocator, obj) catch {};
    obj.prototype = env.objectPrototype();
    obj.properties.put("@@type", .{ .string = "Stats" }) catch {};
    obj.properties.put("@@stat_kind", .{ .string = @tagName(st.kind) }) catch {};
    obj.properties.put("size", .{ .integer = @intCast(st.size) }) catch {};
    obj.properties.put("mode", .{ .integer = @intCast(@backingInt(st.permissions)) }) catch {};
    obj.properties.put("mtimeMs", .{ .float = @floatFromInt(st.mtime.toMilliseconds()) }) catch {};
    for ([_][]const u8{ "isFile", "isDirectory" }) |method_name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "fs", method_name) catch continue;
        obj.properties.put(method_name, stub) catch {};
    }
    return .{ .js_object = obj };
}

pub fn StatSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    const st = std.Io.Dir.cwd().statFile(io, path.bytes, .{}) catch |err| {
        throwFsError(env, err, "stat", path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = makeStat(env, st) };
}

pub fn LstatSync(args: []Value, env: *Environment) Types.BuiltinResult {
    return StatSync(args, env);
}

fn statReceiver(args: []Value, env: *Environment) ?*Ast.ObjectValue {
    if (args.len == 0 or args[0] != .js_object) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "Method called on incompatible receiver");
        return null;
    }
    return args[0].js_object;
}

pub fn StatsIsFile(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = statReceiver(args, env) orelse return .{ .value = .{ .boolean = false } };
    const kind = obj.properties.get("@@stat_kind") orelse return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = kind == .string and std.mem.eql(u8, kind.string, "file") } };
}

pub fn StatsIsDirectory(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = statReceiver(args, env) orelse return .{ .value = .{ .boolean = false } };
    const kind = obj.properties.get("@@stat_kind") orelse return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = kind == .string and std.mem.eql(u8, kind.string, "directory") } };
}

pub fn MkdirSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    var recursive = false;
    if (optionValue(args, 1, "recursive")) |raw| {
        if (raw == .boolean) recursive = raw.boolean;
    }
    if (recursive) {
        std.Io.Dir.cwd().createDirPath(io, path.bytes) catch |err| {
            throwFsError(env, err, "mkdir", path.bytes);
            return .{ .value = .{ .void = {} } };
        };
    } else {
        std.Io.Dir.cwd().createDir(io, path.bytes, .default_dir) catch |err| {
            throwFsError(env, err, "mkdir", path.bytes);
            return .{ .value = .{ .void = {} } };
        };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn UnlinkSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    std.Io.Dir.cwd().deleteFile(io, path.bytes) catch |err| {
        throwFsError(env, err, "unlink", path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .void = {} } };
}

pub fn RmSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    var recursive = false;
    var force = false;
    if (optionValue(args, 1, "recursive")) |raw| {
        if (raw == .boolean) recursive = raw.boolean;
    }
    if (optionValue(args, 1, "force")) |raw| {
        if (raw == .boolean) force = raw.boolean;
    }
    const st = std.Io.Dir.cwd().statFile(io, path.bytes, .{}) catch |err| {
        if (force and err == error.FileNotFound) return .{ .value = .{ .void = {} } };
        throwFsError(env, err, "rm", path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    if (st.kind == .directory) {
        if (!recursive) {
            throwFsError(env, error.IsDir, "rm", path.bytes);
            return .{ .value = .{ .void = {} } };
        }
        std.Io.Dir.cwd().deleteTree(io, path.bytes) catch |err| {
            if (force and err == error.FileNotFound) return .{ .value = .{ .void = {} } };
            throwFsError(env, err, "rm", path.bytes);
            return .{ .value = .{ .void = {} } };
        };
    } else {
        std.Io.Dir.cwd().deleteFile(io, path.bytes) catch |err| {
            if (force and err == error.FileNotFound) return .{ .value = .{ .void = {} } };
            throwFsError(env, err, "rm", path.bytes);
            return .{ .value = .{ .void = {} } };
        };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn RenameSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"oldPath\" and \"newPath\" arguments must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const old_path = pathArg(env, args[0], "oldPath") orelse return .{ .value = .{ .void = {} } };
    defer old_path.deinit(env.allocator);
    const new_path = pathArg(env, args[1], "newPath") orelse return .{ .value = .{ .void = {} } };
    defer new_path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    const cwd = std.Io.Dir.cwd();
    cwd.rename(old_path.bytes, cwd, new_path.bytes, io) catch |err| {
        throwFsError(env, err, "rename", old_path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .void = {} } };
}

pub fn CopyFileSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"src\" and \"dest\" arguments must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const src = pathArg(env, args[0], "src") orelse return .{ .value = .{ .void = {} } };
    defer src.deinit(env.allocator);
    const dest = pathArg(env, args[1], "dest") orelse return .{ .value = .{ .void = {} } };
    defer dest.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    const cwd = std.Io.Dir.cwd();
    cwd.copyFile(src.bytes, cwd, dest.bytes, io, .{}) catch |err| {
        throwFsError(env, err, "copyfile", src.bytes);
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .void = {} } };
}

pub fn RealpathSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    const real = std.Io.Dir.cwd().realPathFileAlloc(io, path.bytes, env.allocator) catch |err| {
        throwFsError(env, err, "realpath", path.bytes);
        return .{ .value = .{ .void = {} } };
    };
    defer env.allocator.free(real);
    return .{ .value = ownString(env, real) };
}

pub fn AccessSync(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwCodeError(env, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be specified");
        return .{ .value = .{ .void = {} } };
    }
    const path = pathArg(env, args[0], "path") orelse return .{ .value = .{ .void = {} } };
    defer path.deinit(env.allocator);
    const io = ioOf(env) orelse return .{ .value = .{ .void = {} } };
    var mode: i64 = 0;
    if (args.len > 1 and args[1] == .integer) mode = args[1].integer;
    const cwd = std.Io.Dir.cwd();
    if (mode == 0) {
        _ = cwd.statFile(io, path.bytes, .{}) catch |err| {
            throwFsError(env, err, "access", path.bytes);
            return .{ .value = .{ .void = {} } };
        };
    } else {
        cwd.access(io, path.bytes, .{
            .read = (mode & 4) != 0,
            .write = (mode & 2) != 0,
            .execute = (mode & 1) != 0,
        }) catch |err| {
            throwFsError(env, err, "access", path.bytes);
            return .{ .value = .{ .void = {} } };
        };
    }
    return .{ .value = .{ .void = {} } };
}

pub const FS_CONSTANTS_OBJECT = Types.BuiltinObjectImpl{
    .name = "fs.constants",
    .methods = &.{},
    .properties = &[_]Types.BuiltinProperty{
        .{ .name = "F_OK", .value = .{ .integer = 0 } },
        .{ .name = "R_OK", .value = .{ .integer = 4 } },
        .{ .name = "W_OK", .value = .{ .integer = 2 } },
        .{ .name = "X_OK", .value = .{ .integer = 1 } },
    },
};

pub const FS_OBJECT = Types.BuiltinObjectImpl{
    .name = "fs",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "readFileSync", .func = ReadFileSync },
        .{ .name = "writeFileSync", .func = WriteFileSync },
        .{ .name = "appendFileSync", .func = AppendFileSync },
        .{ .name = "existsSync", .func = ExistsSync },
        .{ .name = "readdirSync", .func = ReaddirSync },
        .{ .name = "statSync", .func = StatSync },
        .{ .name = "lstatSync", .func = LstatSync },
        .{ .name = "isFile", .func = StatsIsFile },
        .{ .name = "isDirectory", .func = StatsIsDirectory },
        .{ .name = "mkdirSync", .func = MkdirSync },
        .{ .name = "unlinkSync", .func = UnlinkSync },
        .{ .name = "rmSync", .func = RmSync },
        .{ .name = "renameSync", .func = RenameSync },
        .{ .name = "copyFileSync", .func = CopyFileSync },
        .{ .name = "realpathSync", .func = RealpathSync },
        .{ .name = "accessSync", .func = AccessSync },
    },
    .properties = &[_]Types.BuiltinProperty{
        .{ .name = "constants", .value = .{ .object = @ptrCast(&FS_CONSTANTS_OBJECT) } },
    },
};
