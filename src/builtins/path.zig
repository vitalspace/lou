const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const errorMod = @import("error.zig");

const Allocator = std.mem.Allocator;
const Value = Types.Value;

/// POSIX path helpers. The public functions allocate their result with the
/// supplied allocator; callers own the returned slice.
pub fn normalize(allocator: Allocator, path: []const u8) ![]u8 {
    if (path.len == 0) return allocator.dupe(u8, ".");

    const absolute = path[0] == '/';
    const trailing = path[path.len - 1] == '/';

    const body = try normalizeSegments(allocator, path, absolute);
    defer allocator.free(body);

    if (body.len == 0) {
        if (absolute) return allocator.dupe(u8, "/");
        return allocator.dupe(u8, if (trailing) "./" else ".");
    }

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    if (absolute) try out.append(allocator, '/');
    try out.appendSlice(allocator, body);
    if (trailing) try out.append(allocator, '/');
    return out.toOwnedSlice(allocator);
}

fn normalizeSegments(allocator: Allocator, path: []const u8, absolute: bool) ![]u8 {
    var stack = std.ArrayList([]const u8).empty;
    defer stack.deinit(allocator);

    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".")) continue;
        if (std.mem.eql(u8, segment, "..")) {
            if (stack.items.len > 0 and !std.mem.eql(u8, stack.items[stack.items.len - 1], "..")) {
                _ = stack.pop();
            } else if (!absolute) {
                try stack.append(allocator, segment);
            }
            continue;
        }
        try stack.append(allocator, segment);
    }

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    for (stack.items, 0..) |segment, index| {
        if (index > 0) try out.append(allocator, '/');
        try out.appendSlice(allocator, segment);
    }
    return out.toOwnedSlice(allocator);
}

pub fn join(allocator: Allocator, parts: []const []const u8) ![]u8 {
    var combined = std.ArrayList(u8).empty;
    defer combined.deinit(allocator);

    for (parts) |part| {
        if (part.len == 0) continue;
        if (combined.items.len > 0) try combined.append(allocator, '/');
        try combined.appendSlice(allocator, part);
    }

    if (combined.items.len == 0) return allocator.dupe(u8, ".");
    return normalize(allocator, combined.items);
}

pub fn resolve(allocator: Allocator, cwd: []const u8, parts: []const []const u8) ![]u8 {
    var combined = std.ArrayList(u8).empty;
    defer combined.deinit(allocator);

    var absolute = false;
    var index = parts.len;
    while (index > 0) {
        index -= 1;
        const part = parts[index];
        if (part.len == 0) continue;
        if (combined.items.len > 0) try combined.insertSlice(allocator, 0, "/");
        try combined.insertSlice(allocator, 0, part);
        if (part[0] == '/') {
            absolute = true;
            break;
        }
    }

    if (combined.items.len == 0) return normalize(allocator, cwd);

    if (!absolute) {
        var full = std.ArrayList(u8).empty;
        defer full.deinit(allocator);
        try full.appendSlice(allocator, cwd);
        try full.append(allocator, '/');
        try full.appendSlice(allocator, combined.items);
        return normalize(allocator, full.items);
    }

    return normalize(allocator, combined.items);
}

pub fn dirname(allocator: Allocator, path: []const u8) ![]u8 {
    if (path.len == 0) return allocator.dupe(u8, ".");

    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (trimmed.len == 0) return allocator.dupe(u8, "/");

    const slash = std.mem.lastIndexOfScalar(u8, trimmed, '/') orelse return allocator.dupe(u8, ".");
    if (slash == 0) return allocator.dupe(u8, "/");
    return allocator.dupe(u8, trimmed[0..slash]);
}

pub fn basename(allocator: Allocator, path: []const u8, suffix: ?[]const u8) ![]u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (trimmed.len == 0) return allocator.dupe(u8, "");

    const start = if (std.mem.lastIndexOfScalar(u8, trimmed, '/')) |slash| slash + 1 else 0;
    var base = trimmed[start..];

    if (suffix) |ext| {
        if (ext.len > 0 and ext.len <= base.len and std.mem.endsWith(u8, base, ext)) {
            base = base[0 .. base.len - ext.len];
        }
    }

    return allocator.dupe(u8, base);
}

pub fn extname(allocator: Allocator, path: []const u8) ![]u8 {
    var start_dot: ?usize = null;
    var start_part: usize = 0;
    var end: ?usize = null;
    var matched_slash = true;
    var pre_dot_state: i8 = 0;

    var i = path.len;
    while (i > 0) {
        i -= 1;
        const c = path[i];
        if (c == '/') {
            if (!matched_slash) {
                start_part = i + 1;
                break;
            }
            continue;
        }
        if (end == null) {
            matched_slash = false;
            end = i + 1;
        }
        if (c == '.') {
            if (start_dot == null) {
                start_dot = i;
            } else if (pre_dot_state != 1) {
                pre_dot_state = 1;
            }
        } else if (start_dot != null) {
            pre_dot_state = -1;
        }
    }

    const dot = start_dot orelse return allocator.dupe(u8, "");
    const end_index = end orelse return allocator.dupe(u8, "");
    if (pre_dot_state == 0) return allocator.dupe(u8, "");
    if (pre_dot_state == 1 and dot == end_index - 1 and dot == start_part + 1) {
        return allocator.dupe(u8, "");
    }
    return allocator.dupe(u8, path[dot..end_index]);
}

pub const Parsed = struct {
    root: []const u8,
    dir: []const u8,
    base: []const u8,
    ext: []const u8,
    name: []const u8,

    pub fn deinit(self: Parsed, allocator: Allocator) void {
        allocator.free(self.root);
        allocator.free(self.dir);
        allocator.free(self.base);
        allocator.free(self.ext);
        allocator.free(self.name);
    }
};

pub fn parse(allocator: Allocator, path: []const u8) !Parsed {
    const root: []const u8 = if (path.len > 0 and path[0] == '/') "/" else "";
    const trimmed = std.mem.trimEnd(u8, path, "/");

    var dir: []const u8 = "";
    var base: []const u8 = "";
    if (trimmed.len > 0) {
        if (std.mem.lastIndexOfScalar(u8, trimmed, '/')) |slash| {
            dir = trimmed[0..slash];
            if (dir.len == 0 and root.len > 0) dir = "/";
            base = trimmed[slash + 1 ..];
        } else {
            base = trimmed;
        }
    } else if (root.len > 0) {
        dir = "/";
    }

    const ext = try extname(allocator, base);
    errdefer allocator.free(ext);
    const name = try allocator.dupe(u8, base[0 .. base.len - ext.len]);
    errdefer allocator.free(name);
    const root_out = try allocator.dupe(u8, root);
    errdefer allocator.free(root_out);
    const dir_out = try allocator.dupe(u8, dir);
    errdefer allocator.free(dir_out);
    const base_out = try allocator.dupe(u8, base);

    return .{
        .root = root_out,
        .dir = dir_out,
        .base = base_out,
        .ext = ext,
        .name = name,
    };
}

pub fn format(
    allocator: Allocator,
    root: ?[]const u8,
    dir: ?[]const u8,
    base: ?[]const u8,
    name: ?[]const u8,
    ext: ?[]const u8,
) ![]u8 {
    // Node uses `dir || root` and `base || name + ext`; an empty string is
    // falsy, so it falls through to the next source.
    const dir_value = if (dir) |d| (if (d.len > 0) d else root) else root;
    const effective_dir = if (dir_value) |d| (if (d.len > 0) d else null) else null;

    var owned_base: ?[]u8 = null;
    defer if (owned_base) |b| allocator.free(b);
    const base_value = if (base) |b| (if (b.len > 0) b else null) else null;
    const effective_base = base_value orelse blk: {
        var joined = std.ArrayList(u8).empty;
        defer joined.deinit(allocator);
        try joined.appendSlice(allocator, name orelse "");
        if (ext) |e| {
            if (e.len > 0) {
                if (e[0] != '.') try joined.append(allocator, '.');
                try joined.appendSlice(allocator, e);
            }
        }
        owned_base = try joined.toOwnedSlice(allocator);
        break :blk owned_base.?;
    };

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    if (effective_dir) |d| {
        try out.appendSlice(allocator, d);
        if (!std.mem.eql(u8, d, root orelse "")) try out.append(allocator, '/');
    }
    try out.appendSlice(allocator, effective_base);
    return out.toOwnedSlice(allocator);
}

pub fn relative(allocator: Allocator, cwd: []const u8, from: []const u8, to: []const u8) ![]u8 {
    const resolved_from = try resolve(allocator, cwd, &[_][]const u8{from});
    defer allocator.free(resolved_from);
    const resolved_to = try resolve(allocator, cwd, &[_][]const u8{to});
    defer allocator.free(resolved_to);

    const from_trimmed = std.mem.trimEnd(u8, resolved_from, "/");
    const to_trimmed = std.mem.trimEnd(u8, resolved_to, "/");
    if (std.mem.eql(u8, from_trimmed, to_trimmed)) return allocator.dupe(u8, "");

    var from_it = std.mem.splitScalar(u8, std.mem.trimStart(u8, resolved_from, "/"), '/');
    var to_it = std.mem.splitScalar(u8, std.mem.trimStart(u8, resolved_to, "/"), '/');

    var from_parts = std.ArrayList([]const u8).empty;
    defer from_parts.deinit(allocator);
    var to_parts = std.ArrayList([]const u8).empty;
    defer to_parts.deinit(allocator);

    while (from_it.next()) |part| {
        if (part.len > 0) try from_parts.append(allocator, part);
    }
    while (to_it.next()) |part| {
        if (part.len > 0) try to_parts.append(allocator, part);
    }

    var common: usize = 0;
    while (common < from_parts.items.len and common < to_parts.items.len and std.mem.eql(u8, from_parts.items[common], to_parts.items[common])) {
        common += 1;
    }

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    var first = true;
    var i = common;
    while (i < from_parts.items.len) : (i += 1) {
        if (!first) try out.append(allocator, '/');
        try out.appendSlice(allocator, "..");
        first = false;
    }
    i = common;
    while (i < to_parts.items.len) : (i += 1) {
        if (!first) try out.append(allocator, '/');
        try out.appendSlice(allocator, to_parts.items[i]);
        first = false;
    }
    return out.toOwnedSlice(allocator);
}

fn currentCwd(env: *Types.Environment) ?[]u8 {
    const allocator = env.allocator;
    const io = env.io orelse return allocator.dupe(u8, ".") catch null;
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = std.Io.Dir.cwd().realPath(io, &buffer) catch return allocator.dupe(u8, ".") catch null;
    return allocator.dupe(u8, buffer[0..len]) catch null;
}

fn own(env: *Types.Environment, bytes: []u8) ?[]const u8 {
    env.owned_strings.append(env.allocator, bytes) catch {
        env.allocator.free(bytes);
        return null;
    };
    return bytes;
}

fn typeError(env: *Types.Environment, message: []const u8) Types.BuiltinResult {
    return .{ .value = errorMod.throwError(env, "TypeError", .{ .string = message }) };
}

fn requireString(args: []const Value, env: *Types.Environment, index: usize, name: []const u8) ?[]const u8 {
    if (index >= args.len) {
        _ = typeError(env, name);
        return null;
    }
    return switch (args[index]) {
        .string => |s| blk: {
            if (std.mem.indexOfScalar(u8, s, 0) != null) {
                _ = typeError(env, "Path must be a string without null bytes");
                break :blk null;
            }
            break :blk s;
        },
        else => blk: {
            _ = typeError(env, name);
            break :blk null;
        },
    };
}

fn optionalString(args: []const Value, env: *Types.Environment, index: usize, name: []const u8) ?[]const u8 {
    if (index >= args.len or args[index] == .void) return "";
    return requireString(args, env, index, name);
}

pub fn Join(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    var parts = std.ArrayList([]const u8).empty;
    defer parts.deinit(env.allocator);
    for (args, 0..) |_, index| {
        const part = requireString(args, env, index, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
        parts.append(env.allocator, part) catch return .{ .value = .{ .void = {} } };
    }
    const result = join(env.allocator, parts.items) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

pub fn Resolve(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    var parts = std.ArrayList([]const u8).empty;
    defer parts.deinit(env.allocator);
    for (args, 0..) |_, index| {
        const part = requireString(args, env, index, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
        parts.append(env.allocator, part) catch return .{ .value = .{ .void = {} } };
    }
    const cwd = currentCwd(env) orelse return .{ .value = .{ .void = {} } };
    defer env.allocator.free(cwd);
    const result = resolve(env.allocator, cwd, parts.items) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

pub fn Normalize(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const path = requireString(args, env, 0, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
    const result = normalize(env.allocator, path) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

pub fn Dirname(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const path = requireString(args, env, 0, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
    const result = dirname(env.allocator, path) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

pub fn Basename(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const path = requireString(args, env, 0, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
    var suffix: ?[]const u8 = null;
    if (args.len > 1 and args[1] != .void) {
        suffix = requireString(args, env, 1, "Suffix must be a string") orelse return .{ .value = .{ .void = {} } };
    }
    const result = basename(env.allocator, path, suffix) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

pub fn Extname(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const path = requireString(args, env, 0, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
    const result = extname(env.allocator, path) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

pub fn IsAbsolute(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const path = requireString(args, env, 0, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .boolean = path.len > 0 and path[0] == '/' } };
}

pub fn ToNamespacedPath(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const path = requireString(args, env, 0, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = path } };
}

pub fn Parse(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const path = requireString(args, env, 0, "Path must be a string") orelse return .{ .value = .{ .void = {} } };
    const parsed = parse(env.allocator, path) catch return .{ .value = .{ .void = {} } };

    const obj = Ast.ObjectValue.init(env.allocator) catch {
        parsed.deinit(env.allocator);
        return .{ .value = .{ .void = {} } };
    };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        parsed.deinit(env.allocator);
        return .{ .value = .{ .void = {} } };
    };

    const root = own(env, @constCast(parsed.root)) orelse return .{ .value = .{ .void = {} } };
    const dir = own(env, @constCast(parsed.dir)) orelse return .{ .value = .{ .void = {} } };
    const base = own(env, @constCast(parsed.base)) orelse return .{ .value = .{ .void = {} } };
    const ext = own(env, @constCast(parsed.ext)) orelse return .{ .value = .{ .void = {} } };
    const name = own(env, @constCast(parsed.name)) orelse return .{ .value = .{ .void = {} } };

    obj.properties.put("root", .{ .string = root }) catch {};
    obj.properties.put("dir", .{ .string = dir }) catch {};
    obj.properties.put("base", .{ .string = base }) catch {};
    obj.properties.put("ext", .{ .string = ext }) catch {};
    obj.properties.put("name", .{ .string = name }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

fn objectProperty(obj: *Ast.ObjectValue, name: []const u8) ?Value {
    return obj.properties.get(name);
}

fn optionalObjectString(obj: *Ast.ObjectValue, env: *Types.Environment, name: []const u8) ?[]const u8 {
    const value = objectProperty(obj, name) orelse return "";
    return switch (value) {
        .void => "",
        .string => |s| blk: {
            if (std.mem.indexOfScalar(u8, s, 0) != null) {
                _ = typeError(env, "Path must be a string without null bytes");
                break :blk null;
            }
            break :blk s;
        },
        else => blk: {
            _ = typeError(env, name);
            break :blk null;
        },
    };
}

pub fn Format(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) {
        _ = typeError(env, "Path must be an object");
        return .{ .value = .{ .void = {} } };
    }
    const obj = args[0].js_object;

    const root = optionalObjectString(obj, env, "root") orelse return .{ .value = .{ .void = {} } };
    const dir = optionalObjectString(obj, env, "dir") orelse return .{ .value = .{ .void = {} } };
    const base = optionalObjectString(obj, env, "base") orelse return .{ .value = .{ .void = {} } };
    const name = optionalObjectString(obj, env, "name") orelse return .{ .value = .{ .void = {} } };
    const ext = optionalObjectString(obj, env, "ext") orelse return .{ .value = .{ .void = {} } };

    const result = format(
        env.allocator,
        if (objectProperty(obj, "root") == null or objectProperty(obj, "root").? == .void) null else root,
        if (objectProperty(obj, "dir") == null or objectProperty(obj, "dir").? == .void) null else dir,
        if (objectProperty(obj, "base") == null or objectProperty(obj, "base").? == .void) null else base,
        if (objectProperty(obj, "name") == null or objectProperty(obj, "name").? == .void) null else name,
        if (objectProperty(obj, "ext") == null or objectProperty(obj, "ext").? == .void) null else ext,
    ) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

pub fn Relative(args: []Value, env: *Types.Environment) Types.BuiltinResult {
    const from = requireString(args, env, 0, "From path must be a string") orelse return .{ .value = .{ .void = {} } };
    const to = requireString(args, env, 1, "To path must be a string") orelse return .{ .value = .{ .void = {} } };
    const cwd = currentCwd(env) orelse return .{ .value = .{ .void = {} } };
    defer env.allocator.free(cwd);
    const result = relative(env.allocator, cwd, from, to) catch return .{ .value = .{ .void = {} } };
    const owned = own(env, result) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .string = owned } };
}

const PATH_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "join", .func = Join },
    .{ .name = "resolve", .func = Resolve },
    .{ .name = "normalize", .func = Normalize },
    .{ .name = "dirname", .func = Dirname },
    .{ .name = "basename", .func = Basename },
    .{ .name = "extname", .func = Extname },
    .{ .name = "relative", .func = Relative },
    .{ .name = "isAbsolute", .func = IsAbsolute },
    .{ .name = "parse", .func = Parse },
    .{ .name = "format", .func = Format },
    .{ .name = "toNamespacedPath", .func = ToNamespacedPath },
};

const PATH_PROPERTIES = [_]Types.BuiltinProperty{
    .{ .name = "sep", .value = .{ .string = "/" } },
    .{ .name = "delimiter", .value = .{ .string = ":" } },
};

pub const PATH_OBJECT = Types.BuiltinObjectImpl{
    .name = "path",
    .methods = &.{},
    .statics = &PATH_METHODS,
    .properties = &PATH_PROPERTIES,
};

const testing = std.testing;

fn expectString(expected: []const u8, actual: []u8) !void {
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

fn expectParsed(expected: Parsed, actual: Parsed) !void {
    defer actual.deinit(testing.allocator);
    try testing.expectEqualStrings(expected.root, actual.root);
    try testing.expectEqualStrings(expected.dir, actual.dir);
    try testing.expectEqualStrings(expected.base, actual.base);
    try testing.expectEqualStrings(expected.ext, actual.ext);
    try testing.expectEqualStrings(expected.name, actual.name);
}

test "path.normalize POSIX edge cases" {
    const allocator = testing.allocator;
    try expectString(".", try normalize(allocator, ""));
    try expectString(".", try normalize(allocator, "."));
    try expectString("..", try normalize(allocator, ".."));
    try expectString("/", try normalize(allocator, "//"));
    try expectString("a/", try normalize(allocator, "a//"));
    try expectString("a/b", try normalize(allocator, "a/./b"));
    try expectString("b", try normalize(allocator, "a/../b"));
    try expectString("../", try normalize(allocator, "..//"));
    try expectString("./", try normalize(allocator, "a/../"));
    try expectString("/a/", try normalize(allocator, "/a/b/../"));
    try expectString("/a/b/", try normalize(allocator, "//a//b//"));
}

test "path.join POSIX edge cases" {
    const allocator = testing.allocator;
    try expectString(".", try join(allocator, &[_][]const u8{}));
    try expectString(".", try join(allocator, &[_][]const u8{ "", "" }));
    try expectString("a/b", try join(allocator, &[_][]const u8{ "a", "b" }));
    try expectString("/a", try join(allocator, &[_][]const u8{ "/", "a" }));
    try expectString("a/b", try join(allocator, &[_][]const u8{ "a", "/b" }));
    try expectString("a/b/", try join(allocator, &[_][]const u8{ "a/", "b/" }));
    try expectString(".", try join(allocator, &[_][]const u8{ "a", ".." }));
    try expectString("a/b/c", try join(allocator, &[_][]const u8{ "a/", "/b/", "c" }));
}

test "path.resolve POSIX edge cases" {
    const allocator = testing.allocator;
    const cwd = "/foo/bar";
    try expectString("/foo/bar", try resolve(allocator, cwd, &[_][]const u8{}));
    try expectString("/foo/bar", try resolve(allocator, cwd, &[_][]const u8{""}));
    try expectString("/foo/bar/a", try resolve(allocator, cwd, &[_][]const u8{"a"}));
    try expectString("/a", try resolve(allocator, cwd, &[_][]const u8{"/a"}));
    try expectString("/b", try resolve(allocator, cwd, &[_][]const u8{ "a", "/b" }));
    try expectString("/a/b", try resolve(allocator, cwd, &[_][]const u8{ "/a", "b" }));
    try expectString("/foo", try resolve(allocator, cwd, &[_][]const u8{".."}));
    try expectString("/", try resolve(allocator, cwd, &[_][]const u8{"/"}));
}

test "path.dirname POSIX edge cases" {
    const allocator = testing.allocator;
    try expectString(".", try dirname(allocator, ""));
    try expectString(".", try dirname(allocator, "a"));
    try expectString("/", try dirname(allocator, "/"));
    try expectString("/", try dirname(allocator, "/a"));
    try expectString("/a", try dirname(allocator, "/a/b"));
    try expectString("a/", try dirname(allocator, "a//b"));
    try expectString("a", try dirname(allocator, "a/b//"));
}

test "path.basename POSIX edge cases" {
    const allocator = testing.allocator;
    try expectString("", try basename(allocator, "/", null));
    try expectString("b", try basename(allocator, "/a/b", null));
    try expectString("b", try basename(allocator, "a/b.js", ".js"));
    try expectString("b.", try basename(allocator, "a/b.js", "js"));
    try expectString("", try basename(allocator, ".bashrc", ".bashrc"));
    try expectString("a", try basename(allocator, "a.", "."));
    try expectString("b", try basename(allocator, "a/b/", null));
}

test "path.extname POSIX edge cases" {
    const allocator = testing.allocator;
    try expectString("", try extname(allocator, ".bashrc"));
    try expectString(".", try extname(allocator, "a."));
    try expectString(".gz", try extname(allocator, "a.tar.gz"));
    try expectString("", try extname(allocator, ".."));
    try expectString(".", try extname(allocator, "..."));
    try expectString(".a", try extname(allocator, "..a"));
    try expectString("", try extname(allocator, "/a/.b"));
}

test "path.parse POSIX edge cases" {
    const allocator = testing.allocator;
    try expectParsed(.{ .root = "", .dir = "", .base = "", .ext = "", .name = "" }, try parse(allocator, ""));
    try expectParsed(.{ .root = "/", .dir = "/", .base = "", .ext = "", .name = "" }, try parse(allocator, "/"));
    try expectParsed(.{ .root = "/", .dir = "/a", .base = "b.js", .ext = ".js", .name = "b" }, try parse(allocator, "/a/b.js"));
    try expectParsed(.{ .root = "", .dir = "a/", .base = "b", .ext = "", .name = "b" }, try parse(allocator, "a//b"));
    try expectParsed(.{ .root = "", .dir = "", .base = "a", .ext = "", .name = "a" }, try parse(allocator, "a/"));
}

test "path.format POSIX edge cases" {
    const allocator = testing.allocator;
    try expectString("/a.js", try format(allocator, "/", "/", "a.js", null, null));
    try expectString("/a/", try format(allocator, null, "/a", null, null, null));
    try expectString("b.js", try format(allocator, null, null, null, "b", ".js"));
    try expectString("/ab", try format(allocator, "/a", null, null, "b", null));
    try expectString("/a/b.js", try format(allocator, null, "/a", "b.js", "X", ".x"));
    try expectString("/a", try format(allocator, "/a", "", null, null, null));
    try expectString("/a/b.js", try format(allocator, null, "/a", null, "b", "js"));
    try expectString("/a//b", try format(allocator, null, "/a/", "b", null, null));
}

test "path.relative POSIX edge cases" {
    const allocator = testing.allocator;
    const cwd = "/foo/bar";
    try expectString("", try relative(allocator, cwd, "/a/b", "/a/b"));
    try expectString("../c", try relative(allocator, cwd, "/a/b", "/a/c"));
    try expectString("c", try relative(allocator, cwd, "/a/b", "/a/b/c"));
    try expectString("..", try relative(allocator, cwd, "/a/b/c", "/a/b"));
    try expectString("../b", try relative(allocator, cwd, "/a", "/b"));
    try expectString("a", try relative(allocator, cwd, "/", "/a"));
    try expectString("..", try relative(allocator, cwd, "/a", "/"));
}
