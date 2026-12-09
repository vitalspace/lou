//! Node.js `http` module (and the client half of `https`).
//!
//! The server runs its accept loop on a dedicated thread using
//! std.http.Server; completed requests are handed to the main thread
//! through the root poll-handle registry, which the event loop polls
//! each iteration. Responses are buffered on the main thread and
//! handed back to the connection thread, which writes them out
//! manually (HTTP/1.1, Connection: close).
//!
//! The client is synchronous (like Lou's fetch): the request is
//! executed when `.end()` is called, then `response` is emitted with
//! a buffered IncomingMessage. `https` reuses the same paths with
//! TLS enabled in the std.http client (server side stays plain HTTP,
//! a documented deviation).

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = Types.Environment;
const Value = Types.Value;
const evaluator = @import("../evaluator.zig");
const events = @import("events.zig");
const streamMod = @import("stream.zig");
const functionMod = @import("function/function.zig");
const typed = @import("typedarray.zig");
const errorMod = @import("error.zig");
const throwError = errorMod.throwError;
const eventLoop = @import("../event_loop.zig");
const platform = @import("../platform.zig");

const c_allocator = std.heap.c_allocator;

const Header = struct { name: []u8, value: []u8 };

const PendingRequest = struct {
    method: []u8,
    target: []u8,
    version_major: u8,
    version_minor: u8,
    headers: []Header,
    body: []u8,
    responded: bool = false,
    status: u16 = 200,
    reason: []u8 = &.{},
    resp_headers: []const Header = &.{},
    resp_body: []u8 = &.{},
};

const ServerState = struct {
    io: std.Io,
    host: []u8,
    port: u16,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    ready: bool = false,
    listen_error: ?[]u8 = null,
    bound_port: u16 = 0,
    closed: bool = false,
    ever_listening: bool = false,
    listener: ?std.Io.net.Server = null,
    thread: ?std.Thread = null,
    queue: std.ArrayList(*PendingRequest) = .empty,
    current: ?*PendingRequest = null,
    server_obj: ?*Ast.ObjectValue = null,
};

fn dupC(bytes: []const u8) []u8 {
    return c_allocator.dupe(u8, bytes) catch &.{};
}

fn freeHeaders(headers: []const Header) void {
    for (headers) |h| {
        c_allocator.free(h.name);
        c_allocator.free(h.value);
    }
    c_allocator.free(@constCast(headers));
}

fn freePending(pending: *PendingRequest) void {
    c_allocator.free(pending.method);
    c_allocator.free(pending.target);
    freeHeaders(pending.headers);
    if (pending.body.len > 0) c_allocator.free(pending.body);
    if (pending.reason.len > 0) c_allocator.free(pending.reason);
    freeHeaders(pending.resp_headers);
    if (pending.resp_body.len > 0) c_allocator.free(pending.resp_body);
    c_allocator.destroy(pending);
}

fn setListenError(state: *ServerState, msg: []const u8) void {
    state.mutex.lockUncancelable(state.io);
    state.listen_error = dupC(msg);
    state.ready = true;
    state.mutex.unlock(state.io);
    state.cond.signal(state.io);
}

fn serveConnection(state: *ServerState, stream: std.Io.net.Stream) void {
    var inbuf: [16 * 1024]u8 = undefined;
    var outbuf: [16 * 1024]u8 = undefined;
    var reader = stream.reader(state.io, &inbuf);
    var writer = stream.writer(state.io, &outbuf);
    var server = std.http.Server.init(&reader.interface, &writer.interface);
    while (!state.closed) {
        var req = server.receiveHead() catch break;
        const method_name = std.enums.tagName(std.http.Method, req.head.method) orelse "GET";
        const method = dupC(method_name);
        const target = dupC(req.head.target);
        const version = req.head.version;
        // Copy headers before initializing the body reader (it
        // invalidates head_buffer slices).
        var headers = std.ArrayList(Header).empty;
        var hit = req.iterateHeaders();
        while (hit.next()) |h| {
            headers.append(c_allocator, .{ .name = dupC(h.name), .value = dupC(h.value) }) catch {};
        }
        var body: []u8 = &.{};
        const has_body = (req.head.content_length orelse 0) > 0 or req.head.transfer_encoding == .chunked;
        if (has_body) {
            var body_buf: [8192]u8 = undefined;
            const br = if (req.head.expect != null)
                (req.readerExpectContinue(&body_buf) catch break)
            else
                req.readerExpectNone(&body_buf);
            body = br.allocRemaining(c_allocator, std.Io.Limit.limited(32 * 1024 * 1024)) catch &.{};
        }
        const pending = c_allocator.create(PendingRequest) catch break;
        pending.* = .{
            .method = method,
            .target = target,
            .version_major = switch (version) {
                .@"HTTP/1.0" => 1,
                .@"HTTP/1.1" => 1,
            },
            .version_minor = switch (version) {
                .@"HTTP/1.0" => 0,
                .@"HTTP/1.1" => 1,
            },
            .headers = headers.toOwnedSlice(c_allocator) catch &.{},
            .body = body,
        };
        state.mutex.lockUncancelable(state.io);
        state.queue.append(c_allocator, pending) catch {};
        state.current = pending;
        while (!pending.responded and !state.closed) {
            state.cond.wait(state.io, &state.mutex) catch {};
        }
        state.mutex.unlock(state.io);
        if (state.closed and !pending.responded) {
            freePending(pending);
            break;
        }
        writeResponse(&server, &req, pending);
        const is_head = std.mem.eql(u8, pending.method, "HEAD");
        _ = is_head;
        state.mutex.lockUncancelable(state.io);
        state.current = null;
        state.mutex.unlock(state.io);
        freePending(pending);
        break; // Connection: close semantics
    }
}

fn writeResponse(server: *std.http.Server, req: *std.http.Server.Request, pending: *PendingRequest) void {
    _ = req;
    const w = server.out;
    const reason: []const u8 = if (pending.reason.len > 0) pending.reason else statusPhrase(pending.status);
    w.print("HTTP/1.1 {d} {s}\r\n", .{ pending.status, reason }) catch return;
    var has_length = false;
    for (pending.resp_headers) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "content-length")) has_length = true;
        w.print("{s}: {s}\r\n", .{ h.name, h.value }) catch return;
    }
    if (!has_length) {
        w.print("Content-Length: {d}\r\n", .{pending.resp_body.len}) catch return;
    }
    w.print("Connection: close\r\n\r\n", .{}) catch return;
    const head_only = std.mem.eql(u8, pending.method, "HEAD");
    if (!head_only and pending.resp_body.len > 0) {
        w.writeAll(pending.resp_body) catch return;
    }
    w.flush() catch {};
}

fn statusPhrase(code: u16) []const u8 {
    return switch (code) {
        100 => "Continue",
        101 => "Switching Protocols",
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        204 => "No Content",
        301 => "Moved Permanently",
        302 => "Found",
        304 => "Not Modified",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",
        400 => "Bad Request",
        401 => "Unauthorized",
        402 => "Payment Required",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        409 => "Conflict",
        410 => "Gone",
        411 => "Length Required",
        413 => "Payload Too Large",
        414 => "URI Too Long",
        415 => "Unsupported Media Type",
        418 => "I'm a Teapot",
        422 => "Unprocessable Entity",
        425 => "Too Early",
        426 => "Upgrade Required",
        429 => "Too Many Requests",
        431 => "Request Header Fields Too Large",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        else => "Unknown",
    };
}

fn threadMain(state: *ServerState) void {
    const io = state.io;
    const addr: std.Io.net.IpAddress = blk: {
        if (std.mem.eql(u8, state.host, "localhost")) break :blk std.Io.net.IpAddress.parseIp4("127.0.0.1", state.port) catch {
            setListenError(state, "Invalid address");
            return;
        };
        break :blk std.Io.net.IpAddress.parse(state.host, state.port) catch {
            setListenError(state, "Invalid address");
            return;
        };
    };
    var listener = addr.listen(io, .{ .reuse_address = true }) catch |err| {
        setListenError(state, @errorName(err));
        return;
    };
    state.listener = listener;
    state.bound_port = switch (listener.socket.address) {
        .ip4 => |a| a.port,
        .ip6 => |a| a.port,
    };
    state.ever_listening = true;
    state.mutex.lockUncancelable(state.io);
    state.ready = true;
    state.mutex.unlock(state.io);
    state.cond.signal(state.io);
    while (!state.closed) {
        const stream = listener.accept(io) catch break;
        serveConnection(state, stream);
        stream.close(io);
    }
    state.listener = null;
}

fn pollServer(ptr: *anyopaque, env: *Environment) void {
    const state: *ServerState = @ptrCast(@alignCast(ptr));
    state.mutex.lockUncancelable(state.io);
    var taken = state.queue;
    state.queue = .empty;
    state.mutex.unlock(state.io);
    defer taken.deinit(c_allocator);
    for (taken.items) |pending| {
        deliverRequest(env, state, pending);
        if (env.root().exit_code != null) return;
    }
}

fn serverIsActive(ptr: *anyopaque) bool {
    const state: *ServerState = @ptrCast(@alignCast(ptr));
    return state.ever_listening and !state.closed;
}

fn closeServerState(ptr: *anyopaque) void {
    const state: *ServerState = @ptrCast(@alignCast(ptr));
    state.mutex.lockUncancelable(state.io);
    state.closed = true;
    state.mutex.unlock(state.io);
    state.cond.signal(state.io);
    // Wake a blocked accept() with a loopback connection.
    if (state.bound_port > 0) {
        if (std.Io.net.IpAddress.parseIp4("127.0.0.1", state.bound_port)) |wake_addr| {
            if (wake_addr.connect(state.io, .{ .mode = .stream })) |stream| {
                stream.close(state.io);
            } else |_| {}
        } else |_| {}
    }
}

fn evOnHttp(args: []const Value, env: *Environment) Types.BuiltinResult {
    return events.On(@constCast(args), env);
}

fn evOnceHttp(args: []const Value, env: *Environment) Types.BuiltinResult {
    return events.Once(@constCast(args), env);
}

fn evEmitHttp(args: []const Value, env: *Environment) Types.BuiltinResult {
    return events.Emit(@constCast(args), env);
}

fn callFnHttp(fn_val: Value, args: []const Value, env: *Environment, this_val: ?Value) anyerror!Value {
    return evaluator.callFunctionValue(fn_val, @constCast(args), env, this_val);
}

fn failHttp(env: *Environment, subtype: []const u8, msg: []const u8) Types.BuiltinResult {
    _ = throwError(env, subtype, .{ .string = msg });
    return .{ .value = .{ .void = {} } };
}

fn makeErrorWithCodeHttp(env: *Environment, message: []const u8, code: []const u8) Value {
    _ = throwError(env, "Error", .{ .string = message });
    const err = env.throw_value;
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    if (err == .js_object) err.js_object.properties.put("code", .{ .string = code }) catch {};
    return err;
}

fn bytesToUint8Array(env: *Environment, bytes: []const u8) Value {
    // Node delivers Buffer chunks; Lou Buffer is a js_object with
    // @@bytes. platform.createBuffer builds exactly that.
    return platform.createBuffer(env, bytes);
}

fn makeHeadersObject(env: *Environment, headers: []const Header) ?*Ast.ObjectValue {
    const obj = Ast.ObjectValue.init(env.allocator) catch return null;
    env.root().objects.append(env.root().allocator, obj) catch {
        obj.deinit();
        return null;
    };
    obj.prototype = env.objectPrototype();
    for (headers) |h| {
        var lower_buf: [256]u8 = undefined;
        const lname = if (h.name.len <= lower_buf.len) blk: {
            for (h.name, 0..) |c, i| lower_buf[i] = std.ascii.toLower(c);
            break :blk lower_buf[0..h.name.len];
        } else h.name;
        const owned_name = env.allocator.dupe(u8, lname) catch continue;
        env.root().owned_strings.append(env.root().allocator, owned_name) catch {};
        const owned_val = env.allocator.dupe(u8, h.value) catch continue;
        env.root().owned_strings.append(env.root().allocator, owned_val) catch {};
        if (obj.properties.get(owned_name)) |existing| {
            if (existing == .string) {
                const joined = std.fmt.allocPrint(env.allocator, "{s}, {s}", .{ existing.string, owned_val }) catch continue;
                env.root().owned_strings.append(env.root().allocator, joined) catch {};
                obj.properties.put(owned_name, .{ .string = joined }) catch {};
                continue;
            }
        }
        obj.properties.put(owned_name, .{ .string = owned_val }) catch {};
    }
    return obj;
}

fn makeIncomingMessage(env: *Environment, method: []const u8, target: []const u8, version_major: u8, version_minor: u8, headers: []const Header, body: []const u8) ?*Ast.ObjectValue {
    const obj = streamMod.newReadable(env) orelse return null;
    const putStr = struct {
        fn f(e: *Environment, o: *Ast.ObjectValue, key: []const u8, v: []const u8) void {
            const owned = e.allocator.dupe(u8, v) catch return;
            e.root().owned_strings.append(e.root().allocator, owned) catch {};
            o.properties.put(key, .{ .string = owned }) catch {};
        }
    }.f;
    putStr(env, obj, "method", method);
    putStr(env, obj, "url", target);
    const ver = std.fmt.allocPrint(env.allocator, "{d}.{d}", .{ version_major, version_minor }) catch "1.1";
    env.root().owned_strings.append(env.root().allocator, ver) catch {};
    obj.properties.put("httpVersion", .{ .string = ver }) catch {};
    obj.properties.put("httpVersionMajor", .{ .integer = version_major }) catch {};
    obj.properties.put("httpVersionMinor", .{ .integer = version_minor }) catch {};
    if (makeHeadersObject(env, headers)) |hobj| {
        obj.properties.put("headers", .{ .js_object = hobj }) catch {};
    }
    const raw = Ast.ArrayObject.init(env.allocator) catch return obj;
    env.root().arrays.append(env.root().allocator, raw) catch {
        raw.deinit();
        return obj;
    };
    for (headers) |h| {
        const n1 = env.allocator.dupe(u8, h.name) catch continue;
        env.root().owned_strings.append(env.root().allocator, n1) catch {};
        const v1 = env.allocator.dupe(u8, h.value) catch continue;
        env.root().owned_strings.append(env.root().allocator, v1) catch {};
        raw.elements.append(env.allocator, .{ .string = n1 }) catch {};
        raw.elements.append(env.allocator, .{ .string = v1 }) catch {};
    }
    obj.properties.put("rawHeaders", .{ .array = raw }) catch {};
    obj.properties.put("complete", .{ .boolean = true }) catch {};
    if (body.len > 0) {
        _ = streamMod.streamPush(env, obj, bytesToUint8Array(env, body));
    }
    _ = streamMod.streamPush(env, obj, .{ .null = {} });
    return obj;
}

fn deliverRequest(env: *Environment, state: *ServerState, pending: *PendingRequest) void {
    const server_obj = state.server_obj orelse return;
    const root = env.root();
    const req_obj = makeIncomingMessage(env, pending.method, pending.target, pending.version_major, pending.version_minor, pending.headers, pending.body) orelse return;
    const res_obj = makeServerResponse(env, state) orelse return;
    state.mutex.lockUncancelable(state.io);
    const already = pending.responded;
    state.mutex.unlock(state.io);
    _ = already;
    _ = root;
    _ = evEmitHttp(&.{ .{ .js_object = server_obj }, .{ .string = "request" }, .{ .js_object = req_obj }, .{ .js_object = res_obj } }, env);
    if (env.throw_hit) {
        // Handler threw: respond 500 if still open and clear the throw
        // (Node would crash the process; staying alive is friendlier
        // for scripts, though uncaughtException semantics differ).
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
        state.mutex.lockUncancelable(state.io);
        if (!pending.responded) {
            pending.status = 500;
            pending.responded = true;
        }
        state.mutex.unlock(state.io);
        state.cond.signal(state.io);
    }
}

fn makeServerObject(env: *Environment, handler: Value) ?*Ast.ObjectValue {
    const base = events.EventEmitterConstructor(&.{}, env);
    if (base != .value or base.value != .js_object) return null;
    const obj = base.value.js_object;
    if (env.getBuiltinPrototype("Server")) |proto| obj.prototype = proto;
    obj.properties.put("@@type", .{ .string = "NodeHttpServer" }) catch {};
    obj.properties.put("@@httpState", .{ .integer = -1 }) catch {};
    obj.properties.put("@@listening", .{ .boolean = false }) catch {};
    for ([_][]const u8{ "listen", "close", "address" }) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "Server", name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    if (evaluator.isCallableValue(handler)) {
        _ = evOnHttp(&.{ .{ .js_object = obj }, .{ .string = "request" }, handler }, env);
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return obj;
}

fn serverStateOf(env: *Environment, obj: *Ast.ObjectValue) ?*ServerState {
    const raw = obj.properties.get("@@httpState") orelse return null;
    if (raw != .integer or raw.integer < 0) return null;
    const idx: usize = @intCast(raw.integer);
    const root = env.root();
    if (idx >= root.poll_handles.items.len) return null;
    const handle = root.poll_handles.items[idx];
    const state: *ServerState = @ptrCast(@alignCast(handle.ptr));
    return state;
}

pub fn HttpServerConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    var handler: Value = .{ .void = {} };
    for (args) |a| {
        if (evaluator.isCallableValue(a)) {
            handler = a;
            break;
        }
    }
    const obj = makeServerObject(env, handler) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

fn bindHttpHandler(env: *Environment, impl: []const u8, method: []const u8, bound_this: Value, bound_args: []const Value) Value {
    const stub = evaluator.createBuiltinInstanceMethodStub(env, impl, method) catch return .{ .void = {} };
    const bound = functionMod.makeBoundFunction(env, stub, bound_this, bound_args);
    bound.properties.put("@@callable", .{ .boolean = true }) catch {};
    return .{ .js_object = bound };
}

fn findCallbackArg(args: []const Value) ?Value {
    for (args[1..]) |a| {
        if (evaluator.isCallableValue(a)) return a;
    }
    return null;
}

pub fn ServerEmitListening(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [server(receiver), server(bound), callback?]
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    _ = evEmitHttp(&.{ args[0], .{ .string = "listening" } }, env);
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    if (findCallbackArg(args)) |callback| {
        _ = callFnHttp(callback, &[_]Value{}, env, args[0]) catch {};
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn ServerEmitClose(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    _ = evEmitHttp(&.{ args[0], .{ .string = "close" } }, env);
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    if (findCallbackArg(args)) |callback| {
        _ = callFnHttp(callback, &[_]Value{}, env, args[0]) catch {};
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn ServerListen(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return failHttp(env, "TypeError", "Server.listen called on incompatible receiver");
    const obj = args[0].js_object;
    if (obj.properties.get("@@httpState")) |existing| {
        if (existing == .integer and existing.integer >= 0) {
            return failHttp(env, "Error", "listen EADDRINUSE: address already in use (server is already listening)");
        }
    }
    var port: u16 = 0;
    var host: []const u8 = "0.0.0.0";
    var callback: Value = .{ .void = {} };
    var i: usize = 1;
    if (i < args.len) {
        switch (args[i]) {
            .integer => |p| {
                port = @intCast(@max(p, 0));
                i += 1;
            },
            .float => |p| {
                port = @intFromFloat(@max(p, 0));
                i += 1;
            },
            .js_object => |o| {
                if (o.properties.get("port")) |pv| {
                    if (pv == .integer) port = @intCast(@max(pv.integer, 0));
                }
                if (o.properties.get("host")) |hv| {
                    if (hv == .string) host = hv.string;
                }
                i += 1;
            },
            else => {},
        }
    }
    if (i < args.len and args[i] == .string) {
        host = args[i].string;
        i += 1;
    }
    if (i < args.len and evaluator.isCallableValue(args[i])) {
        callback = args[i];
    }

    const state = c_allocator.create(ServerState) catch return failHttp(env, "Error", "out of memory");
    state.* = .{
        .io = env.io orelse std.Io.Threaded.global_single_threaded.io(),
        .host = dupC(host),
        .port = port,
        .server_obj = obj,
    };
    const root = env.root();
    root.poll_handles.append(root.allocator, .{
        .ptr = state,
        .poll = pollServer,
        .is_active = serverIsActive,
        .close = closeServerState,
    }) catch {
        c_allocator.destroy(state);
        return failHttp(env, "Error", "out of memory");
    };
    const idx: i64 = @intCast(root.poll_handles.items.len - 1);
    obj.properties.put("@@httpState", .{ .integer = idx }) catch {};
    state.thread = std.Thread.spawn(.{}, threadMain, .{state}) catch {
        obj.properties.put("@@httpState", .{ .integer = -1 }) catch {};
        return failHttp(env, "Error", "failed to start server thread");
    };
    if (state.thread) |t| t.detach();
    state.mutex.lockUncancelable(state.io);
    while (!state.ready) state.cond.wait(state.io, &state.mutex) catch {};
    state.mutex.unlock(state.io);
    if (state.listen_error) |msg| {
        const code: []const u8 = if (std.mem.eql(u8, msg, "AddressInUse")) "EADDRINUSE" else "ERR_SERVER_ERROR";
        const err_val = makeErrorWithCodeHttp(env, msg, code);
        _ = evEmitHttp(&.{ args[0], .{ .string = "error" }, err_val }, env);
        return .{ .value = args[0] };
    }
    obj.properties.put("@@listening", .{ .boolean = true }) catch {};
    const cb_call: []const Value = if (evaluator.isCallableValue(callback)) &.{args[0]} else &.{args[0]};
    _ = cb_call;
    const bound_cb: Value = if (evaluator.isCallableValue(callback))
        bindHttpHandler(env, "Server", "emitListening", args[0], &.{ args[0], callback })
    else
        bindHttpHandler(env, "Server", "emitListening", args[0], &.{args[0]});
    eventLoop.enqueueMicrotask(env, bound_cb);
    return .{ .value = args[0] };
}

pub fn ServerClose(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest: []const Value = if (args.len > 1 and args[0] == .js_object and !isHttpServer(args[0])) args[1..] else args;
    if (rest.len == 0 or rest[0] != .js_object) return failHttp(env, "TypeError", "Server.close called on incompatible receiver");
    const obj = rest[0].js_object;
    var callback: Value = .{ .void = {} };
    if (rest.len > 1 and evaluator.isCallableValue(rest[1])) callback = rest[1];
    const state = serverStateOf(env, obj) orelse {
        if (evaluator.isCallableValue(callback)) {
            const err = makeErrorWithCodeHttp(env, "Server is not running", "ERR_SERVER_NOT_RUNNING");
            _ = callFnHttp(callback, &[_]Value{err}, env, rest[0]) catch {};
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
        return .{ .value = rest[0] };
    };
    obj.properties.put("@@listening", .{ .boolean = false }) catch {};
    closeServerState(state);
    const bound_cb: Value = if (evaluator.isCallableValue(callback))
        bindHttpHandler(env, "Server", "emitClose", rest[0], &.{ rest[0], callback })
    else
        bindHttpHandler(env, "Server", "emitClose", rest[0], &.{rest[0]});
    eventLoop.enqueueMicrotask(env, bound_cb);
    return .{ .value = rest[0] };
}

fn isHttpServer(v: Value) bool {
    if (v != .js_object) return false;
    const tag = v.js_object.properties.get("@@type") orelse return false;
    return tag == .string and std.mem.eql(u8, tag.string, "NodeHttpServer");
}

pub fn ServerAddress(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .null = {} } };
    const obj = args[0].js_object;
    const state = serverStateOf(env, obj) orelse return .{ .value = .{ .null = {} } };
    if (!state.ever_listening or state.closed) return .{ .value = .{ .null = {} } };
    const res = Ast.ObjectValue.init(env.allocator) catch return .{ .value = .{ .null = {} } };
    env.root().objects.append(env.root().allocator, res) catch {
        res.deinit();
        return .{ .value = .{ .null = {} } };
    };
    res.properties.put("port", .{ .integer = state.bound_port }) catch {};
    const addr_owned = env.allocator.dupe(u8, state.host) catch "0.0.0.0";
    env.root().owned_strings.append(env.root().allocator, addr_owned) catch {};
    res.properties.put("address", .{ .string = addr_owned }) catch {};
    res.properties.put("family", .{ .string = "IPv4" }) catch {};
    return .{ .value = .{ .js_object = res } };
}

// --- ServerResponse ---

fn headerListGet(obj: *Ast.ObjectValue, key: []const u8) ?[]const u8 {
    const list = obj.properties.get("@@hdrList") orelse return null;
    if (list != .array) return null;
    for (list.array.elements.items) |entry| {
        if (entry != .js_object) continue;
        const n = entry.js_object.properties.get("name") orelse continue;
        if (n == .string and std.ascii.eqlIgnoreCase(n.string, key)) {
            const v = entry.js_object.properties.get("value") orelse continue;
            if (v == .string) return v.string;
        }
    }
    return null;
}

fn headerListSet(env: *Environment, obj: *Ast.ObjectValue, name: []const u8, value: []const u8) void {
    var list = obj.properties.get("@@hdrList") orelse blk: {
        const arr = Ast.ArrayObject.init(env.allocator) catch return;
        env.root().arrays.append(env.root().allocator, arr) catch {
            arr.deinit();
            return;
        };
        obj.properties.put("@@hdrList", .{ .array = arr }) catch {};
        break :blk Value{ .array = arr };
    };
    if (list != .array) return;
    for (list.array.elements.items) |entry| {
        if (entry != .js_object) continue;
        const n = entry.js_object.properties.get("name") orelse continue;
        if (n == .string and std.ascii.eqlIgnoreCase(n.string, name)) {
            const owned_v = env.allocator.dupe(u8, value) catch return;
            env.root().owned_strings.append(env.root().allocator, owned_v) catch {};
            entry.js_object.properties.put("value", .{ .string = owned_v }) catch {};
            return;
        }
    }
    const entry = Ast.ObjectValue.init(env.allocator) catch return;
    env.root().objects.append(env.root().allocator, entry) catch {
        entry.deinit();
        return;
    };
    const owned_n = env.allocator.dupe(u8, name) catch return;
    env.root().owned_strings.append(env.root().allocator, owned_n) catch {};
    const owned_v = env.allocator.dupe(u8, value) catch return;
    env.root().owned_strings.append(env.root().allocator, owned_v) catch {};
    entry.properties.put("name", .{ .string = owned_n }) catch {};
    entry.properties.put("value", .{ .string = owned_v }) catch {};
    list.array.elements.append(env.allocator, .{ .js_object = entry }) catch {};
}

fn headerListRemove(obj: *Ast.ObjectValue, key: []const u8) void {
    const list = obj.properties.get("@@hdrList") orelse return;
    if (list != .array) return;
    var i: usize = list.array.elements.items.len;
    while (i > 0) {
        i -= 1;
        const entry = list.array.elements.items[i];
        if (entry != .js_object) continue;
        const n = entry.js_object.properties.get("name") orelse continue;
        if (n == .string and std.ascii.eqlIgnoreCase(n.string, key)) {
            _ = list.array.elements.orderedRemove(i);
        }
    }
}

fn chunkBytes(env: *Environment, chunk: Value) []u8 {
    _ = env;
    return switch (chunk) {
        .string => |s| c_allocator.dupe(u8, s) catch &.{},
        .array => blk: {
            var out = c_allocator.alloc(u8, chunk.array.elements.items.len) catch break :blk &.{};
            for (chunk.array.elements.items, 0..) |el, i| {
                out[i] = if (el == .integer and el.integer >= 0 and el.integer <= 255) @intCast(el.integer) else 0;
            }
            break :blk out;
        },
        .js_object => blk: {
            if (typed.rawBytes(chunk)) |raw| break :blk c_allocator.dupe(u8, raw) catch &.{};
            break :blk &.{};
        },
        else => &.{},
    };
}

fn makeServerResponse(env: *Environment, state: *ServerState) ?*Ast.ObjectValue {
    const base = events.EventEmitterConstructor(&.{}, env);
    if (base != .value or base.value != .js_object) return null;
    const obj = base.value.js_object;
    if (env.getBuiltinPrototype("ServerResponse")) |proto| obj.prototype = proto;
    obj.properties.put("@@type", .{ .string = "NodeServerResponse" }) catch {};
    // Index of the server state in root.poll_handles.
    const root = env.root();
    var idx: i64 = -1;
    for (root.poll_handles.items, 0..) |h, i| {
        const s: *ServerState = @ptrCast(@alignCast(h.ptr));
        if (s == state) {
            idx = @intCast(i);
            break;
        }
    }
    obj.properties.put("@@httpState", .{ .integer = idx }) catch {};
    obj.properties.put("statusCode", .{ .integer = 200 }) catch {};
    obj.properties.put("statusMessage", .{ .string = "" }) catch {};
    obj.properties.put("headersSent", .{ .boolean = false }) catch {};
    obj.properties.put("finished", .{ .boolean = false }) catch {};
    _ = headerListArray(env, obj);
    _ = chunkList(env, obj);
    for ([_][]const u8{ "writeHead", "setHeader", "getHeader", "removeHeader", "hasHeader", "write", "end", "flushHeaders" }) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "ServerResponse", name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    return obj;
}

fn headerListArray(env: *Environment, obj: *Ast.ObjectValue) ?*Ast.ArrayObject {
    if (obj.properties.get("@@hdrList")) |raw| {
        if (raw == .array) return raw.array;
    }
    const arr = Ast.ArrayObject.init(env.allocator) catch return null;
    env.root().arrays.append(env.root().allocator, arr) catch {
        arr.deinit();
        return null;
    };
    obj.properties.put("@@hdrList", .{ .array = arr }) catch {};
    return arr;
}

fn chunkList(env: *Environment, obj: *Ast.ObjectValue) ?*Ast.ArrayObject {
    if (obj.properties.get("@@resChunks")) |raw| {
        if (raw == .array) return raw.array;
    }
    const arr = Ast.ArrayObject.init(env.allocator) catch return null;
    env.root().arrays.append(env.root().allocator, arr) catch {
        arr.deinit();
        return null;
    };
    obj.properties.put("@@resChunks", .{ .array = arr }) catch {};
    return arr;
}

fn resReceiver(args: []Value, env: *Environment) ?*Ast.ObjectValue {
    if (args.len < 1 or args[0] != .js_object) {
        _ = throwError(env, "TypeError", .{ .string = "Method called on incompatible receiver" });
        return null;
    }
    const tag = args[0].js_object.properties.get("@@type") orelse {
        _ = throwError(env, "TypeError", .{ .string = "Method called on incompatible receiver" });
        return null;
    };
    if (tag != .string or !std.mem.eql(u8, tag.string, "NodeServerResponse")) {
        _ = throwError(env, "TypeError", .{ .string = "Method called on incompatible receiver" });
        return null;
    }
    return args[0].js_object;
}

fn boolProp(obj: *Ast.ObjectValue, key: []const u8) bool {
    const v = obj.properties.get(key) orelse return false;
    return v == .boolean and v.boolean;
}

fn mergeHeadersArg(env: *Environment, obj: *Ast.ObjectValue, headers: Value) void {
    switch (headers) {
        .js_object => |o| {
            var it = o.properties.iterator();
            while (it.next()) |entry| {
                const k = entry.key_ptr.*;
                if (std.mem.startsWith(u8, k, "@@")) continue;
                const v = entry.value_ptr.*;
                const vs: []const u8 = if (v == .string) v.string else continue;
                headerListSet(env, obj, k, vs);
            }
        },
        .array => |arr| {
            var i: usize = 0;
            while (i + 1 < arr.elements.items.len) : (i += 2) {
                const k = arr.elements.items[i];
                const v = arr.elements.items[i + 1];
                if (k == .string and v == .string) headerListSet(env, obj, k.string, v.string);
            }
        },
        else => {},
    }
}

pub fn ServerResponseWriteHead(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (boolProp(obj, "headersSent")) {
        return failHttp(env, "Error", "Cannot write headers after they are sent to the client");
    }
    if (args.len > 1) {
        switch (args[1]) {
            .integer => |c| obj.properties.put("statusCode", .{ .integer = c }) catch {},
            .float => |c| obj.properties.put("statusCode", .{ .integer = @intFromFloat(c) }) catch {},
            else => {},
        }
    }
    var idx: usize = 2;
    if (idx < args.len and args[idx] == .string) {
        const owned = env.allocator.dupe(u8, args[idx].string) catch return .{ .value = args[0] };
        env.root().owned_strings.append(env.root().allocator, owned) catch {};
        obj.properties.put("statusMessage", .{ .string = owned }) catch {};
        idx += 1;
    }
    if (idx < args.len) mergeHeadersArg(env, obj, args[idx]);
    obj.properties.put("headersSent", .{ .boolean = true }) catch {};
    return .{ .value = args[0] };
}

pub fn ServerResponseSetHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (boolProp(obj, "headersSent")) {
        return failHttp(env, "Error", "Cannot set headers after they are sent to the client");
    }
    if (args.len > 2 and args[1] == .string and args[2] == .string) {
        headerListSet(env, obj, args[1].string, args[2].string);
    }
    return .{ .value = args[0] };
}

pub fn ServerResponseGetHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len > 1 and args[1] == .string) {
        if (headerListGet(obj, args[1].string)) |v| return .{ .value = .{ .string = @constCast(v) } };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn ServerResponseRemoveHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len > 1 and args[1] == .string) headerListRemove(obj, args[1].string);
    return .{ .value = args[0] };
}

pub fn ServerResponseHasHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len > 1 and args[1] == .string) {
        return .{ .value = .{ .boolean = headerListGet(obj, args[1].string) != null } };
    }
    return .{ .value = .{ .boolean = false } };
}

pub fn ServerResponseFlushHeaders(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    obj.properties.put("headersSent", .{ .boolean = true }) catch {};
    return .{ .value = args[0] };
}

fn appendResChunk(env: *Environment, obj: *Ast.ObjectValue, chunk: Value) void {
    const list = chunkList(env, obj) orelse return;
    const bytes = chunkBytes(env, chunk);
    const s = env.allocator.dupe(u8, bytes) catch return;
    if (bytes.len > 0) c_allocator.free(bytes);
    env.root().owned_strings.append(env.root().allocator, s) catch {};
    list.elements.append(env.allocator, .{ .string = s }) catch {};
}

pub fn ServerResponseWrite(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (boolProp(obj, "finished")) {
        if (args.len > 2 and evaluator.isCallableValue(args[2])) {
            const err = makeErrorWithCodeHttp(env, "write after end", "ERR_STREAM_WRITE_AFTER_END");
            _ = callFnHttp(args[2], &[_]Value{err}, env, args[0]) catch {};
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
        return .{ .value = .{ .boolean = false } };
    }
    if (args.len > 1) appendResChunk(env, obj, args[1]);
    obj.properties.put("headersSent", .{ .boolean = true }) catch {};
    if (args.len > 2 and evaluator.isCallableValue(args[2])) {
        _ = callFnHttp(args[2], &[_]Value{}, env, args[0]) catch {};
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return .{ .value = .{ .boolean = true } };
}

fn finalizeResponse(env: *Environment, obj: *Ast.ObjectValue) void {
    const state = serverStateOf(env, obj) orelse return;
    const status_i: i64 = blk: {
        const v = obj.properties.get("statusCode") orelse break :blk 200;
        break :blk switch (v) {
            .integer => |i| i,
            .float => |f| @intFromFloat(f),
            else => 200,
        };
    };
    const status: u16 = if (status_i < 100 or status_i > 999) 200 else @intCast(status_i);
    const reason_owned: []u8 = if (obj.properties.get("statusMessage")) |m| blk: {
        if (m == .string and m.string.len > 0) break :blk dupC(m.string);
        break :blk dupC(statusPhrase(status));
    } else dupC(statusPhrase(status));

    var resp_headers = std.ArrayList(Header).empty;
    if (obj.properties.get("@@hdrList")) |raw| {
        if (raw == .array) {
            for (raw.array.elements.items) |entry| {
                if (entry != .js_object) continue;
                const n = entry.js_object.properties.get("name") orelse continue;
                const v = entry.js_object.properties.get("value") orelse continue;
                if (n == .string and v == .string) {
                    resp_headers.append(c_allocator, .{ .name = dupC(n.string), .value = dupC(v.string) }) catch {};
                }
            }
        }
    }
    var body = std.ArrayList(u8).empty;
    if (obj.properties.get("@@resChunks")) |raw| {
        if (raw == .array) {
            for (raw.array.elements.items) |el| {
                if (el == .string) body.appendSlice(c_allocator, el.string) catch {};
            }
        }
    }
    const owned_headers = resp_headers.toOwnedSlice(c_allocator) catch &.{};
    const owned_body: []u8 = body.toOwnedSlice(c_allocator) catch @constCast(&.{});

    state.mutex.lockUncancelable(state.io);
    if (state.current) |pending| {
        if (!pending.responded) {
            pending.status = status;
            pending.reason = reason_owned;
            pending.resp_headers = owned_headers;
            pending.resp_body = owned_body;
            pending.responded = true;
            state.mutex.unlock(state.io);
            state.cond.signal(state.io);
            return;
        }
    }
    state.mutex.unlock(state.io);
    if (reason_owned.len > 0) c_allocator.free(reason_owned);
    freeHeaders(owned_headers);
    if (owned_body.len > 0) c_allocator.free(owned_body);
}

pub fn ServerResponseEnd(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = resReceiver(args, env) orelse return .{ .value = .{ .void = {} } };
    if (boolProp(obj, "finished")) return .{ .value = args[0] };
    var callback: Value = .{ .void = {} };
    if (args.len > 1 and !evaluator.isCallableValue(args[1])) {
        appendResChunk(env, obj, args[1]);
        if (args.len > 2 and evaluator.isCallableValue(args[2])) callback = args[2];
    } else if (args.len > 1 and evaluator.isCallableValue(args[1])) {
        callback = args[1];
    }
    obj.properties.put("headersSent", .{ .boolean = true }) catch {};
    obj.properties.put("finished", .{ .boolean = true }) catch {};
    finalizeResponse(env, obj);
    _ = evEmitHttp(&.{ args[0], .{ .string = "finish" } }, env);
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    if (evaluator.isCallableValue(callback)) {
        _ = callFnHttp(callback, &[_]Value{}, env, args[0]) catch {};
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return .{ .value = args[0] };
}

// --- Client ---

const ClientTarget = struct {
    protocol: []const u8,
    hostname: []u8,
    port: u16,
    path: []u8,
    method: []u8,
    headers: std.ArrayList(Header),
    is_https: bool,
};

fn clientTargetFromArgs(env: *Environment, args: []const Value, default_https: bool) ?ClientTarget {
    var target = ClientTarget{
        .protocol = if (default_https) "https:" else "http:",
        .hostname = dupC("localhost"),
        .port = if (default_https) 443 else 80,
        .path = dupC("/"),
        .method = dupC("GET"),
        .headers = .empty,
        .is_https = default_https,
    };
    var opts_obj: ?*Ast.ObjectValue = null;
    var url_str: ?[]const u8 = null;
    for (args) |a| {
        switch (a) {
            .string => url_str = a.string,
            .js_object => opts_obj = a.js_object,
            else => {},
        }
    }
    if (url_str) |u| {
        const uri = std.Uri.parse(u) catch return null;
        if (uri.scheme.len > 0) {
            const owned = dupC(uri.scheme);
            target.protocol = owned;
            target.is_https = std.mem.eql(u8, uri.scheme, "https");
        }
        if (uri.host) |h| {
            if (!h.isEmpty()) {
                const host_str: []const u8 = switch (h) {
                    .raw => |v| v,
                    .percent_encoded => |v| v,
                };
                const owned = dupC(host_str);
                target.hostname = owned;
            }
        }
        if (uri.port) |p| target.port = p else target.port = if (target.is_https) 443 else 80;
        // Rebuild path+query.
        var path_buf = std.ArrayList(u8).empty;
        defer path_buf.deinit(c_allocator);
        const pth_raw: []const u8 = switch (uri.path) {
            .raw => |v| v,
            .percent_encoded => |v| v,
        };
        const pth = if (pth_raw.len > 0) pth_raw else "/";
        path_buf.appendSlice(c_allocator, pth) catch {};
        if (uri.query) |q| {
            const qs: []const u8 = switch (q) {
                .raw => |v| v,
                .percent_encoded => |v| v,
            };
            path_buf.append(c_allocator, '?') catch {};
            path_buf.appendSlice(c_allocator, qs) catch {};
        }
        c_allocator.free(target.path);
        target.path = dupC(path_buf.items);
    }
    if (opts_obj) |o| {
        if (o.properties.get("protocol")) |v| {
            if (v == .string) {
                target.protocol = dupC(v.string);
                target.is_https = std.mem.eql(u8, v.string, "https:");
            }
        }
        if (o.properties.get("hostname")) |v| {
            if (v == .string) {
                c_allocator.free(target.hostname);
                target.hostname = dupC(v.string);
            }
        }
        if (o.properties.get("host")) |v| {
            if (v == .string) {
                // host may include :port
                if (std.mem.lastIndexOfScalar(u8, v.string, ':')) |colon| {
                    const hpart = v.string[0..colon];
                    const ppart = v.string[colon + 1 ..];
                    if (std.fmt.parseInt(u16, ppart, 10)) |p| {
                        c_allocator.free(target.hostname);
                        target.hostname = dupC(hpart);
                        target.port = p;
                    } else |_| {
                        c_allocator.free(target.hostname);
                        target.hostname = dupC(v.string);
                    }
                } else {
                    c_allocator.free(target.hostname);
                    target.hostname = dupC(v.string);
                }
            }
        }
        if (o.properties.get("port")) |v| {
            switch (v) {
                .integer => |i| target.port = @intCast(@max(i, 0)),
                .float => |f| target.port = @intFromFloat(@max(f, 0)),
                else => {},
            }
        }
        if (o.properties.get("path")) |v| {
            if (v == .string) {
                c_allocator.free(target.path);
                target.path = dupC(v.string);
            }
        }
        if (o.properties.get("method")) |v| {
            if (v == .string and v.string.len > 0) {
                c_allocator.free(target.method);
                target.method = dupC(v.string);
            }
        }
        if (o.properties.get("auth")) |v| {
            if (v == .string) {
                const enc_len = std.base64.standard.Encoder.calcSize(v.string.len);
                const enc_buf = c_allocator.alloc(u8, enc_len) catch return target;
                const b64 = std.base64.standard.Encoder.encode(enc_buf, v.string);
                defer c_allocator.free(enc_buf);
                const hv: []u8 = std.fmt.allocPrint(c_allocator, "Basic {s}", .{b64}) catch @constCast(&.{});
                target.headers.append(c_allocator, .{ .name = dupC("authorization"), .value = hv }) catch {};
            }
        }
        if (o.properties.get("headers")) |hv| {
            switch (hv) {
                .js_object => |ho| {
                    var it = ho.properties.iterator();
                    while (it.next()) |entry| {
                        if (entry.value_ptr.* != .string) continue;
                        if (std.mem.startsWith(u8, entry.key_ptr.*, "@@")) continue;
                        target.headers.append(c_allocator, .{ .name = dupC(entry.key_ptr.*), .value = dupC(entry.value_ptr.*.string) }) catch {};
                    }
                },
                .array => |arr| {
                    var i: usize = 0;
                    while (i + 1 < arr.elements.items.len) : (i += 2) {
                        const k = arr.elements.items[i];
                        const v = arr.elements.items[i + 1];
                        if (k == .string and v == .string) {
                            target.headers.append(c_allocator, .{ .name = dupC(k.string), .value = dupC(v.string) }) catch {};
                        }
                    }
                },
                else => {},
            }
        }
    }
    _ = env;
    return target;
}

fn freeClientTarget(t: *ClientTarget) void {
    c_allocator.free(t.hostname);
    c_allocator.free(t.path);
    c_allocator.free(t.method);
    for (t.headers.items) |h| {
        c_allocator.free(h.name);
        c_allocator.free(h.value);
    }
    t.headers.deinit(c_allocator);
}

const ClientOutcome = struct {
    status: u16,
    headers: []Header,
    body: []u8,
    version_major: u8 = 1,
    version_minor: u8 = 1,
};

fn doClientRequest(allocator: std.mem.Allocator, io: std.Io, target: *ClientTarget, body: []const u8) !ClientOutcome {
    var client: std.http.Client = .{ .allocator = allocator, .io = io };
    defer client.connection_pool.deinit(io);

    var uri_buf = std.ArrayList(u8).empty;
    defer uri_buf.deinit(allocator);
    const proto = std.mem.trimEnd(u8, target.protocol, ":");
    const has_port = (target.is_https and target.port != 443) or (!target.is_https and target.port != 80);
    if (has_port) {
        try uri_buf.print(allocator, "{s}://{s}:{d}{s}", .{ proto, target.hostname, target.port, target.path });
    } else {
        try uri_buf.print(allocator, "{s}://{s}{s}", .{ proto, target.hostname, target.path });
    }
    const uri = try std.Uri.parse(uri_buf.items);
    const method = std.meta.stringToEnum(std.http.Method, target.method) orelse .GET;
    var extra = std.ArrayList(std.http.Header).empty;
    defer extra.deinit(allocator);
    for (target.headers.items) |h| {
        try extra.append(allocator, .{ .name = h.name, .value = h.value });
    }
    var req = try client.request(method, uri, .{ .extra_headers = extra.items, .redirect_behavior = .unhandled });
    defer req.deinit();
    if (body.len > 0) {
        req.transfer_encoding = .{ .content_length = body.len };
        var bw = try req.sendBodyUnflushed(&.{});
        try bw.writer.writeAll(body);
        try bw.end();
        try req.connection.?.flush();
    } else {
        try req.sendBodiless();
    }
    const head_buf = try allocator.alloc(u8, 16 * 1024);
    defer allocator.free(head_buf);
    var response = try req.receiveHead(head_buf);
    const status: u16 = @intCast(@intFromEnum(response.head.status));
    var resp_headers = std.ArrayList(Header).empty;
    errdefer {
        for (resp_headers.items) |h| {
            c_allocator.free(h.name);
            c_allocator.free(h.value);
        }
        resp_headers.deinit(c_allocator);
    }
    var hit = response.head.iterateHeaders();
    while (hit.next()) |h| {
        try resp_headers.append(c_allocator, .{ .name = dupC(h.name), .value = dupC(h.value) });
    }
    var transfer_buffer: [64]u8 = undefined;
    const reader = response.reader(&transfer_buffer);
    const body_bytes = try reader.allocRemaining(c_allocator, std.Io.Limit.limited(32 * 1024 * 1024));
    return .{
        .status = status,
        .headers = try resp_headers.toOwnedSlice(c_allocator),
        .body = body_bytes,
    };
}

fn makeClientRequestObject(env: *Environment, target: ClientTarget, is_https_flag: bool) ?*Ast.ObjectValue {
    _ = is_https_flag;
    var nopts = [_]Value{.{ .void = {} }};
    const res = streamMod.WritableConstructor(&nopts, env);
    if (res != .value or res.value != .js_object) return null;
    const obj = res.value.js_object;
    // Keep @@type="NodeWritable" from the Writable base so stream
    // receiver checks (isStreamObject/writableSide) keep working.
    if (env.getBuiltinPrototype("ClientRequest")) |proto| obj.prototype = proto;
    // Store the parsed target for end().
    obj.properties.put("@@targetProtocol", .{ .string = target.protocol }) catch {};
    const hn = env.allocator.dupe(u8, target.hostname) catch return obj;
    env.root().owned_strings.append(env.root().allocator, hn) catch {};
    obj.properties.put("@@targetHost", .{ .string = hn }) catch {};
    obj.properties.put("@@targetPort", .{ .integer = target.port }) catch {};
    const hp = env.allocator.dupe(u8, target.path) catch return obj;
    env.root().owned_strings.append(env.root().allocator, hp) catch {};
    obj.properties.put("@@targetPath", .{ .string = hp }) catch {};
    const hm = env.allocator.dupe(u8, target.method) catch return obj;
    env.root().owned_strings.append(env.root().allocator, hm) catch {};
    obj.properties.put("@@targetMethod", .{ .string = hm }) catch {};
    obj.properties.put("@@targetHttps", .{ .boolean = target.is_https }) catch {};
    _ = headerListArray(env, obj);
    for (target.headers.items) |h| headerListSet(env, obj, h.name, h.value);
    _ = chunkList(env, obj);
    const write_stub = bindHttpHandler(env, "ClientRequest", "clientWrite", .{ .js_object = obj }, &.{.{ .js_object = obj }});
    obj.properties.put("_write", write_stub) catch {};
    const end_stub = evaluator.createBuiltinInstanceMethodStub(env, "ClientRequest", "clientEnd") catch return obj;
    obj.properties.put("end", end_stub) catch {};
    for ([_][]const u8{ "setHeader", "getHeader", "removeHeader", "hasHeader" }) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "ClientRequest", name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    return obj;
}

pub fn ClientWrite(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [req, req(bound), chunk, encoding, callback]
    if (args.len < 5 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = args[0].js_object;
    appendResChunk(env, obj, args[2]);
    if (evaluator.isCallableValue(args[4])) {
        _ = callFnHttp(args[4], &[_]Value{}, env, args[0]) catch {};
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return .{ .value = .{ .void = {} } };
}

const ClientState = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    done: bool = false,
    delivered: bool = false,
    outcome: ?ClientOutcome = null,
    error_code: []u8 = &.{},
    error_msg: []u8 = &.{},
    req_obj: ?*Ast.ObjectValue = null,
    callback: Value = .{ .void = {} },
    target: ClientTarget,
    body: []u8 = &.{},

    fn isActive(ptr: *anyopaque) bool {
        const state: *ClientState = @ptrCast(@alignCast(ptr));
        return !state.done;
    }

    fn closeState(ptr: *anyopaque) void {
        const state: *ClientState = @ptrCast(@alignCast(ptr));
        state.mutex.lockUncancelable(state.io);
        state.done = true;
        state.mutex.unlock(state.io);
    }
};

fn clientThreadMain(state: *ClientState) void {
    const outcome = doClientRequest(c_allocator, state.io, &state.target, state.body) catch |err| {
        const ename = @errorName(err);
        const code: []const u8 = if (std.mem.eql(u8, ename, "ConnectionRefused"))
            "ECONNREFUSED"
        else if (std.mem.eql(u8, ename, "ConnectionTimedOut"))
            "ETIMEDOUT"
        else
            "ERR_HTTP_REQUEST";
        state.mutex.lockUncancelable(state.io);
        state.error_code = dupC(code);
        state.error_msg = dupC(ename);
        state.done = true;
        state.mutex.unlock(state.io);
        freeClientTarget(&state.target);
        if (state.body.len > 0) c_allocator.free(state.body);
        return;
    };
    state.mutex.lockUncancelable(state.io);
    state.outcome = outcome;
    state.done = true;
    state.mutex.unlock(state.io);
    freeClientTarget(&state.target);
    if (state.body.len > 0) c_allocator.free(state.body);
}

fn pollClient(ptr: *anyopaque, env: *Environment) void {
    const state: *ClientState = @ptrCast(@alignCast(ptr));
    state.mutex.lockUncancelable(state.io);
    if (!state.done or state.delivered) {
        state.mutex.unlock(state.io);
        return;
    }
    state.delivered = true;
    const outcome = state.outcome;
    const err_code = state.error_code;
    const err_msg = state.error_msg;
    const req_obj = state.req_obj;
    const callback = state.callback;
    state.mutex.unlock(state.io);
    const req_val: Value = if (req_obj) |o| .{ .js_object = o } else .{ .void = {} };
    if (outcome) |oc| {
        const oc_mut = oc;
        defer {
            freeHeaders(oc_mut.headers);
            if (oc_mut.body.len > 0) c_allocator.free(oc_mut.body);
        }
        const res_obj = makeIncomingMessage(env, state.target.method, state.target.path, oc.version_major, oc.version_minor, oc.headers, oc.body) orelse {
            return;
        };
        res_obj.properties.put("statusCode", .{ .integer = oc.status }) catch {};
        const phrase = env.allocator.dupe(u8, statusPhrase(oc.status)) catch "";
        env.root().owned_strings.append(env.root().allocator, phrase) catch {};
        res_obj.properties.put("statusMessage", .{ .string = phrase }) catch {};
        if (req_obj) |_| {
            _ = evEmitHttp(&.{ req_val, .{ .string = "response" }, .{ .js_object = res_obj } }, env);
        }
        if (evaluator.isCallableValue(callback)) {
            _ = callFnHttp(callback, &[_]Value{}, env, req_val) catch {};
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
        return;
    }
    const err_val = makeErrorWithCodeHttp(env, err_msg, err_code);
    if (req_obj) |_| {
        _ = evEmitHttp(&.{ req_val, .{ .string = "error" }, err_val }, env);
    }
    if (evaluator.isCallableValue(callback)) {
        _ = callFnHttp(callback, &[_]Value{err_val}, env, req_val) catch {};
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
}

pub fn ClientEnd(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [req, chunk?, encoding?, callback?]
    if (args.len < 1 or args[0] != .js_object) return failHttp(env, "TypeError", "ClientRequest.end called on incompatible receiver");
    const obj = args[0].js_object;
    var callback: Value = .{ .void = {} };
    if (args.len > 1 and !evaluator.isCallableValue(args[1])) {
        // Write the final chunk through the normal writable machinery.
        var wargs = std.ArrayList(Value).empty;
        defer wargs.deinit(env.allocator);
        wargs.append(env.allocator, args[0]) catch {};
        wargs.append(env.allocator, args[1]) catch {};
        if (args.len > 2 and args[2] == .string) wargs.append(env.allocator, args[2]) catch {};
        _ = streamMod.WritableWrite(wargs.items, env);
        if (env.throw_hit) return .{ .value = .{ .void = {} } };
        if (args.len > 2 and evaluator.isCallableValue(args[2])) callback = args[2];
    } else if (args.len > 1 and evaluator.isCallableValue(args[1])) {
        callback = args[1];
    }
    // Gather body.
    var body = std.ArrayList(u8).empty;
    defer body.deinit(c_allocator);
    if (obj.properties.get("@@resChunks")) |raw| {
        if (raw == .array) {
            for (raw.array.elements.items) |el| {
                if (el == .string) body.appendSlice(c_allocator, el.string) catch {};
            }
        }
    }
    const owned_body: []u8 = body.toOwnedSlice(c_allocator) catch @constCast(&.{});
    var target = ClientTarget{
        .protocol = propStringOf(obj, "@@targetProtocol") orelse "http:",
        .hostname = dupC(propStringOf(obj, "@@targetHost") orelse "localhost"),
        .port = @intCast(@max(intPropOf(obj, "@@targetPort", 80), 0)),
        .path = dupC(propStringOf(obj, "@@targetPath") orelse "/"),
        .method = dupC(propStringOf(obj, "@@targetMethod") orelse "GET"),
        .headers = .empty,
        .is_https = boolPropOf(obj, "@@targetHttps"),
    };
    if (obj.properties.get("@@hdrList")) |raw| {
        if (raw == .array) {
            for (raw.array.elements.items) |entry| {
                if (entry != .js_object) continue;
                const n = entry.js_object.properties.get("name") orelse continue;
                const v = entry.js_object.properties.get("value") orelse continue;
                if (n == .string and v == .string) {
                    target.headers.append(c_allocator, .{ .name = dupC(n.string), .value = dupC(v.string) }) catch {};
                }
            }
        }
    }
    const state = c_allocator.create(ClientState) catch return .{ .value = args[0] };
    state.* = .{
        .io = env.io orelse std.Io.Threaded.global_single_threaded.io(),
        .req_obj = obj,
        .callback = callback,
        .target = target,
        .body = owned_body,
    };
    const root = env.root();
    root.poll_handles.append(root.allocator, .{
        .ptr = state,
        .poll = pollClient,
        .is_active = ClientState.isActive,
        .close = ClientState.closeState,
    }) catch {};
    const thread = std.Thread.spawn(.{}, clientThreadMain, .{state}) catch {
        state.mutex.lockUncancelable(state.io);
        state.error_code = dupC("ERR_HTTP_REQUEST");
        state.error_msg = dupC("failed to start client thread");
        state.done = true;
        state.mutex.unlock(state.io);
        return .{ .value = args[0] };
    };
    thread.detach();
    return .{ .value = args[0] };
}

fn propStringOf(obj: *Ast.ObjectValue, key: []const u8) ?[]const u8 {
    const v = obj.properties.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn intPropOf(obj: *Ast.ObjectValue, key: []const u8, default: i64) i64 {
    const v = obj.properties.get(key) orelse return default;
    return switch (v) {
        .integer => |i| i,
        else => default,
    };
}

fn boolPropOf(obj: *Ast.ObjectValue, key: []const u8) bool {
    const v = obj.properties.get(key) orelse return false;
    return v == .boolean and v.boolean;
}

pub fn ClientRequestSetHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 3 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    if (args[1] == .string and args[2] == .string) headerListSet(env, args[0].js_object, args[1].string, args[2].string);
    return .{ .value = args[0] };
}

pub fn ClientRequestGetHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    if (args[1] == .string) {
        if (headerListGet(args[0].js_object, args[1].string)) |v| return .{ .value = .{ .string = @constCast(v) } };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn ClientRequestRemoveHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    if (args.len < 2 or args[0] != .js_object) return .{ .value = args[0] };
    if (args[1] == .string) headerListRemove(args[0].js_object, args[1].string);
    return .{ .value = args[0] };
}

pub fn ClientRequestHasHeader(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .boolean = false } };
    if (args[1] == .string) return .{ .value = .{ .boolean = headerListGet(args[0].js_object, args[1].string) != null } };
    return .{ .value = .{ .boolean = false } };
}

fn makeClientRequest(env: *Environment, args: []const Value, default_https: bool) ?*Ast.ObjectValue {
    var target = clientTargetFromArgs(env, args, default_https) orelse return null;
    defer freeClientTarget(&target);
    return makeClientRequestObject(env, target, default_https);
}

fn registerResponseCallback(env: *Environment, args: []const Value, req_obj: *Ast.ObjectValue) void {
    for (args) |a| {
        if (evaluator.isCallableValue(a)) {
            _ = evOnceHttp(&.{ .{ .js_object = req_obj }, .{ .string = "response" }, a }, env);
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
            return;
        }
    }
}

/// Bound module functions receive [isHttps, ...userArgs].
pub fn ModuleRequest(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1) return failHttp(env, "TypeError", "http.request requires options");
    const is_https = args[0] == .boolean and args[0].boolean;
    const rest = args[1..];
    const req_obj = makeClientRequest(env, rest, is_https) orelse return failHttp(env, "TypeError", "Invalid URL");
    registerResponseCallback(env, rest, req_obj);
    return .{ .value = .{ .js_object = req_obj } };
}

pub fn ModuleGet(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1) return failHttp(env, "TypeError", "http.get requires options");
    const is_https = args[0] == .boolean and args[0].boolean;
    const rest = args[1..];
    const req_obj = makeClientRequest(env, rest, is_https) orelse return failHttp(env, "TypeError", "Invalid URL");
    registerResponseCallback(env, rest, req_obj);
    var end_args = [_]Value{.{ .js_object = req_obj }};
    _ = ClientEnd(&end_args, env);
    return .{ .value = .{ .js_object = req_obj } };
}

pub fn ModuleCreateServer(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [isHttps, handler?]
    var handler: Value = .{ .void = {} };
    for (args[1..]) |a| {
        if (evaluator.isCallableValue(a)) {
            handler = a;
            break;
        }
    }
    const obj = makeServerObject(env, handler) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

const SERVER_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = HttpServerConstructor },
    .{ .name = "listen", .func = ServerListen },
    .{ .name = "close", .func = ServerClose },
    .{ .name = "address", .func = ServerAddress },
    .{ .name = "emitListening", .func = ServerEmitListening },
    .{ .name = "emitClose", .func = ServerEmitClose },
    .{ .name = "on", .func = events.On },
    .{ .name = "addListener", .func = events.AddListener },
    .{ .name = "once", .func = events.Once },
    .{ .name = "off", .func = events.Off },
    .{ .name = "removeListener", .func = events.RemoveListener },
    .{ .name = "removeAllListeners", .func = events.RemoveAllListeners },
    .{ .name = "emit", .func = events.Emit },
    .{ .name = "listeners", .func = events.Listeners },
    .{ .name = "rawListeners", .func = events.RawListeners },
    .{ .name = "listenerCount", .func = events.ListenerCount },
    .{ .name = "eventNames", .func = events.EventNames },
    .{ .name = "setMaxListeners", .func = events.SetMaxListeners },
    .{ .name = "getMaxListeners", .func = events.GetMaxListeners },
};

pub const SERVER_OBJECT = Types.BuiltinObjectImpl{
    .name = "Server",
    .methods = &SERVER_METHODS,
    .properties = &.{},
    .statics = &.{
        .{ .name = "createServer", .func = ModuleCreateServer },
        .{ .name = "request", .func = ModuleRequest },
        .{ .name = "get", .func = ModuleGet },
    },
};

const SERVERRESPONSE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "writeHead", .func = ServerResponseWriteHead },
    .{ .name = "setHeader", .func = ServerResponseSetHeader },
    .{ .name = "getHeader", .func = ServerResponseGetHeader },
    .{ .name = "removeHeader", .func = ServerResponseRemoveHeader },
    .{ .name = "hasHeader", .func = ServerResponseHasHeader },
    .{ .name = "write", .func = ServerResponseWrite },
    .{ .name = "end", .func = ServerResponseEnd },
    .{ .name = "flushHeaders", .func = ServerResponseFlushHeaders },
    .{ .name = "on", .func = events.On },
    .{ .name = "addListener", .func = events.AddListener },
    .{ .name = "once", .func = events.Once },
    .{ .name = "off", .func = events.Off },
    .{ .name = "removeListener", .func = events.RemoveListener },
    .{ .name = "removeAllListeners", .func = events.RemoveAllListeners },
    .{ .name = "emit", .func = events.Emit },
    .{ .name = "listeners", .func = events.Listeners },
    .{ .name = "rawListeners", .func = events.RawListeners },
    .{ .name = "listenerCount", .func = events.ListenerCount },
    .{ .name = "eventNames", .func = events.EventNames },
    .{ .name = "setMaxListeners", .func = events.SetMaxListeners },
    .{ .name = "getMaxListeners", .func = events.GetMaxListeners },
};

pub const SERVERRESPONSE_OBJECT = Types.BuiltinObjectImpl{
    .name = "ServerResponse",
    .methods = &SERVERRESPONSE_METHODS,
    .properties = &.{},
};

const CLIENTREQUEST_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "clientWrite", .func = ClientWrite },
    .{ .name = "clientEnd", .func = ClientEnd },
    .{ .name = "setHeader", .func = ClientRequestSetHeader },
    .{ .name = "getHeader", .func = ClientRequestGetHeader },
    .{ .name = "removeHeader", .func = ClientRequestRemoveHeader },
    .{ .name = "hasHeader", .func = ClientRequestHasHeader },
    .{ .name = "write", .func = streamMod.WritableWrite },
    .{ .name = "end", .func = ClientEnd },
    .{ .name = "cork", .func = streamMod.WritableCork },
    .{ .name = "uncork", .func = streamMod.WritableUncork },
    .{ .name = "destroy", .func = streamMod.StreamDestroy },
    .{ .name = "writeCallback", .func = streamMod.WritableWriteCallback },
    .{ .name = "on", .func = streamMod.StreamOn },
    .{ .name = "addListener", .func = streamMod.StreamAddListener },
    .{ .name = "once", .func = streamMod.StreamOnce },
    .{ .name = "off", .func = events.Off },
    .{ .name = "removeListener", .func = events.RemoveListener },
    .{ .name = "removeAllListeners", .func = events.RemoveAllListeners },
    .{ .name = "emit", .func = events.Emit },
    .{ .name = "listeners", .func = events.Listeners },
    .{ .name = "rawListeners", .func = events.RawListeners },
    .{ .name = "listenerCount", .func = events.ListenerCount },
    .{ .name = "eventNames", .func = events.EventNames },
    .{ .name = "setMaxListeners", .func = events.SetMaxListeners },
    .{ .name = "getMaxListeners", .func = events.GetMaxListeners },
};

pub const CLIENTREQUEST_OBJECT = Types.BuiltinObjectImpl{
    .name = "ClientRequest",
    .methods = &CLIENTREQUEST_METHODS,
    .properties = &.{},
};

pub const INCOMINGMESSAGE_OBJECT = Types.BuiltinObjectImpl{
    .name = "IncomingMessage",
    .methods = &.{},
    .properties = &.{},
};

fn statusCodesObject(env: *Environment) ?*Ast.ObjectValue {
    const obj = Ast.ObjectValue.init(env.allocator) catch return null;
    env.root().objects.append(env.root().allocator, obj) catch {
        obj.deinit();
        return null;
    };
    const codes = [_]u16{ 100, 101, 200, 201, 202, 204, 301, 302, 304, 307, 308, 400, 401, 402, 403, 404, 405, 408, 409, 410, 411, 413, 414, 415, 418, 422, 425, 426, 429, 431, 500, 501, 502, 503, 504 };
    for (codes) |code| {
        var key_buf: [8]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "{d}", .{code}) catch continue;
        const phrase = statusPhrase(code);
        const owned_k = env.allocator.dupe(u8, key) catch continue;
        env.root().owned_strings.append(env.root().allocator, owned_k) catch {};
        const owned_v = env.allocator.dupe(u8, phrase) catch continue;
        env.root().owned_strings.append(env.root().allocator, owned_v) catch {};
        obj.properties.put(owned_k, .{ .string = owned_v }) catch {};
        obj.properties.put(owned_v, .{ .integer = code }) catch {};
    }
    return obj;
}

fn makeModule(env: *Environment, is_https: bool) !Value {
    const root = env.root();
    const obj = try Ast.ObjectValue.initWithProto(root.allocator, root.objectPrototype());
    try root.objects.append(root.allocator, obj);
    const flag: Value = .{ .boolean = is_https };
    const cs = evaluator.createBuiltinMethodStub(env, "Server", "createServer") catch return error.OutOfMemory;
    const cs_val: Value = .{ .js_object = cs.js_object };
    _ = cs_val;
    const create_bound = functionMod.makeBoundFunction(env, cs, .{ .void = {} }, &.{flag});
    create_bound.properties.put("@@callable", .{ .boolean = true }) catch {};
    obj.properties.put("createServer", .{ .js_object = create_bound }) catch {};
    const req_stub = evaluator.createBuiltinMethodStub(env, "Server", "request") catch return error.OutOfMemory;
    const req_bound = functionMod.makeBoundFunction(env, req_stub, .{ .void = {} }, &.{flag});
    req_bound.properties.put("@@callable", .{ .boolean = true }) catch {};
    obj.properties.put("request", .{ .js_object = req_bound }) catch {};
    const get_stub = evaluator.createBuiltinMethodStub(env, "Server", "get") catch return error.OutOfMemory;
    const get_bound = functionMod.makeBoundFunction(env, get_stub, .{ .void = {} }, &.{flag});
    get_bound.properties.put("@@callable", .{ .boolean = true }) catch {};
    obj.properties.put("get", .{ .js_object = get_bound }) catch {};
    obj.properties.put("Server", .{ .object = @ptrCast(@alignCast(&SERVER_OBJECT)) }) catch {};
    obj.properties.put("ClientRequest", .{ .object = @ptrCast(@alignCast(&CLIENTREQUEST_OBJECT)) }) catch {};
    obj.properties.put("IncomingMessage", .{ .object = @ptrCast(@alignCast(&INCOMINGMESSAGE_OBJECT)) }) catch {};
    obj.properties.put("ServerResponse", .{ .object = @ptrCast(@alignCast(&SERVERRESPONSE_OBJECT)) }) catch {};
    const agent = try Ast.ObjectValue.initWithProto(root.allocator, root.objectPrototype());
    try root.objects.append(root.allocator, agent);
    agent.properties.put("keepAlive", .{ .boolean = false }) catch {};
    obj.properties.put("globalAgent", .{ .js_object = agent }) catch {};
    obj.properties.put("Agent", .{ .js_object = agent }) catch {};
    const methods = Ast.ArrayObject.init(root.allocator) catch return .{ .js_object = obj };
    root.arrays.append(root.allocator, methods) catch {};
    for ([_][]const u8{ "ACL", "BIND", "CHECKOUT", "CONNECT", "COPY", "DELETE", "GET", "HEAD", "LINK", "LOCK", "M-SEARCH", "MERGE", "MKACTIVITY", "MKCALENDAR", "MKCOL", "MOVE", "NOTIFY", "OPTIONS", "PATCH", "POST", "PROPFIND", "PROPPATCH", "PURGE", "PUT", "REBIND", "REPORT", "SEARCH", "SOURCE", "SUBSCRIBE", "TRACE", "UNBIND", "UNLINK", "UNLOCK", "UNSUBSCRIBE" }) |m| {
        methods.elements.append(root.allocator, .{ .string = @constCast(m) }) catch {};
    }
    obj.properties.put("METHODS", .{ .array = methods }) catch {};
    if (statusCodesObject(env)) |sc| obj.properties.put("STATUS_CODES", .{ .js_object = sc }) catch {};
    return .{ .js_object = obj };
}

pub fn makeHttpModule(env: *Environment) !Value {
    return makeModule(env, false);
}

pub fn makeHttpsModule(env: *Environment) !Value {
    return makeModule(env, true);
}
