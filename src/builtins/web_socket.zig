//! Global `WebSocket` client (undici-style) over a raw TCP thread.
//!
//! Connection, handshake, frame reading and pong replies run on a
//! dedicated thread; parsed events (open/message/close/error) are
//! queued and delivered on the main thread through the root poll
//! registry, while `send()` writes masked frames from the main
//! thread under a mutex. Only `ws://` is supported; `wss://`
//! connects fail with an error event (documented deviation).

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = Types.Environment;
const Value = Types.Value;
const evaluator = @import("../evaluator.zig");
const events = @import("events.zig");
const errorMod = @import("error.zig");
const throwError = errorMod.throwError;
const typed = @import("typedarray.zig");
const blobMod = @import("web_blob.zig");

const c_allocator = std.heap.c_allocator;

const WsEvent = union(enum) {
    open,
    message_text: []u8,
    message_binary: []u8,
    close: struct { code: u16, reason: []u8, was_clean: bool },
    err: []u8,
};

const WsState = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    write_mutex: std.Io.Mutex = .init,
    queue: std.ArrayList(WsEvent) = .empty,
    closed_by_peer_or_error: bool = false,
    delivered_close: bool = false,
    writer: ?*std.Io.Writer = null,
    stream: ?std.Io.net.Stream = null,
    protocol: []u8 = &.{},
    closing: bool = false,
    stream_closed: bool = false,
    ws_obj: ?*Ast.ObjectValue = null,

    fn isActive(ptr: *anyopaque) bool {
        const state: *WsState = @ptrCast(@alignCast(ptr));
        return !state.delivered_close;
    }

    fn closeState(ptr: *anyopaque) void {
        const state: *WsState = @ptrCast(@alignCast(ptr));
        state.mutex.lockUncancelable(state.io);
        state.closing = true;
        if (!state.stream_closed) {
            if (state.stream) |stream| {
                stream.shutdown(state.io, .both) catch {};
                state.stream_closed = true;
            }
        }
        state.mutex.unlock(state.io);
    }
};

fn fillRandom(buf: []u8) void {
    var filled: usize = 0;
    while (filled < buf.len) {
        const rc = std.c.getrandom(buf[filled..].ptr, buf.len - filled, 0);
        if (rc <= 0) break;
        filled += @intCast(rc);
    }
    if (filled < buf.len) {
        const seed: u64 = @intFromPtr(buf.ptr) ^ (@as(u64, @intCast(filled)) * 0x9E3779B97F4A7C15);
        var x = seed ^ @intFromPtr(buf.ptr) ^ @as(u64, @intCast(filled));
        for (buf[filled..]) |*b| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            b.* = @truncate(x);
        }
    }
}

fn sameCallable(a: Value, b: Value) bool {
    if (a == .js_object and b == .js_object) return a.js_object == b.js_object;
    if (a == .closure and b == .closure) return a.closure.env == b.closure.env and a.closure.func_node == b.closure.func_node;
    if (a == .function and b == .function) return a.function == b.function;
    return false;
}

fn dupC(bytes: []const u8) []u8 {
    return c_allocator.dupe(u8, bytes) catch &.{};
}

fn queueEvent(state: *WsState, ev: WsEvent) void {
    state.mutex.lockUncancelable(state.io);
    state.queue.append(c_allocator, ev) catch {};
    state.mutex.unlock(state.io);
}

const FrameReader = struct {
    reader: *std.Io.Reader,
    pending: []u8 = &.{},
    pos: usize = 0,

    fn readExact(self: *FrameReader, buf: []u8) !void {
        var filled: usize = 0;
        if (self.pos < self.pending.len) {
            const n = @min(buf.len, self.pending.len - self.pos);
            @memcpy(buf[0..n], self.pending[self.pos..][0..n]);
            self.pos += n;
            filled += n;
        }
        if (filled < buf.len) {
            try self.reader.readSliceAll(buf[filled..]);
        }
    }

    fn readAlloc(self: *FrameReader, allocator: std.mem.Allocator, n: usize) ![]u8 {
        const buf = try allocator.alloc(u8, n);
        errdefer allocator.free(buf);
        try self.readExact(buf);
        return buf;
    }
};

fn writeFrame(state: *WsState, opcode: u8, payload: []const u8) bool {
    const writer = state.writer orelse return false;
    state.write_mutex.lockUncancelable(state.io);
    defer state.write_mutex.unlock(state.io);
    var frame = std.ArrayList(u8).empty;
    defer frame.deinit(c_allocator);
    frame.append(c_allocator, 0x80 | opcode) catch return false;
    var mask: [4]u8 = undefined;
    fillRandom(&mask);
    const len = payload.len;
    if (len < 126) {
        frame.append(c_allocator, @intCast(len | 0x80)) catch return false;
    } else if (len < 65536) {
        frame.append(c_allocator, 126 | 0x80) catch return false;
        frame.appendSlice(c_allocator, &std.mem.toBytes(@as(u16, @intCast(len)))) catch return false;
    } else {
        frame.append(c_allocator, 127 | 0x80) catch return false;
        frame.appendSlice(c_allocator, &std.mem.toBytes(@as(u64, @intCast(len)))) catch return false;
    }
    frame.appendSlice(c_allocator, &mask) catch return false;
    for (payload, 0..) |b, i| {
        frame.append(c_allocator, b ^ mask[i % 4]) catch return false;
    }
    writer.writeAll(frame.items) catch return false;
    writer.flush() catch return false;
    return true;
}

fn threadMain(state: *WsState, url: []u8) void {
    const io = state.io;
    // Parse ws://host[:port][/path]
    const addr = blk: {
        const rest = url[5..]; // strip ws://
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        const authority = rest[0..slash];
        var host_part = authority;
        var port: u16 = 80;
        if (std.mem.lastIndexOfScalar(u8, authority, ':')) |colon| {
            if (std.fmt.parseInt(u16, authority[colon + 1 ..], 10)) |p| {
                host_part = authority[0..colon];
                port = p;
            } else |_| {}
        }
        const host_str = if (std.mem.eql(u8, host_part, "localhost")) "127.0.0.1" else host_part;
        break :blk std.Io.net.IpAddress.parse(host_str, port) catch {
            queueEvent(state, .{ .err = dupC("Invalid host") });
            queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
            return;
        };
    };
    var stream = addr.connect(io, .{ .mode = .stream }) catch {
        queueEvent(state, .{ .err = dupC("connection failed") });
        queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
        return;
    };
    state.stream = stream;
    var inbuf: [8192]u8 = undefined;
    var outbuf: [4096]u8 = undefined;
    var reader = stream.reader(io, &inbuf);
    var writer = stream.writer(io, &outbuf);
    state.writer = &writer.interface;

    // Handshake.
    var key_bytes: [16]u8 = undefined;
    fillRandom(&key_bytes);
    var key_b64_buf: [32]u8 = undefined;
    const key_b64 = std.base64.standard.Encoder.encode(&key_b64_buf, &key_bytes);
    const path_start = std.mem.indexOfScalar(u8, url[5..], '/') orelse url.len - 5;
    const path = url[5 + path_start ..];
    const host_header = blk: {
        const rest = url[5..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        break :blk rest[0..slash];
    };
    const req = std.fmt.allocPrint(c_allocator, "GET {s} HTTP/1.1\r\nHost: {s}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: 13\r\n\r\n", .{ if (path.len == 0) "/" else path, host_header, key_b64 }) catch {
        queueEvent(state, .{ .err = dupC("out of memory") });
        queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
        return;
    };
    defer c_allocator.free(req);
    writer.interface.writeAll(req) catch {
        queueEvent(state, .{ .err = dupC("handshake write failed") });
        queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
        return;
    };
    writer.interface.flush() catch {};
    // Read response head.
    var head = std.ArrayList(u8).empty;
    defer head.deinit(c_allocator);
    var handshake_ok = false;
    blk: {
        while (true) {
            const b = reader.interface.takeByte() catch break;
            head.append(c_allocator, b) catch break;
            if (head.items.len >= 4 and std.mem.endsWith(u8, head.items, "\r\n\r\n")) break;
            if (head.items.len > 32768) break;
        }
        if (!std.mem.startsWith(u8, head.items, "HTTP/1.1 101")) break :blk;
        // Validate Sec-WebSocket-Accept.
        var expected_buf: [28]u8 = undefined;
        {
            var sha = std.crypto.hash.Sha1.init(.{});
            sha.update(key_b64);
            sha.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
            var digest: [20]u8 = undefined;
            sha.final(&digest);
            const expect = std.base64.standard.Encoder.encode(&expected_buf, &digest);
            const needle = std.fmt.allocPrint(c_allocator, "Sec-WebSocket-Accept: {s}", .{expect}) catch break :blk;
            defer c_allocator.free(needle);
            if (std.mem.indexOf(u8, head.items, needle) == null and
                std.mem.indexOf(u8, head.items, "sec-websocket-accept:") == null) break :blk;
        }
        // Capture subprotocol if present.
        if (std.mem.indexOf(u8, head.items, "Sec-WebSocket-Protocol:")) |idx| {
            const line_end = std.mem.indexOfScalarPos(u8, head.items, idx, '\n') orelse head.items.len;
            const val = std.mem.trim(u8, head.items[idx + 25 .. line_end], " \t\r");
            state.protocol = dupC(val);
        }
        handshake_ok = true;
    }
    if (!handshake_ok) {
        queueEvent(state, .{ .err = dupC("websocket handshake failed") });
        queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
        markStreamClosed(state);
        stream.close(io);
        return;
    }
    queueEvent(state, .open);

    var fr = FrameReader{ .reader = &reader.interface };
    var fragments = std.ArrayList(u8).empty;
    defer fragments.deinit(c_allocator);
    var fragment_opcode: u8 = 0;
    while (true) {
        var hdr: [2]u8 = undefined;
        fr.readExact(&hdr) catch {
            if (!state.closing) {
                queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
            }
            break;
        };
        const fin = (hdr[0] & 0x80) != 0;
        const opcode = hdr[0] & 0x0F;
        const masked = (hdr[1] & 0x80) != 0;
        var length: u64 = hdr[1] & 0x7F;
        if (length == 126) {
            var ext: [2]u8 = undefined;
            fr.readExact(&ext) catch break;
            length = std.mem.readInt(u16, &ext, .big);
        } else if (length == 127) {
            var ext: [8]u8 = undefined;
            fr.readExact(&ext) catch break;
            length = std.mem.readInt(u64, &ext, .big);
        }
        if (length > 64 * 1024 * 1024) break;
        var mask: [4]u8 = .{ 0, 0, 0, 0 };
        if (masked) fr.readExact(&mask) catch break;
        const payload = fr.readAlloc(c_allocator, @intCast(length)) catch break;
        defer c_allocator.free(payload);
        if (masked) {
            for (payload, 0..) |*b, i| b.* ^= mask[i % 4];
        }
        switch (opcode) {
            0x0 => {
                fragments.appendSlice(c_allocator, payload) catch {};
                if (fin) {
                    const msg: []u8 = fragments.toOwnedSlice(c_allocator) catch @constCast(&.{});
                    queueEvent(state, if (fragment_opcode == 0x2) WsEvent{ .message_binary = msg } else WsEvent{ .message_text = msg });
                }
            },
            0x1, 0x2 => {
                fragment_opcode = opcode;
                if (fin) {
                    queueEvent(state, if (opcode == 0x2) WsEvent{ .message_binary = dupC(payload) } else WsEvent{ .message_text = dupC(payload) });
                } else {
                    fragments.clearRetainingCapacity();
                    fragments.appendSlice(c_allocator, payload) catch {};
                }
            },
            0x8 => {
                var code: u16 = 1005;
                var reason: []u8 = &.{};
                if (payload.len >= 2) {
                    code = std.mem.readInt(u16, payload[0..2], .big);
                    if (payload.len > 2) reason = dupC(payload[2..]);
                }
                _ = writeFrame(state, 0x8, payload);
                queueEvent(state, .{ .close = .{ .code = code, .reason = reason, .was_clean = true } });
                break;
            },
            0x9 => {
                _ = writeFrame(state, 0xA, payload);
            },
            else => {},
        }
        if (state.closing) {
            // Local close() already sent our close frame; the peer's
            // reply (handled above) or EOF ends the thread. Keep
            // reading until then, but don't loop forever on errors.
        }
    }
    markStreamClosed(state);
    stream.close(io);
}

fn markStreamClosed(state: *WsState) void {
    state.mutex.lockUncancelable(state.io);
    state.stream_closed = true;
    state.mutex.unlock(state.io);
}

fn failWs(env: *Environment, subtype: []const u8, msg: []const u8) Types.BuiltinResult {
    _ = throwError(env, subtype, .{ .string = msg });
    if (env.throw_value == .js_object) {
        env.throw_value.js_object.properties.put("name", .{ .string = subtype }) catch {};
    }
    return .{ .value = .{ .void = {} } };
}

fn wsStateIndex(env: *Environment, obj: *Ast.ObjectValue) ?usize {
    _ = env;
    const raw = obj.properties.get("@@wsState") orelse return null;
    if (raw != .integer or raw.integer < 0) return null;
    return @intCast(raw.integer);
}

fn wsStateOf(env: *Environment, obj: *Ast.ObjectValue) ?*WsState {
    const idx = wsStateIndex(env, obj) orelse return null;
    const root = env.root();
    if (idx >= root.poll_handles.items.len) return null;
    return @ptrCast(@alignCast(root.poll_handles.items[idx].ptr));
}

pub fn WebSocketConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .string) {
        return failWs(env, "TypeError", "WebSocket constructor requires a URL");
    }
    const url = args[0].string;
    const is_wss = std.mem.startsWith(u8, url, "wss://");
    const is_ws = std.mem.startsWith(u8, url, "ws://");
    if (!is_ws and !is_wss) {
        return failWs(env, "SyntaxError", "Invalid WebSocket URL");
    }
    const base = events.EventEmitterConstructor(&.{}, env);
    if (base != .value or base.value != .js_object) return .{ .value = .{ .void = {} } };
    const obj = base.value.js_object;
    if (env.getBuiltinPrototype("WebSocket")) |proto| obj.prototype = proto;
    obj.properties.put("@@type", .{ .string = "WebSocket" }) catch {};
    obj.properties.put("readyState", .{ .integer = 0 }) catch {};
    obj.properties.put("binaryType", .{ .string = "blob" }) catch {};
    obj.properties.put("bufferedAmount", .{ .integer = 0 }) catch {};
    obj.properties.put("extensions", .{ .string = "" }) catch {};
    obj.properties.put("protocol", .{ .string = "" }) catch {};
    obj.properties.put("onopen", .{ .null = {} }) catch {};
    obj.properties.put("onmessage", .{ .null = {} }) catch {};
    obj.properties.put("onclose", .{ .null = {} }) catch {};
    obj.properties.put("onerror", .{ .null = {} }) catch {};
    const listeners = Ast.ObjectValue.init(env.allocator) catch return .{ .value = .{ .js_object = obj } };
    env.root().objects.append(env.root().allocator, listeners) catch {
        listeners.deinit();
        return .{ .value = .{ .js_object = obj } };
    };
    obj.properties.put("@@wsListeners", .{ .js_object = listeners }) catch {};
    for ([_][]const u8{ "send", "close", "addEventListener", "removeEventListener" }) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "WebSocket", name) catch continue;
        obj.properties.put(name, stub) catch {};
    }

    const state = c_allocator.create(WsState) catch return .{ .value = .{ .js_object = obj } };
    state.* = .{
        .io = env.io orelse std.Io.Threaded.global_single_threaded.io(),
    };
    const root = env.root();
    root.poll_handles.append(root.allocator, .{
        .ptr = state,
        .poll = pollWebSocket,
        .is_active = WsState.isActive,
        .close = WsState.closeState,
    }) catch {};
    obj.properties.put("@@wsState", .{ .integer = @intCast(root.poll_handles.items.len - 1) }) catch {};
    state.ws_obj = obj;

    if (is_wss) {
        queueEvent(state, .{ .err = dupC("wss:// is not supported") });
        queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
        return .{ .value = .{ .js_object = obj } };
    }
    const url_dup = dupC(url);
    const thread = std.Thread.spawn(.{}, threadMain, .{ state, url_dup }) catch {
        queueEvent(state, .{ .err = dupC("failed to start websocket thread") });
        queueEvent(state, .{ .close = .{ .code = 1006, .reason = &.{}, .was_clean = false } });
        return .{ .value = .{ .js_object = obj } };
    };
    thread.detach();
    return .{ .value = .{ .js_object = obj } };
}

fn makeEventObject(env: *Environment, ws_obj: *Ast.ObjectValue, type_name: []const u8) ?*Ast.ObjectValue {
    const ev = Ast.ObjectValue.init(env.allocator) catch return null;
    env.root().objects.append(env.root().allocator, ev) catch {
        ev.deinit();
        return null;
    };
    ev.properties.put("type", .{ .string = type_name }) catch {};
    ev.properties.put("target", .{ .js_object = ws_obj }) catch {};
    return ev;
}

fn callListener(env: *Environment, fn_val: Value, ev_val: Value, this_val: Value) void {
    if (!evaluator.isCallableValue(fn_val)) return;
    var argv = [_]Value{ev_val};
    _ = evaluator.callFunctionValue(fn_val, &argv, env, this_val) catch {};
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
}

fn fireWsEvent(env: *Environment, ws_obj: *Ast.ObjectValue, ev: *Ast.ObjectValue, type_name: []const u8) void {
    const ev_val: Value = .{ .js_object = ev };
    const on_name = std.fmt.allocPrint(env.allocator, "on{s}", .{type_name}) catch return;
    defer env.allocator.free(on_name);
    if (ws_obj.properties.get(on_name)) |handler| {
        callListener(env, handler, ev_val, .{ .js_object = ws_obj });
    }
    if (ws_obj.properties.get("@@wsListeners")) |raw| {
        if (raw == .js_object) {
            if (raw.js_object.properties.get(type_name)) |list| {
                if (list == .array) {
                    const snapshot = env.allocator.dupe(Value, list.array.elements.items) catch return;
                    defer env.allocator.free(snapshot);
                    for (snapshot) |handler| callListener(env, handler, ev_val, .{ .js_object = ws_obj });
                }
            }
        }
    }
}

fn pollWebSocket(ptr: *anyopaque, env: *Environment) void {
    const state: *WsState = @ptrCast(@alignCast(ptr));
    if (state.delivered_close) return;
    state.mutex.lockUncancelable(state.io);
    var taken = state.queue;
    state.queue = .empty;
    state.mutex.unlock(state.io);
    defer taken.deinit(c_allocator);
    const ws = state.ws_obj orelse return;
    for (taken.items) |ev| {
        switch (ev) {
            .open => {
                ws.properties.put("readyState", .{ .integer = 1 }) catch {};
                if (state.protocol.len > 0) {
                    const owned = env.allocator.dupe(u8, state.protocol) catch "";
                    env.root().owned_strings.append(env.root().allocator, owned) catch {};
                    ws.properties.put("protocol", .{ .string = owned }) catch {};
                }
                if (makeEventObject(env, ws, "open")) |e| fireWsEvent(env, ws, e, "open");
            },
            .message_text => |bytes| {
                defer c_allocator.free(bytes);
                const ev_obj = makeEventObject(env, ws, "message") orelse continue;
                const owned = env.allocator.dupe(u8, bytes) catch continue;
                env.root().owned_strings.append(env.root().allocator, owned) catch {};
                ev_obj.properties.put("data", .{ .string = owned }) catch {};
                ev_obj.properties.put("origin", .{ .string = "" }) catch {};
                ev_obj.properties.put("lastEventId", .{ .string = "" }) catch {};
                fireWsEvent(env, ws, ev_obj, "message");
            },
            .message_binary => |bytes| {
                defer c_allocator.free(bytes);
                const ev_obj = makeEventObject(env, ws, "message") orelse continue;
                const bt: Value = ws.properties.get("binaryType") orelse .{ .string = "blob" };
                const data_val: Value = if (bt == .string and std.mem.eql(u8, bt.string, "arraybuffer"))
                    bytesToArrayBuffer(env, bytes)
                else
                    makeBlob(env, bytes);
                ev_obj.properties.put("data", data_val) catch {};
                ev_obj.properties.put("origin", .{ .string = "" }) catch {};
                ev_obj.properties.put("lastEventId", .{ .string = "" }) catch {};
                fireWsEvent(env, ws, ev_obj, "message");
            },
            .close => |info| {
                defer if (info.reason.len > 0) c_allocator.free(info.reason);
                ws.properties.put("readyState", .{ .integer = 3 }) catch {};
                state.delivered_close = true;
                const ev_obj = makeEventObject(env, ws, "close") orelse continue;
                ev_obj.properties.put("code", .{ .integer = info.code }) catch {};
                const owned_reason = env.allocator.dupe(u8, info.reason) catch "";
                env.root().owned_strings.append(env.root().allocator, owned_reason) catch {};
                ev_obj.properties.put("reason", .{ .string = owned_reason }) catch {};
                ev_obj.properties.put("wasClean", .{ .boolean = info.was_clean }) catch {};
                fireWsEvent(env, ws, ev_obj, "close");
            },
            .err => |msg| {
                defer c_allocator.free(msg);
                const ev_obj = makeEventObject(env, ws, "error") orelse continue;
                const owned = env.allocator.dupe(u8, msg) catch "";
                env.root().owned_strings.append(env.root().allocator, owned) catch {};
                ev_obj.properties.put("message", .{ .string = owned }) catch {};
                fireWsEvent(env, ws, ev_obj, "error");
            },
        }
        if (env.root().exit_code != null) return;
    }
}

fn bytesToArrayBuffer(env: *Environment, bytes: []const u8) Value {
    const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .void = {} };
    env.root().arrays.append(env.root().allocator, arr) catch {
        arr.deinit();
        return .{ .void = {} };
    };
    for (bytes) |b| arr.elements.append(env.allocator, .{ .integer = b }) catch {};
    var source = [_]Value{.{ .array = arr }};
    const res = typed.Uint8ArrayConstructor(&source, env);
    if (res != .value) return .{ .void = {} };
    if (res.value == .js_object) {
        if (res.value.js_object.properties.get("buffer")) |buf| return buf;
    }
    return res.value;
}

fn makeBlob(env: *Environment, bytes: []const u8) Value {
    const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .void = {} };
    env.root().arrays.append(env.root().allocator, arr) catch {
        arr.deinit();
        return .{ .void = {} };
    };
    for (bytes) |b| arr.elements.append(env.allocator, .{ .integer = b }) catch {};
    var source = [_]Value{.{ .array = arr }};
    const u8res = typed.Uint8ArrayConstructor(&source, env);
    if (u8res != .value) return .{ .void = {} };
    const parts = Ast.ArrayObject.init(env.allocator) catch return .{ .void = {} };
    env.root().arrays.append(env.root().allocator, parts) catch {
        parts.deinit();
        return .{ .void = {} };
    };
    parts.elements.append(env.allocator, u8res.value) catch {};
    var blob_parts = [_]Value{.{ .array = parts }};
    const res = blobMod.BlobConstructor(&blob_parts, env);
    if (res == .value) return res.value;
    return .{ .void = {} };
}

fn wsReceiver(args: []Value, env: *Environment) ?*Ast.ObjectValue {
    if (args.len < 1 or args[0] != .js_object) {
        _ = throwError(env, "TypeError", .{ .string = "WebSocket method called on incompatible receiver" });
        return null;
    }
    const tag = args[0].js_object.properties.get("@@type") orelse {
        _ = throwError(env, "TypeError", .{ .string = "WebSocket method called on incompatible receiver" });
        return null;
    };
    if (tag != .string or !std.mem.eql(u8, tag.string, "WebSocket")) {
        _ = throwError(env, "TypeError", .{ .string = "WebSocket method called on incompatible receiver" });
        return null;
    }
    return args[0].js_object;
}

pub fn WebSocketSend(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = wsReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const state = wsStateOf(env, obj) orelse return .{ .value = .{ .void = {} } };
    const ready: Value = obj.properties.get("readyState") orelse .{ .integer = 0 };
    if (ready != .integer or ready.integer != 1) {
        return failWs(env, "InvalidStateError", "Failed to execute 'send': WebSocket is not open");
    }
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const data = args[1];
    switch (data) {
        .string => {
            _ = writeFrame(state, 0x1, data.string);
        },
        .array => {
            var bytes = std.ArrayList(u8).empty;
            defer bytes.deinit(env.allocator);
            for (data.array.elements.items) |el| {
                if (el == .integer) bytes.append(env.allocator, @intCast(@max(0, @min(el.integer, 255)))) catch {};
            }
            _ = writeFrame(state, 0x2, bytes.items);
        },
        .js_object => {
            if (typed.rawBytes(data)) |raw| {
                _ = writeFrame(state, 0x2, raw);
            } else if (typed.bufferBytes(data)) |raw| {
                _ = writeFrame(state, 0x2, raw);
            } else if (data.js_object.properties.get("buffer")) |buf| {
                if (typed.bufferBytes(buf)) |raw| _ = writeFrame(state, 0x2, raw);
            } else {
                return failWs(env, "TypeError", "WebSocket.send: unsupported data type");
            }
        },
        else => return failWs(env, "TypeError", "WebSocket.send: unsupported data type"),
    }
    return .{ .value = .{ .void = {} } };
}

pub fn WebSocketClose(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = wsReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    const ready: Value = obj.properties.get("readyState") orelse .{ .integer = 3 };
    if (ready == .integer and (ready.integer == 2 or ready.integer == 3)) {
        return .{ .value = .{ .void = {} } };
    }
    var code: u16 = 1000;
    var has_code = false;
    var reason: []const u8 = "";
    if (args.len > 1 and args[1] != .void) {
        const c: i64 = switch (args[1]) {
            .integer => |i| i,
            .float => |f| @intFromFloat(f),
            else => return failWs(env, "TypeError", "close code must be an integer"),
        };
        if (!(c == 1000 or (c >= 3000 and c <= 4999))) {
            return failWs(env, "SyntaxError", "Invalid close code");
        }
        code = @intCast(c);
        has_code = true;
    }
    if (args.len > 2 and args[2] == .string) reason = args[2].string;
    obj.properties.put("readyState", .{ .integer = 2 }) catch {};
    if (wsStateOf(env, obj)) |state| {
        state.mutex.lockUncancelable(state.io);
        state.closing = true;
        state.mutex.unlock(state.io);
        var payload = std.ArrayList(u8).empty;
        defer payload.deinit(env.allocator);
        if (has_code) {
            payload.appendSlice(env.allocator, &std.mem.toBytes(@byteSwap(code))) catch {};
            payload.appendSlice(env.allocator, reason) catch {};
        }
        _ = writeFrame(state, 0x8, payload.items);
    }
    return .{ .value = .{ .void = {} } };
}

pub fn WebSocketAddEventListener(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = wsReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 3 or args[1] != .string or !evaluator.isCallableValue(args[2])) {
        return .{ .value = .{ .void = {} } };
    }
    const reg = obj.properties.get("@@wsListeners") orelse return .{ .value = .{ .void = {} } };
    if (reg != .js_object) return .{ .value = .{ .void = {} } };
    const map = reg.js_object;
    var list = map.properties.get(args[1].string) orelse blk: {
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.root().arrays.append(env.root().allocator, arr) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
        map.properties.put(args[1].string, .{ .array = arr }) catch {};
        break :blk Value{ .array = arr };
    };
    if (list != .array) return .{ .value = .{ .void = {} } };
    for (list.array.elements.items) |existing| {
        if (sameCallable(existing, args[2])) return .{ .value = .{ .void = {} } };
    }
    list.array.elements.append(env.allocator, args[2]) catch {};
    return .{ .value = .{ .void = {} } };
}

pub fn WebSocketRemoveEventListener(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = wsReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 3 or args[1] != .string) return .{ .value = .{ .void = {} } };
    const reg = obj.properties.get("@@wsListeners") orelse return .{ .value = .{ .void = {} } };
    if (reg != .js_object) return .{ .value = .{ .void = {} } };
    const list = reg.js_object.properties.get(args[1].string) orelse return .{ .value = .{ .void = {} } };
    if (list != .array) return .{ .value = .{ .void = {} } };
    var i: usize = list.array.elements.items.len;
    while (i > 0) {
        i -= 1;
        if (sameCallable(list.array.elements.items[i], args[2])) {
            _ = list.array.elements.orderedRemove(i);
        }
    }
    return .{ .value = .{ .void = {} } };
}

const WEBSOCKET_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = WebSocketConstructor },
    .{ .name = "send", .func = WebSocketSend },
    .{ .name = "close", .func = WebSocketClose },
    .{ .name = "addEventListener", .func = WebSocketAddEventListener },
    .{ .name = "removeEventListener", .func = WebSocketRemoveEventListener },
};

pub const WEBSOCKET_OBJECT = Types.BuiltinObjectImpl{
    .name = "WebSocket",
    .methods = &WEBSOCKET_METHODS,
    .properties = &[_]Types.BuiltinProperty{
        .{ .name = "CONNECTING", .value = .{ .integer = 0 } },
        .{ .name = "OPEN", .value = .{ .integer = 1 } },
        .{ .name = "CLOSING", .value = .{ .integer = 2 } },
        .{ .name = "CLOSED", .value = .{ .integer = 3 } },
    },
};
