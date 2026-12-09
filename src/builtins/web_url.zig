const std = @import("std");
const Types = @import("../types/types.zig");
const throwError = @import("error.zig").throwError;

const Value = Types.Value;
const ObjectValue = Types.ObjectValue;
const Environment = Types.Environment;

fn owned(env: *Environment, text: []const u8) []const u8 {
    const copy = env.allocator.dupe(u8, text) catch return text;
    env.owned_strings.append(env.allocator, copy) catch {};
    return copy;
}

fn putString(env: *Environment, obj: *ObjectValue, key: []const u8, text: []const u8) void {
    obj.properties.put(key, .{ .string = owned(env, text) }) catch {};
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

fn tagOf(value: Value) ?[]const u8 {
    if (value != .js_object) return null;
    const tag = value.js_object.properties.get("@@type") orelse return null;
    if (tag != .string) return null;
    return tag.string;
}

fn percentDecode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out = std.ArrayList(u8).initCapacity(allocator, input.len) catch return error.OutOfMemory;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        const c = input[i];
        if (c == '+') {
            try out.append(allocator, ' ');
        } else if (c == '%' and i + 2 < input.len) {
            const hi = std.fmt.charToDigit(input[i + 1], 16) catch {
                try out.append(allocator, c);
                continue;
            };
            const lo = std.fmt.charToDigit(input[i + 2], 16) catch {
                try out.append(allocator, c);
                continue;
            };
            try out.append(allocator, hi * 16 + lo);
            i += 2;
        } else {
            try out.append(allocator, c);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn percentEncode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const hex = "0123456789ABCDEF";
    var out = std.ArrayList(u8).initCapacity(allocator, input.len) catch return error.OutOfMemory;
    errdefer out.deinit(allocator);
    for (input) |c| {
        const safe = std.ascii.isAlphanumeric(c) or c == '*' or c == '-' or c == '.' or c == '_';
        if (safe) {
            try out.append(allocator, c);
        } else if (c == ' ') {
            try out.append(allocator, '+');
        } else {
            try out.append(allocator, '%');
            try out.append(allocator, hex[c >> 4]);
            try out.append(allocator, hex[c & 0x0f]);
        }
    }
    return out.toOwnedSlice(allocator);
}

const UrlParts = struct {
    scheme: []const u8,
    authority: []const u8,
    path: []const u8,
    query: []const u8,
    fragment: []const u8,
};

fn parseAbsolute(raw: []const u8) ?UrlParts {
    const marker = std.mem.indexOf(u8, raw, "://") orelse return null;
    if (marker == 0) return null;
    const scheme = raw[0..marker];
    const after = raw[marker + 3 ..];
    var authority_end = after.len;
    for (after, 0..) |c, i| {
        if (c == '/' or c == '?' or c == '#') {
            authority_end = i;
            break;
        }
    }
    const authority = after[0..authority_end];
    var rest = after[authority_end..];
    var fragment: []const u8 = "";
    if (std.mem.indexOfScalar(u8, rest, '#')) |hash| {
        fragment = rest[hash + 1 ..];
        rest = rest[0..hash];
    }
    var query: []const u8 = "";
    if (std.mem.indexOfScalar(u8, rest, '?')) |q| {
        query = rest[q + 1 ..];
        rest = rest[0..q];
    }
    const path = if (rest.len == 0) "/" else rest;
    return .{ .scheme = scheme, .authority = authority, .path = path, .query = query, .fragment = fragment };
}

fn hasScheme(input: []const u8) bool {
    const marker = std.mem.indexOf(u8, input, "://") orelse return false;
    if (marker == 0) return false;
    for (input[0..marker], 0..) |c, i| {
        if (i == 0 and !std.ascii.isAlphabetic(c)) return false;
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '-' and c != '.') return false;
    }
    return true;
}

fn resolveRelative(allocator: std.mem.Allocator, input: []const u8, base: []const u8) ![]u8 {
    const parts = parseAbsolute(base) orelse return error.InvalidUrl;
    if (std.mem.startsWith(u8, input, "//")) {
        return std.fmt.allocPrint(allocator, "{s}:{s}", .{ parts.scheme, input });
    }
    if (input.len > 0 and input[0] == '/') {
        return std.fmt.allocPrint(allocator, "{s}://{s}{s}", .{ parts.scheme, parts.authority, input });
    }
    if (input.len > 0 and input[0] == '?') {
        return std.fmt.allocPrint(allocator, "{s}://{s}{s}{s}", .{ parts.scheme, parts.authority, parts.path, input });
    }
    if (input.len > 0 and input[0] == '#') {
        return std.fmt.allocPrint(allocator, "{s}://{s}{s}{s}", .{ parts.scheme, parts.authority, parts.path, input });
    }
    const slash = std.mem.lastIndexOfScalar(u8, parts.path, '/') orelse 0;
    const dir = parts.path[0 .. slash + 1];
    return std.fmt.allocPrint(allocator, "{s}://{s}{s}{s}", .{ parts.scheme, parts.authority, dir, input });
}

fn resolveInput(env: *Environment, input_raw: []const u8, base_raw: ?[]const u8) ![]u8 {
    const trimmed = std.mem.trim(u8, input_raw, " \t\r\n");
    if (hasScheme(trimmed)) return env.allocator.dupe(u8, trimmed);
    const base = base_raw orelse return error.InvalidUrl;
    return resolveRelative(env.allocator, trimmed, base);
}

fn authorityHost(authority: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| return authority[at + 1 ..];
    return authority;
}

fn splitHostPort(hostport: []const u8) struct { host: []const u8, port: []const u8 } {
    if (hostport.len > 0 and hostport[0] == '[') {
        const close = std.mem.indexOfScalar(u8, hostport, ']') orelse return .{ .host = hostport, .port = "" };
        const host = hostport[0 .. close + 1];
        if (close + 1 < hostport.len and hostport[close + 1] == ':') return .{ .host = host, .port = hostport[close + 2 ..] };
        return .{ .host = host, .port = "" };
    }
    if (std.mem.lastIndexOfScalar(u8, hostport, ':')) |colon| {
        const port = hostport[colon + 1 ..];
        if (port.len > 0) {
            for (port) |c| {
                if (!std.ascii.isDigit(c)) return .{ .host = hostport, .port = "" };
            }
            return .{ .host = hostport[0..colon], .port = port };
        }
    }
    return .{ .host = hostport, .port = "" };
}

fn defaultPort(scheme: []const u8, port: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(scheme, "http")) return std.mem.eql(u8, port, "80");
    if (std.ascii.eqlIgnoreCase(scheme, "https")) return std.mem.eql(u8, port, "443");
    return false;
}

fn makePairs(env: *Environment) ?*Types.ArrayObject {
    return newArray(env);
}

fn appendPair(env: *Environment, pairs: *Types.ArrayObject, key: []const u8, value: []const u8) void {
    const pair = newArray(env) orelse return;
    const k = owned(env, key);
    const v = owned(env, value);
    pair.elements.append(env.allocator, .{ .string = k }) catch return;
    pair.elements.append(env.allocator, .{ .string = v }) catch return;
    pairs.elements.append(env.allocator, .{ .array = pair }) catch return;
}

fn parseQueryInto(env: *Environment, pairs: *Types.ArrayObject, query: []const u8) void {
    var text = query;
    if (text.len > 0 and text[0] == '?') text = text[1..];
    var it = std.mem.splitScalar(u8, text, '&');
    while (it.next()) |part| {
        if (part.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, part, '=') orelse part.len;
        const raw_key = part[0..eq];
        const raw_value = if (eq < part.len) part[eq + 1 ..] else "";
        const key = percentDecode(env.allocator, raw_key) catch raw_key;
        const value = percentDecode(env.allocator, raw_value) catch raw_value;
        defer if (key.ptr != raw_key.ptr) env.allocator.free(key);
        defer if (value.ptr != raw_value.ptr) env.allocator.free(value);
        appendPair(env, pairs, key, value);
    }
}

fn pairsOf(value: Value) ?*Types.ArrayObject {
    if (value != .js_object) return null;
    const pairs = value.js_object.properties.get("@@pairs") orelse return null;
    if (pairs != .array) return null;
    return pairs.array;
}

fn pairKey(pair: Value) []const u8 {
    if (pair != .array or pair.array.elements.items.len < 2) return "";
    const key = pair.array.elements.items[0];
    return if (key == .string) key.string else "";
}

fn pairValue(pair: Value) []const u8 {
    if (pair != .array or pair.array.elements.items.len < 2) return "";
    const value = pair.array.elements.items[1];
    return if (value == .string) value.string else "";
}

fn syncOwner(env: *Environment, params: Value) void {
    if (params != .js_object) return;
    const owner = params.js_object.properties.get("@@owner") orelse return;
    if (owner != .js_object) return;
    const pairs = pairsOf(params) orelse return;
    var out = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return;
    defer out.deinit(env.allocator);
    var first = true;
    for (pairs.elements.items) |pair| {
        if (!first) out.append(env.allocator, '&') catch return;
        first = false;
        const key = percentEncode(env.allocator, pairKey(pair)) catch return;
        defer env.allocator.free(key);
        const value = percentEncode(env.allocator, pairValue(pair)) catch return;
        defer env.allocator.free(value);
        out.appendSlice(env.allocator, key) catch return;
        out.append(env.allocator, '=') catch return;
        out.appendSlice(env.allocator, value) catch return;
    }
    const query = out.toOwnedSlice(env.allocator) catch return;
    defer env.allocator.free(query);
    const search = std.fmt.allocPrint(env.allocator, "?{s}", .{query}) catch return;
    defer env.allocator.free(search);
    owner.js_object.properties.put("search", .{ .string = owned(env, search) }) catch {};

    const scheme = owner.js_object.properties.get("@@scheme");
    const authority = owner.js_object.properties.get("@@authority");
    const path = owner.js_object.properties.get("@@path");
    const fragment = owner.js_object.properties.get("@@fragment");
    if (scheme == null or scheme.? != .string or authority == null or authority.? != .string or path == null or path.? != .string) return;
    const hash = if (fragment) |f| (if (f == .string and f.string.len > 0) f.string else "") else "";
    const href = std.fmt.allocPrint(env.allocator, "{s}://{s}{s}{s}{s}", .{
        scheme.?.string, authority.?.string, path.?.string,
        if (query.len > 0) "?" else "",
        if (hash.len > 0) hash else "",
    }) catch return;
    if (query.len > 0) {
        env.allocator.free(href);
        const with_query = std.fmt.allocPrint(env.allocator, "{s}://{s}{s}?{s}{s}", .{
            scheme.?.string, authority.?.string, path.?.string, query,
            if (hash.len > 0) hash else "",
        }) catch return;
        owner.js_object.properties.put("href", .{ .string = owned(env, with_query) }) catch {};
        env.allocator.free(with_query);
        return;
    }
    owner.js_object.properties.put("href", .{ .string = owned(env, href) }) catch {};
    env.allocator.free(href);
}

pub fn URLConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    if (args.len == 0 or args[0] != .string) {
        _ = throwError(env, "TypeError", .{ .string = "Failed to construct 'URL': Invalid URL" });
        return fail;
    }
    const base: ?[]const u8 = if (args.len > 1 and args[1] == .string) args[1].string else null;
    const resolved = resolveInput(env, args[0].string, base) catch {
        _ = throwError(env, "TypeError", .{ .string = "Invalid URL" });
        return fail;
    };
    defer env.allocator.free(resolved);
    const parts = parseAbsolute(resolved) orelse {
        _ = throwError(env, "TypeError", .{ .string = "Invalid URL" });
        return fail;
    };
    const obj = newObject(env, "URL") orelse return fail;
    obj.properties.put("href", .{ .string = owned(env, resolved) }) catch {};
    const protocol = tryFormat(env.allocator, "{s}:", .{parts.scheme}) catch parts.scheme;
    defer if (protocol.ptr != parts.scheme.ptr) env.allocator.free(protocol);
    putString(env, obj, "protocol", protocol);
    const hostport = authorityHost(parts.authority);
    const hp = splitHostPort(hostport);
    const port = if (defaultPort(parts.scheme, hp.port)) "" else hp.port;
    putString(env, obj, "hostname", hp.host);
    const host = if (port.len > 0) tryFormat(env.allocator, "{s}:{s}", .{ hp.host, port }) catch hp.host else hp.host;
    defer if (host.ptr != hp.host.ptr) env.allocator.free(host);
    putString(env, obj, "host", host);
    putString(env, obj, "port", port);
    putString(env, obj, "pathname", parts.path);
    const search = if (parts.query.len > 0) tryFormat(env.allocator, "?{s}", .{parts.query}) catch parts.query else "";
    defer if (search.ptr != parts.query.ptr) env.allocator.free(search);
    putString(env, obj, "search", search);
    const hash = if (parts.fragment.len > 0) tryFormat(env.allocator, "#{s}", .{parts.fragment}) catch parts.fragment else "";
    defer if (hash.ptr != parts.fragment.ptr) env.allocator.free(hash);
    putString(env, obj, "hash", hash);
    const origin = if (std.ascii.eqlIgnoreCase(parts.scheme, "file")) "null" else tryFormat(env.allocator, "{s}://{s}", .{ parts.scheme, host }) catch parts.scheme;
    defer if (origin.ptr != parts.scheme.ptr) env.allocator.free(origin);
    putString(env, obj, "origin", origin);
    var username: []const u8 = "";
    var password: []const u8 = "";
    if (std.mem.lastIndexOfScalar(u8, parts.authority, '@')) |at| {
        const userinfo = parts.authority[0..at];
        if (std.mem.indexOfScalar(u8, userinfo, ':')) |colon| {
            username = userinfo[0..colon];
            password = userinfo[colon + 1 ..];
        } else username = userinfo;
    }
    putString(env, obj, "username", username);
    putString(env, obj, "password", password);
    obj.properties.put("@@scheme", .{ .string = owned(env, parts.scheme) }) catch {};
    obj.properties.put("@@authority", .{ .string = owned(env, parts.authority) }) catch {};
    obj.properties.put("@@path", .{ .string = owned(env, parts.path) }) catch {};
    obj.properties.put("@@fragment", .{ .string = owned(env, hash) }) catch {};

    const params_obj = newObject(env, "URLSearchParams") orelse return .{ .value = .{ .js_object = obj } };
    const pairs = makePairs(env) orelse return .{ .value = .{ .js_object = obj } };
    parseQueryInto(env, pairs, parts.query);
    params_obj.properties.put("@@pairs", .{ .array = pairs }) catch {};
    params_obj.properties.put("@@owner", .{ .js_object = obj }) catch {};
    obj.properties.put("searchParams", .{ .js_object = params_obj }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

fn tryFormat(allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) ![]u8 {
    return std.fmt.allocPrint(allocator, fmt, args);
}

pub fn URLToString(args: []Value, _: *Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    if (args[0].js_object.properties.get("href")) |href| return .{ .value = href };
    return .{ .value = .{ .void = {} } };
}

pub fn URLSearchParamsConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    const obj = newObject(env, "URLSearchParams") orelse return fail;
    const pairs = makePairs(env) orelse return fail;
    if (args.len > 0) {
        if (args[0] == .string) {
            parseQueryInto(env, pairs, args[0].string);
        } else if (pairsOf(args[0]) != null) {
            for (pairsOf(args[0]).?.elements.items) |pair| appendPair(env, pairs, pairKey(pair), pairValue(pair));
        }
    }
    obj.properties.put("@@pairs", .{ .array = pairs }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

pub fn URLSearchParamsGet(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[1] != .string) return .{ .value = .{ .null = {} } };
    const pairs = if (args[0] == .js_object) pairsOf(args[0]) else null;
    if (pairs) |list| for (list.elements.items) |pair| {
        if (std.mem.eql(u8, pairKey(pair), args[1].string)) return .{ .value = .{ .string = pairValue(pair) } };
    };
    _ = env;
    return .{ .value = .{ .null = {} } };
}

pub fn URLSearchParamsGetAll(args: []Value, env: *Environment) Types.BuiltinResult {
    const arr = newArray(env) orelse return .{ .value = .{ .void = {} } };
    if (args.len >= 2 and args[1] == .string) {
        const pairs = if (args[0] == .js_object) pairsOf(args[0]) else null;
        if (pairs) |list| for (list.elements.items) |pair| {
            if (std.mem.eql(u8, pairKey(pair), args[1].string)) arr.elements.append(env.allocator, .{ .string = pairValue(pair) }) catch {};
        };
    }
    return .{ .value = .{ .array = arr } };
}

pub fn URLSearchParamsHas(args: []Value, _: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[1] != .string) return .{ .value = .{ .boolean = false } };
    const pairs = if (args[0] == .js_object) pairsOf(args[0]) else null;
    if (pairs) |list| for (list.elements.items) |pair| {
        if (std.mem.eql(u8, pairKey(pair), args[1].string)) return .{ .value = .{ .boolean = true } };
    };
    return .{ .value = .{ .boolean = false } };
}

pub fn URLSearchParamsAppend(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 3 or args[0] != .js_object or args[1] != .string or args[2] != .string) return .{ .value = .{ .void = {} } };
    const pairs = pairsOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    appendPair(env, pairs, args[1].string, args[2].string);
    syncOwner(env, args[0]);
    return .{ .value = .{ .void = {} } };
}

pub fn URLSearchParamsSet(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 3 or args[0] != .js_object or args[1] != .string or args[2] != .string) return .{ .value = .{ .void = {} } };
    const pairs = pairsOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    var found = false;
    var i: usize = 0;
    while (i < pairs.elements.items.len) {
        const pair = pairs.elements.items[i];
        if (!std.mem.eql(u8, pairKey(pair), args[1].string)) { i += 1; continue; }
        if (!found) {
            if (pair == .array and pair.array.elements.items.len >= 2) pair.array.elements.items[1] = .{ .string = owned(env, args[2].string) };
            found = true;
            i += 1;
        } else {
            _ = pairs.elements.orderedRemove(i);
        }
    }
    if (!found) appendPair(env, pairs, args[1].string, args[2].string);
    syncOwner(env, args[0]);
    return .{ .value = .{ .void = {} } };
}

pub fn URLSearchParamsDelete(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .string) return .{ .value = .{ .void = {} } };
    const pairs = pairsOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    var i: usize = 0;
    while (i < pairs.elements.items.len) {
        if (std.mem.eql(u8, pairKey(pairs.elements.items[i]), args[1].string)) _ = pairs.elements.orderedRemove(i) else i += 1;
    }
    syncOwner(env, args[0]);
    return .{ .value = .{ .void = {} } };
}

pub fn URLSearchParamsToString(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .string = "" } };
    const pairs = pairsOf(args[0]) orelse return .{ .value = .{ .string = "" } };
    var out = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return .{ .value = .{ .string = "" } };
    defer out.deinit(env.allocator);
    var first = true;
    for (pairs.elements.items) |pair| {
        if (!first) out.append(env.allocator, '&') catch {};
        first = false;
        const key = percentEncode(env.allocator, pairKey(pair)) catch continue;
        defer env.allocator.free(key);
        const value = percentEncode(env.allocator, pairValue(pair)) catch continue;
        defer env.allocator.free(value);
        out.appendSlice(env.allocator, key) catch {};
        out.append(env.allocator, '=') catch {};
        out.appendSlice(env.allocator, value) catch {};
    }
    return .{ .value = .{ .string = owned(env, out.items) } };
}

pub fn URLSearchParamsForEach(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const callback = args[1];
    const pairs = pairsOf(args[0]) orelse return .{ .value = .{ .void = {} } };
    const callFunctionValue = @import("../evaluator.zig").callFunctionValue;
    for (pairs.elements.items) |pair| {
        var call_args = [_]Value{ .{ .string = pairValue(pair) }, .{ .string = pairKey(pair) }, args[0] };
        _ = callFunctionValue(callback, &call_args, env, .{ .void = {} }) catch return .{ .value = .{ .void = {} } };
    }
    return .{ .value = .{ .void = {} } };
}

pub const URL_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "toString", .func = URLToString },
    .{ .name = "toJSON", .func = URLToString },
};

pub const URL_OBJECT = Types.BuiltinObjectImpl{ .name = "URL", .methods = &URL_METHODS };

pub const URLSEARCHPARAMS_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "get", .func = URLSearchParamsGet },
    .{ .name = "getAll", .func = URLSearchParamsGetAll },
    .{ .name = "has", .func = URLSearchParamsHas },
    .{ .name = "append", .func = URLSearchParamsAppend },
    .{ .name = "set", .func = URLSearchParamsSet },
    .{ .name = "delete", .func = URLSearchParamsDelete },
    .{ .name = "toString", .func = URLSearchParamsToString },
    .{ .name = "forEach", .func = URLSearchParamsForEach },
};

pub const URLSEARCHPARAMS_OBJECT = Types.BuiltinObjectImpl{ .name = "URLSearchParams", .methods = &URLSEARCHPARAMS_METHODS };
