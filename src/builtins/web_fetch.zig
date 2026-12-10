const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const throwError = @import("error.zig").throwError;
const promiseMod = @import("promise/promise.zig");
const jsonMod = @import("json/parse.zig");
const typed = @import("typedarray.zig");
const blobMod = @import("web_blob.zig");
const Environment = @import("../evaluator.zig").Environment;

fn owned(env: *Types.Environment, text: []const u8) []const u8 {
    const copy = env.allocator.dupe(u8, text) catch return text;
    env.owned_strings.append(env.allocator, copy) catch {};
    return copy;
}

fn newObject(env: *Types.Environment, tag: []const u8) ?*Ast.ObjectValue {
    const obj = Ast.ObjectValue.init(env.allocator) catch return null;
    obj.prototype = env.getBuiltinPrototype(tag);
    obj.properties.put("@@type", .{ .string = tag }) catch {};
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return null;
    };
    return obj;
}

fn tagOf(value: Types.Value) ?[]const u8 {
    if (value != .js_object) return null;
    const tag = value.js_object.properties.get("@@type") orelse return null;
    return if (tag == .string) tag.string else null;
}

fn isTag(value: Types.Value, tag: []const u8) bool {
    const actual = tagOf(value) orelse return false;
    return std.mem.eql(u8, actual, tag);
}

fn errorValue(env: *Types.Environment, name: []const u8, message: []const u8) Types.Value {
    const obj = Ast.ObjectValue.init(env.allocator) catch return .{ .void = {} };
    env.objects.append(env.allocator, obj) catch {};
    obj.properties.put("name", .{ .string = name }) catch {};
    obj.properties.put("message", .{ .string = message }) catch {};
    return .{ .js_object = obj };
}

fn rejected(env: *Types.Environment, name: []const u8, message: []const u8) Types.BuiltinResult {
    return .{ .value = promiseMod.createRejected(env, errorValue(env, name, message)) };
}

fn resolved(env: *Types.Environment, value: Types.Value) Types.BuiltinResult {
    return .{ .value = promiseMod.createResolved(env, value) };
}

// ============================================================================
// Headers
// ============================================================================

fn headerPairs(value: Types.Value) ?*Ast.ArrayObject {
    if (!isTag(value, "Headers")) return null;
    const entries = value.js_object.properties.get("@@headerEntries") orelse return null;
    return if (entries == .array) entries.array else null;
}

fn headerNameEquals(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn findHeaderIndex(pairs: *Ast.ArrayObject, name: []const u8) ?usize {
    for (pairs.elements.items, 0..) |pair, i| {
        if (pair != .array or pair.array.elements.items.len < 2) continue;
        const key = pair.array.elements.items[0];
        if (key == .string and headerNameEquals(key.string, name)) return i;
    }
    return null;
}

fn headerValue(env: *Types.Environment, pairs: *Ast.ArrayObject, name: []const u8) ?[]const u8 {
    var out = std.ArrayList(u8).initCapacity(env.allocator, 16) catch return null;
    defer out.deinit(env.allocator);
    var found = false;
    for (pairs.elements.items) |pair| {
        if (pair != .array or pair.array.elements.items.len < 2) continue;
        const key = pair.array.elements.items[0];
        const value = pair.array.elements.items[1];
        if (key != .string or !headerNameEquals(key.string, name)) continue;
        if (value != .string) continue;
        if (found) out.appendSlice(env.allocator, ", ") catch {};
        out.appendSlice(env.allocator, value.string) catch {};
        found = true;
    }
    if (!found) return null;
    return owned(env, out.items);
}

fn appendHeaderPair(env: *Types.Environment, pairs: *Ast.ArrayObject, name: []const u8, value: []const u8) void {
    const pair = Ast.ArrayObject.init(env.allocator) catch return;
    env.arrays.append(env.allocator, pair) catch {
        pair.deinit();
        return;
    };
    const lower = env.allocator.alloc(u8, name.len) catch return;
    for (name, 0..) |c, i| lower[i] = std.ascii.toLower(c);
    env.owned_strings.append(env.allocator, lower) catch {};
    pair.elements.append(env.allocator, .{ .string = lower }) catch {};
    pair.elements.append(env.allocator, .{ .string = owned(env, value) }) catch {};
    pairs.elements.append(env.allocator, .{ .array = pair }) catch {};
}

fn headerPairLess(_: void, a: Types.Value, b: Types.Value) bool {
    const a_name: []const u8 = if (a == .array and a.array.elements.items.len > 0 and a.array.elements.items[0] == .string) a.array.elements.items[0].string else "";
    const b_name: []const u8 = if (b == .array and b.array.elements.items.len > 0 and b.array.elements.items[0] == .string) b.array.elements.items[0].string else "";
    return std.mem.lessThan(u8, a_name, b_name);
}

fn sortHeaderPairs(pairs: *Ast.ArrayObject) void {
    std.mem.sort(Types.Value, pairs.elements.items, {}, headerPairLess);
}

fn headersAddInit(env: *Types.Environment, pairs: *Ast.ArrayObject, init: Types.Value) void {
    if (isTag(init, "Headers")) {
        if (headerPairs(init)) |source| {
            for (source.elements.items) |pair| {
                if (pair != .array or pair.array.elements.items.len < 2) continue;
                const k = pair.array.elements.items[0];
                const v = pair.array.elements.items[1];
                if (k == .string and v == .string) appendHeaderPair(env, pairs, k.string, v.string);
            }
        }
        return;
    }
    if (init == .array) {
        for (init.array.elements.items) |pair| {
            if (pair != .array or pair.array.elements.items.len < 2) continue;
            const k = pair.array.elements.items[0];
            const v = pair.array.elements.items[1];
            if (k == .string and v == .string) appendHeaderPair(env, pairs, k.string, v.string);
        }
        return;
    }
    if (init == .js_object) {
        var it = init.js_object.properties.iterator();
        while (it.next()) |entry| {
            if (std.mem.startsWith(u8, entry.key_ptr.*, "@@")) continue;
            if (entry.value_ptr.* == .string) appendHeaderPair(env, pairs, entry.key_ptr.*, entry.value_ptr.string);
        }
    }
}

pub fn HeadersConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const obj = newObject(env, "Headers") orelse return .{ .value = .{ .void = {} } };
    const pairs = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .js_object = obj } };
    env.arrays.append(env.allocator, pairs) catch {};
    obj.properties.put("@@headerEntries", .{ .array = pairs }) catch {};
    if (args.len > 0) headersAddInit(env, pairs, args[0]);
    return .{ .value = .{ .js_object = obj } };
}

pub fn HeadersGet(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[1] != .string) return .{ .value = .{ .void = {} } };
    const pairs = headerPairs(args[0]) orelse return .{ .value = .{ .void = {} } };
    if (headerValue(env, pairs, args[1].string)) |v| return .{ .value = .{ .string = v } };
    return .{ .value = .{ .null = {} } };
}

pub fn HeadersHas(args: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[1] != .string) return .{ .value = .{ .boolean = false } };
    const pairs = headerPairs(args[0]) orelse return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = findHeaderIndex(pairs, args[1].string) != null } };
}

pub fn HeadersAppend(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 3 or args[1] != .string or args[2] != .string) return .{ .value = .{ .void = {} } };
    const pairs = headerPairs(args[0]) orelse return .{ .value = .{ .void = {} } };
    appendHeaderPair(env, pairs, args[1].string, args[2].string);
    return .{ .value = .{ .void = {} } };
}

pub fn HeadersSet(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 3 or args[1] != .string or args[2] != .string) return .{ .value = .{ .void = {} } };
    const pairs = headerPairs(args[0]) orelse return .{ .value = .{ .void = {} } };
    var i: usize = 0;
    while (i < pairs.elements.items.len) {
        const pair = pairs.elements.items[i];
        var remove = false;
        if (pair == .array and pair.array.elements.items.len >= 1) {
            const key = pair.array.elements.items[0];
            if (key == .string and headerNameEquals(key.string, args[1].string)) remove = true;
        }
        if (remove) {
            _ = pairs.elements.orderedRemove(i);
        } else {
            i += 1;
        }
    }
    appendHeaderPair(env, pairs, args[1].string, args[2].string);
    return .{ .value = .{ .void = {} } };
}

pub fn HeadersDelete(args: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[1] != .string) return .{ .value = .{ .void = {} } };
    const pairs = headerPairs(args[0]) orelse return .{ .value = .{ .void = {} } };
    var i: usize = 0;
    while (i < pairs.elements.items.len) {
        const pair = pairs.elements.items[i];
        var remove = false;
        if (pair == .array and pair.array.elements.items.len >= 1) {
            const key = pair.array.elements.items[0];
            if (key == .string and headerNameEquals(key.string, args[1].string)) remove = true;
        }
        if (remove) {
            _ = pairs.elements.orderedRemove(i);
        } else {
            i += 1;
        }
    }
    return .{ .value = .{ .void = {} } };
}

fn headersIterator(args: []Types.Value, env: *Types.Environment, mode: enum { entries, keys, values }) Types.BuiltinResult {
    const pairs = headerPairs(args[0]) orelse return .{ .value = .{ .void = {} } };
    sortHeaderPairs(pairs);
    const out = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, out) catch {};
    for (pairs.elements.items) |pair| {
        if (pair != .array or pair.array.elements.items.len < 2) continue;
        switch (mode) {
            .entries => out.elements.append(env.allocator, pair) catch {},
            .keys => out.elements.append(env.allocator, pair.array.elements.items[0]) catch {},
            .values => out.elements.append(env.allocator, pair.array.elements.items[1]) catch {},
        }
    }
    // `out` already holds the desired items for each mode; a values iterator
    // yields them directly (an entries iterator would yield [index, item]).
    const iter = Ast.ArrayIterator.initValues(env.allocator, out) catch return .{ .value = .{ .void = {} } };
    env.iterators.append(env.allocator, iter) catch {};
    return .{ .value = .{ .iterator = iter } };
}

pub fn HeadersEntries(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return headersIterator(args, env, .entries);
}

pub fn HeadersKeys(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return headersIterator(args, env, .keys);
}

pub fn HeadersValues(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return headersIterator(args, env, .values);
}

pub fn HeadersForEach(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const pairs = headerPairs(args[0]) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2 or !isCallableValue(args[1])) return .{ .value = .{ .void = {} } };
    sortHeaderPairs(pairs);
    const callback = args[1];
    for (pairs.elements.items) |pair| {
        if (pair != .array or pair.array.elements.items.len < 2) continue;
        var cb_args = [_]Types.Value{
            pair.array.elements.items[1],
            pair.array.elements.items[0],
            args[0],
        };
        _ = @import("../evaluator.zig").callFunctionValue(callback, &cb_args, env, .{ .void = {} }) catch return .{ .value = .{ .void = {} } };
    }
    return .{ .value = .{ .void = {} } };
}

fn isCallableValue(value: Types.Value) bool {
    return switch (value) {
        .function, .closure, .generator => true,
        .js_object => |obj| obj.properties.get("@@callable") != null or
            obj.properties.get("@@class") != null or
            @import("object/prototype.zig").isObjectPrototypeMethodStub(value) != null,
        else => false,
    };
}

// ============================================================================
// Request / Response
// ============================================================================

fn bodyBytes(env: *Types.Environment, value: Types.Value) ?[]const u8 {
    switch (value) {
        .string => |s| return s,
        .js_object => {
            if (typed.isArrayBuffer(value)) return typed.bufferBytes(value);
            if (typed.isManaged(value)) return typed.rawBytes(value);
            if (isTag(value, "Blob") or isTag(value, "File")) {
                const arr = value.js_object.properties.get("@@bytes") orelse return null;
                if (arr != .array) return null;
                var out = std.ArrayList(u8).initCapacity(env.allocator, arr.array.elements.items.len) catch return null;
                for (arr.array.elements.items) |item| {
                    const n: i64 = switch (item) {
                        .integer => |i| i,
                        .float => |f| @intFromFloat(f),
                        else => 0,
                    };
                    out.append(env.allocator, @intCast(n & 0xff)) catch {};
                }
                const slice = out.toOwnedSlice(env.allocator) catch return null;
                env.owned_strings.append(env.allocator, slice) catch {};
                return slice;
            }
            return null;
        },
        else => return null,
    }
}

fn property(value: Types.Value, key: []const u8) ?Types.Value {
    if (value != .js_object) return null;
    var cur: ?*Ast.ObjectValue = value.js_object;
    while (cur) |o| {
        if (o.properties.get(key)) |v| return v;
        cur = o.prototype;
    }
    return null;
}

fn stringProperty(value: Types.Value, key: []const u8) ?[]const u8 {
    const v = property(value, key) orelse return null;
    return if (v == .string) v.string else null;
}

fn boolProperty(value: Types.Value, key: []const u8) bool {
    const v = property(value, key) orelse return false;
    return v == .boolean and v.boolean;
}

fn integerProperty(value: Types.Value, key: []const u8) i64 {
    const v = property(value, key) orelse return 0;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => 0,
    };
}

fn makeResponse(
    env: *Types.Environment,
    status: i64,
    status_text: []const u8,
    headers: Types.Value,
    body: []const u8,
    url: []const u8,
    redirected: bool,
) ?*Ast.ObjectValue {
    const obj = newObject(env, "Response") orelse return null;
    obj.properties.put("status", .{ .integer = status }) catch {};
    obj.properties.put("statusText", .{ .string = owned(env, status_text) }) catch {};
    obj.properties.put("ok", .{ .boolean = status >= 200 and status <= 299 }) catch {};
    obj.properties.put("headers", headers) catch {};
    obj.properties.put("body", .{ .string = body }) catch {};
    obj.properties.put("bodyUsed", .{ .boolean = false }) catch {};
    obj.properties.put("url", .{ .string = owned(env, url) }) catch {};
    obj.properties.put("redirected", .{ .boolean = redirected }) catch {};
    obj.properties.put("type", .{ .string = "basic" }) catch {};
    return obj;
}

fn emptyHeaders(env: *Types.Environment) Types.Value {
    const result = HeadersConstructor(&[_]Types.Value{}, env);
    return switch (result) {
        .value => |v| v,
        .void => .{ .void = {} },
    };
}

pub fn ResponseConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const body: []const u8 = if (args.len > 0) bodyBytes(env, args[0]) orelse "" else "";
    var status: i64 = 200;
    var status_text: []const u8 = "";
    var headers: Types.Value = emptyHeaders(env);
    if (args.len > 1 and args[1] == .js_object) {
        const init = args[1];
        if (property(init, "status")) |s| {
            status = switch (s) {
                .integer => |i| i,
                .float => |f| @intFromFloat(f),
                else => status,
            };
        }
        if (stringProperty(init, "statusText")) |text| status_text = text;
        if (property(init, "headers")) |h| {
            var h_arg = [_]Types.Value{h};
            const hc = HeadersConstructor(&h_arg, env);
            if (hc == .value) headers = hc.value;
        }
    }
    const obj = makeResponse(env, status, status_text, headers, body, "", false) orelse
        return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

fn bodyAlreadyUsed(args: []Types.Value) bool {
    return args.len > 0 and isTag(args[0], "Response") and boolProperty(args[0], "bodyUsed");
}

fn consumeBody(args: []Types.Value, _: *Types.Environment) ?[]const u8 {
    if (args.len == 0 or !isTag(args[0], "Response")) return null;
    if (boolProperty(args[0], "bodyUsed")) return null;
    args[0].js_object.properties.put("bodyUsed", .{ .boolean = true }) catch {};
    return stringProperty(args[0], "body") orelse "";
}

pub fn ResponseText(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (bodyAlreadyUsed(args)) return rejected(env, "TypeError", "Body is unusable");
    const body = consumeBody(args, env) orelse return .{ .value = .{ .void = {} } };
    return resolved(env, .{ .string = body });
}

pub fn ResponseJson(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (bodyAlreadyUsed(args)) return rejected(env, "TypeError", "Body is unusable");
    const body = consumeBody(args, env) orelse return .{ .value = .{ .void = {} } };
    env.throw_hit = false;
    const parsed = jsonMod.Parse(&[_]Types.Value{.{ .string = body }}, env);
    if (env.throw_hit) {
        const reason = env.throw_value;
        env.throw_hit = false;
        return .{ .value = promiseMod.createRejected(env, reason) };
    }
    return switch (parsed) {
        .value => |v| resolved(env, v),
        .void => .{ .value = .{ .void = {} } },
    };
}

fn bodyToBuffer(env: *Types.Environment, body: []const u8) ?Types.Value {
    var length_arg = [_]Types.Value{.{ .integer = @intCast(body.len) }};
    const buffer = typed.ArrayBufferConstructor(&length_arg, env);
    const value: Types.Value = switch (buffer) {
        .value => |v| v,
        .void => return null,
    };
    const dest = @constCast(typed.bufferBytes(value) orelse return null);
    @memcpy(dest[0..body.len], body);
    return value;
}

pub fn ResponseArrayBuffer(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (bodyAlreadyUsed(args)) return rejected(env, "TypeError", "Body is unusable");
    const body = consumeBody(args, env) orelse return .{ .value = .{ .void = {} } };
    const buffer = bodyToBuffer(env, body) orelse return .{ .value = .{ .void = {} } };
    return resolved(env, buffer);
}

pub fn ResponseBytes(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (bodyAlreadyUsed(args)) return rejected(env, "TypeError", "Body is unusable");
    const body = consumeBody(args, env) orelse return .{ .value = .{ .void = {} } };
    const buffer = bodyToBuffer(env, body) orelse return .{ .value = .{ .void = {} } };
    const view = typed.getMember(buffer, "buffer");
    _ = view;
    var ab_arg = [_]Types.Value{buffer};
    const view_res = typed.Uint8ArrayConstructor(&ab_arg, env);
    return switch (view_res) {
        .value => |v| resolved(env, v),
        .void => .{ .value = .{ .void = {} } },
    };
}

pub fn ResponseBlob(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (bodyAlreadyUsed(args)) return rejected(env, "TypeError", "Body is unusable");
    const body = consumeBody(args, env) orelse return .{ .value = .{ .void = {} } };
    const parts = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, parts) catch {};
    parts.elements.append(env.allocator, .{ .string = body }) catch {};
    var blob_args = [_]Types.Value{.{ .array = parts }};
    const blob = blobMod.BlobConstructor(&blob_args, env);
    switch (blob) {
        .value => |v| {
            if (v == .js_object) {
                if (property(args[0], "headers")) |headers| {
                    if (headerPairs(headers)) |pairs| {
                        if (headerValue(env, pairs, "content-type")) |content_type| {
                            v.js_object.properties.put("type", .{ .string = content_type }) catch {};
                        }
                    }
                }
            }
            return resolved(env, v);
        },
        .void => return .{ .value = .{ .void = {} } },
    }
}

pub fn ResponseClone(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or !isTag(args[0], "Response")) return .{ .value = .{ .void = {} } };
    if (boolProperty(args[0], "bodyUsed")) {
        _ = throwError(env, "TypeError", .{ .string = "Body is unusable" });
        return .{ .value = .{ .void = {} } };
    }
    const headers = property(args[0], "headers") orelse emptyHeaders(env);
    const obj = makeResponse(
        env,
        integerProperty(args[0], "status"),
        stringProperty(args[0], "statusText") orelse "",
        headers,
        stringProperty(args[0], "body") orelse "",
        stringProperty(args[0], "url") orelse "",
        boolProperty(args[0], "redirected"),
    ) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn RequestConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    var url: []const u8 = "";
    var method: []const u8 = "GET";
    var headers: Types.Value = emptyHeaders(env);
    var body: []const u8 = "";
    var signal: Types.Value = .{ .void = {} };

    if (args.len > 0) {
        if (args[0] == .string) {
            url = args[0].string;
        } else if (isTag(args[0], "Request")) {
            url = stringProperty(args[0], "url") orelse "";
            method = stringProperty(args[0], "method") orelse "GET";
            headers = property(args[0], "headers") orelse headers;
            body = stringProperty(args[0], "body") orelse "";
            signal = property(args[0], "signal") orelse signal;
        } else if (isTag(args[0], "URL")) {
            url = stringProperty(args[0], "href") orelse "";
        }
    }
    if (args.len > 1 and args[1] == .js_object) {
        const init = args[1];
        if (stringProperty(init, "method")) |m| method = m;
        if (property(init, "headers")) |h| {
            var h_arg = [_]Types.Value{h};
            const hc = HeadersConstructor(&h_arg, env);
            if (hc == .value) headers = hc.value;
        }
        if (property(init, "body")) |b| body = bodyBytes(env, b) orelse body;
        if (property(init, "signal")) |sig| signal = sig;
    }
    const obj = newObject(env, "Request") orelse return .{ .value = .{ .void = {} } };
    obj.properties.put("url", .{ .string = owned(env, url) }) catch {};
    const upper_method = std.ascii.allocUpperString(env.allocator, method) catch method;
    if (upper_method.ptr != method.ptr) env.owned_strings.append(env.allocator, upper_method) catch {};
    obj.properties.put("method", .{ .string = upper_method }) catch {};
    obj.properties.put("headers", headers) catch {};
    obj.properties.put("body", .{ .string = body }) catch {};
    obj.properties.put("signal", signal) catch {};
    return .{ .value = .{ .js_object = obj } };
}

pub fn RequestClone(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    var clone_arg = [_]Types.Value{args[0]};
    return RequestConstructor(&clone_arg, env);
}

// ============================================================================
// fetch
// ============================================================================

fn methodFromString(name: []const u8) ?std.http.Method {
    if (std.ascii.eqlIgnoreCase(name, "GET")) return .GET;
    if (std.ascii.eqlIgnoreCase(name, "HEAD")) return .HEAD;
    if (std.ascii.eqlIgnoreCase(name, "POST")) return .POST;
    if (std.ascii.eqlIgnoreCase(name, "PUT")) return .PUT;
    if (std.ascii.eqlIgnoreCase(name, "DELETE")) return .DELETE;
    if (std.ascii.eqlIgnoreCase(name, "OPTIONS")) return .OPTIONS;
    if (std.ascii.eqlIgnoreCase(name, "PATCH")) return .PATCH;
    return null;
}

fn headersFromHead(env: *Types.Environment, head_bytes: []const u8) Types.Value {
    const created = HeadersConstructor(&[_]Types.Value{}, env);
    const headers: Types.Value = switch (created) {
        .value => |v| v,
        .void => return .{ .void = {} },
    };
    const pairs = headerPairs(headers) orelse return headers;
    var lines = std.mem.splitSequence(u8, head_bytes, "\r\n");
    _ = lines.next(); // status line
    while (lines.next()) |line| {
        if (line.len == 0) break;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (name.len == 0 or name[0] == ':') continue;
        appendHeaderPair(env, pairs, name, value);
    }
    return headers;
}

fn abortReason(env: *Types.Environment, signal: Types.Value) ?Types.Value {
    if (!isTag(signal, "AbortSignal")) return null;
    if (!boolProperty(signal, "aborted")) return null;
    if (property(signal, "reason")) |reason| {
        // Only trust a real error-like reason; the default abort reason must
        // expose `name` so callers can observe AbortError.
        if (reason == .js_object) {
            if (property(reason, "name")) |name| {
                if (name == .string and name.string.len > 0) return reason;
            }
        } else if (reason == .string) {
            return reason;
        }
    }
    return errorValue(env, "AbortError", "This operation was aborted");
}

pub fn Fetch(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const io = env.io orelse return rejected(env, "TypeError", "fetch requires an event loop with I/O");

    var url: []const u8 = "";
    var method_text: []const u8 = "GET";
    var headers: Types.Value = emptyHeaders(env);
    var body: []const u8 = "";
    var signal: Types.Value = .{ .void = {} };
    var redirect: []const u8 = "follow";

    if (args.len > 0) {
        const input = args[0];
        if (input == .string) {
            url = input.string;
        } else if (isTag(input, "Request")) {
            url = stringProperty(input, "url") orelse "";
            method_text = stringProperty(input, "method") orelse "GET";
            headers = property(input, "headers") orelse headers;
            body = stringProperty(input, "body") orelse "";
            signal = property(input, "signal") orelse signal;
        } else if (isTag(input, "URL")) {
            url = stringProperty(input, "href") orelse "";
        } else {
            return rejected(env, "TypeError", "fetch input must be a string, URL or Request");
        }
    }
    if (args.len > 1 and args[1] == .js_object) {
        const init = args[1];
        if (stringProperty(init, "method")) |m| method_text = m;
        if (property(init, "headers")) |h| {
            var h_arg = [_]Types.Value{h};
            const hc = HeadersConstructor(&h_arg, env);
            if (hc == .value) headers = hc.value;
        }
        if (property(init, "body")) |b| body = bodyBytes(env, b) orelse "";
        if (property(init, "signal")) |sig| signal = sig;
        if (stringProperty(init, "redirect")) |r| redirect = r;
    }

    if (!std.mem.startsWith(u8, url, "http://") and !std.mem.startsWith(u8, url, "https://")) {
        return rejected(env, "TypeError", "fetch only supports http: and https: URLs");
    }
    const method = methodFromString(method_text) orelse
        return rejected(env, "TypeError", "Invalid HTTP method");
    if (body.len > 0 and (method == .GET or method == .HEAD)) {
        return rejected(env, "TypeError", "Request with GET/HEAD method cannot have body");
    }
    if (abortReason(env, signal)) |reason| {
        return .{ .value = promiseMod.createRejected(env, reason) };
    }

    var header_list = std.ArrayList(std.http.Header).initCapacity(env.allocator, 8) catch
        return rejected(env, "TypeError", "out of memory");
    defer header_list.deinit(env.allocator);
    if (headerPairs(headers)) |pairs| {
        for (pairs.elements.items) |pair| {
            if (pair != .array or pair.array.elements.items.len < 2) continue;
            const k = pair.array.elements.items[0];
            const v = pair.array.elements.items[1];
            if (k == .string and v == .string) {
                header_list.append(env.allocator, .{ .name = k.string, .value = v.string }) catch {};
            }
        }
    }

    var client: std.http.Client = .{ .allocator = env.allocator, .io = io };
    defer client.connection_pool.deinit(io);

    const uri = std.Uri.parse(url) catch
        return rejected(env, "TypeError", "Invalid URL");
    const redirect_behavior: std.http.Client.Request.RedirectBehavior = if (std.mem.eql(u8, redirect, "manual"))
        .unhandled
    else if (std.mem.eql(u8, redirect, "error"))
        .not_allowed
    else
        .init(20);

    var req = client.request(method, uri, .{
        .redirect_behavior = redirect_behavior,
        .extra_headers = header_list.items,
    }) catch |err| return rejected(env, "TypeError", @errorName(err));
    defer req.deinit();

    if (body.len > 0) {
        req.transfer_encoding = .{ .content_length = body.len };
        var bw = req.sendBodyUnflushed(&.{}) catch |err| return rejected(env, "TypeError", @errorName(err));
        bw.writer.writeAll(body) catch |err| return rejected(env, "TypeError", @errorName(err));
        bw.end() catch |err| return rejected(env, "TypeError", @errorName(err));
        req.connection.?.flush() catch |err| return rejected(env, "TypeError", @errorName(err));
    } else {
        req.sendBodiless() catch |err| return rejected(env, "TypeError", @errorName(err));
    }

    const redirect_buffer = env.allocator.alloc(u8, 16 * 1024) catch
        return rejected(env, "TypeError", "out of memory");
    defer env.allocator.free(redirect_buffer);
    var response = req.receiveHead(redirect_buffer) catch |err| return rejected(env, "TypeError", @errorName(err));

    const status: i64 = @intCast(@intFromEnum(response.head.status));
    const reason = if (response.head.reason.len > 0)
        owned(env, response.head.reason)
    else
        owned(env, response.head.status.phrase() orelse "");
    const response_headers = headersFromHead(env, response.head.bytes);

    var url_writer: std.Io.Writer.Allocating = .init(env.allocator);
    defer url_writer.deinit();
    req.uri.format(&url_writer.writer) catch {};
    const final_url = owned(env, url_writer.written());
    const redirected = !std.mem.eql(u8, final_url, url);

    var transfer_buffer: [64]u8 = undefined;
    var decompress: std.http.Decompress = undefined;
    const decompress_buffer = switch (response.head.content_encoding) {
        .identity => env.allocator.alloc(u8, 0) catch return rejected(env, "TypeError", "out of memory"),
        .zstd => env.allocator.alloc(u8, std.compress.zstd.default_window_len) catch return rejected(env, "TypeError", "out of memory"),
        .gzip, .deflate => env.allocator.alloc(u8, std.compress.flate.max_window_len) catch return rejected(env, "TypeError", "out of memory"),
        .compress => return rejected(env, "TypeError", "Unsupported compression"),
    };
    defer env.allocator.free(decompress_buffer);
    const reader = response.readerDecompressing(&transfer_buffer, &decompress, decompress_buffer);
    const body_bytes = reader.allocRemaining(env.allocator, std.Io.Limit.limited(32 * 1024 * 1024)) catch |err|
        return rejected(env, "TypeError", @errorName(err));
    env.owned_strings.append(env.allocator, body_bytes) catch {};

    const response_obj = makeResponse(env, status, reason, response_headers, body_bytes, final_url, redirected) orelse
        return rejected(env, "TypeError", "out of memory");
    return resolved(env, .{ .js_object = response_obj });
}

const HEADERS_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = HeadersConstructor },
    .{ .name = "get", .func = HeadersGet },
    .{ .name = "has", .func = HeadersHas },
    .{ .name = "append", .func = HeadersAppend },
    .{ .name = "set", .func = HeadersSet },
    .{ .name = "delete", .func = HeadersDelete },
    .{ .name = "entries", .func = HeadersEntries },
    .{ .name = "keys", .func = HeadersKeys },
    .{ .name = "values", .func = HeadersValues },
    .{ .name = "forEach", .func = HeadersForEach },
    .{ .name = "@@iterator", .func = HeadersEntries },
};

pub const HEADERS_OBJECT = Types.BuiltinObjectImpl{
    .name = "Headers",
    .methods = &HEADERS_METHODS,
};

const REQUEST_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = RequestConstructor },
    .{ .name = "clone", .func = RequestClone },
};

pub const REQUEST_OBJECT = Types.BuiltinObjectImpl{
    .name = "Request",
    .methods = &REQUEST_METHODS,
};

const RESPONSE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = ResponseConstructor },
    .{ .name = "text", .func = ResponseText },
    .{ .name = "json", .func = ResponseJson },
    .{ .name = "arrayBuffer", .func = ResponseArrayBuffer },
    .{ .name = "bytes", .func = ResponseBytes },
    .{ .name = "blob", .func = ResponseBlob },
    .{ .name = "clone", .func = ResponseClone },
};

pub const RESPONSE_OBJECT = Types.BuiltinObjectImpl{
    .name = "Response",
    .methods = &RESPONSE_METHODS,
};
