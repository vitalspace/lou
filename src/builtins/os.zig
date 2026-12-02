const std = @import("std");
const builtin = @import("builtin");
const Types = @import("../types/types.zig");

const Value = Types.Value;
const Environment = Types.Environment;

fn ownString(env: *Environment, text: []const u8) Value {
    const owned = env.allocator.dupe(u8, text) catch return .{ .void = {} };
    env.owned_strings.append(env.allocator, owned) catch {
        env.allocator.free(owned);
        return .{ .void = {} };
    };
    return .{ .string = owned };
}

fn processEnv(env: *Environment, name: []const u8) ?[]const u8 {
    const process = env.get("process") orelse return null;
    if (process != .js_object) return null;
    const env_obj = process.js_object.properties.get("env") orelse return null;
    if (env_obj != .js_object) return null;
    const value = env_obj.js_object.properties.get(name) orelse return null;
    return if (value == .string) value.string else null;
}

pub fn Platform(_: []Value, _: *Environment) Types.BuiltinResult {
    const name = switch (builtin.os.tag) {
        .linux => "linux",
        .macos => "darwin",
        .windows => "win32",
        .freebsd => "freebsd",
        .openbsd => "openbsd",
        .netbsd => "netbsd",
        .dragonfly => "dragonfly",
        else => @tagName(builtin.os.tag),
    };
    return .{ .value = .{ .string = name } };
}

pub fn Arch(_: []Value, _: *Environment) Types.BuiltinResult {
    const name = switch (builtin.cpu.arch) {
        .x86_64 => "x64",
        .x86 => "ia32",
        .aarch64 => "arm64",
        .arm => "arm",
        .riscv64 => "riscv64",
        .powerpc64 => "ppc64",
        .powerpc64le => "ppc64",
        .s390x => "s390x",
        else => @tagName(builtin.cpu.arch),
    };
    return .{ .value = .{ .string = name } };
}

pub fn Endianness(_: []Value, _: *Environment) Types.BuiltinResult {
    const name = if (builtin.cpu.arch.endian() == .little) "LE" else "BE";
    return .{ .value = .{ .string = name } };
}

pub fn Homedir(_: []Value, env: *Environment) Types.BuiltinResult {
    if (processEnv(env, "HOME")) |home| {
        if (home.len > 0) return .{ .value = ownString(env, home) };
    }
    if (processEnv(env, "USERPROFILE")) |home| {
        if (home.len > 0) return .{ .value = ownString(env, home) };
    }
    return .{ .value = .{ .string = "" } };
}

pub fn Tmpdir(_: []Value, env: *Environment) Types.BuiltinResult {
    const names = [_][]const u8{ "TMPDIR", "TEMP", "TMP" };
    for (names) |name| {
        if (processEnv(env, name)) |dir| {
            if (dir.len > 0) return .{ .value = ownString(env, dir) };
        }
    }
    return .{ .value = .{ .string = "/tmp" } };
}

pub fn Hostname(_: []Value, env: *Environment) Types.BuiltinResult {
    var buffer: [std.posix.HOST_NAME_MAX]u8 = undefined;
    const name = std.posix.gethostname(&buffer) catch return .{ .value = .{ .string = "" } };
    return .{ .value = ownString(env, name) };
}

pub fn Type(_: []Value, env: *Environment) Types.BuiltinResult {
    const uts = std.posix.uname();
    return .{ .value = ownString(env, std.mem.sliceTo(&uts.sysname, 0)) };
}

pub fn Release(_: []Value, env: *Environment) Types.BuiltinResult {
    const uts = std.posix.uname();
    return .{ .value = ownString(env, std.mem.sliceTo(&uts.release, 0)) };
}

pub const OS_OBJECT = Types.BuiltinObjectImpl{
    .name = "os",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "platform", .func = Platform },
        .{ .name = "arch", .func = Arch },
        .{ .name = "endianness", .func = Endianness },
        .{ .name = "homedir", .func = Homedir },
        .{ .name = "tmpdir", .func = Tmpdir },
        .{ .name = "hostname", .func = Hostname },
        .{ .name = "type", .func = Type },
        .{ .name = "release", .func = Release },
    },
    .properties = &[_]Types.BuiltinProperty{
        .{ .name = "EOL", .value = .{ .string = "\n" } },
    },
};
