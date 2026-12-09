//! Node.js `stream` module: Readable / Writable / Duplex / Transform /
//! PassThrough plus pipeline, finished, compose and async iteration.
//!
//! Instances are EventEmitter objects (see events.zig) with stream
//! state in `@@`-prefixed properties and per-class method stubs as own
//! properties. Internal cross-callbacks (write completion, pipe
//! handlers, async-iterator resolvers) are bound builtin stubs whose
//! bound arguments carry the context objects.

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const Environment = Types.Environment;
const Value = Types.Value;
const evaluator = @import("../evaluator.zig");
const events = @import("events.zig");
const functionMod = @import("function/function.zig");
const promiseMod = @import("promise/promise.zig");
const errorMod = @import("error.zig");
const eventLoop = @import("../event_loop.zig");
const typedArrayMod = @import("typedarray.zig");
const throwError = errorMod.throwError;

fn callFn(fn_val: Value, args: []const Value, env: *Environment, this_val: ?Value) anyerror!Value {
    return evaluator.callFunctionValue(fn_val, @constCast(args), env, this_val);
}

fn evOn(args: []const Value, env: *Environment) Types.BuiltinResult {
    return events.On(@constCast(args), env);
}

fn evOnce(args: []const Value, env: *Environment) Types.BuiltinResult {
    return events.Once(@constCast(args), env);
}

fn evOff(args: []const Value, env: *Environment) Types.BuiltinResult {
    return events.Off(@constCast(args), env);
}

fn evListeners(args: []const Value, env: *Environment) Types.BuiltinResult {
    return events.Listeners(@constCast(args), env);
}

var default_hwm: i64 = 65536;

const TAG_STREAM = "NodeStream";
const TAG_READABLE = "NodeReadable";
const TAG_WRITABLE = "NodeWritable";
const TAG_DUPLEX = "NodeDuplex";
const TAG_TRANSFORM = "NodeTransform";
const TAG_PASSTHROUGH = "NodePassThrough";

fn isStreamObject(value: Value) bool {
    if (value != .js_object) return false;
    const tag = value.js_object.properties.get("@@type") orelse return false;
    if (tag != .string) return false;
    const t = tag.string;
    return std.mem.eql(u8, t, TAG_STREAM) or std.mem.eql(u8, t, TAG_READABLE) or
        std.mem.eql(u8, t, TAG_WRITABLE) or std.mem.eql(u8, t, TAG_DUPLEX) or
        std.mem.eql(u8, t, TAG_TRANSFORM) or std.mem.eql(u8, t, TAG_PASSTHROUGH) or
        std.mem.eql(u8, t, "NodeClientRequest");
}

fn receiverOf(args: []Value, env: *Environment) ?*Ast.ObjectValue {
    if (args.len == 0 or !isStreamObject(args[0])) {
        _ = throwError(env, "TypeError", .{ .string = "Stream method called on incompatible receiver" });
        return null;
    }
    return args[0].js_object;
}

fn propBool(obj: *Ast.ObjectValue, key: []const u8, default: bool) bool {
    const v = obj.properties.get(key) orelse return default;
    return switch (v) {
        .boolean => |b| b,
        else => default,
    };
}

fn setBool(obj: *Ast.ObjectValue, key: []const u8, v: bool) void {
    obj.properties.put(key, .{ .boolean = v }) catch {};
}

fn propInt(obj: *Ast.ObjectValue, key: []const u8, default: i64) i64 {
    const v = obj.properties.get(key) orelse return default;
    return switch (v) {
        .integer => |i| i,
        else => default,
    };
}

fn propString(obj: *Ast.ObjectValue, key: []const u8) ?[]const u8 {
    const v = obj.properties.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn ensureArray(env: *Environment, obj: *Ast.ObjectValue, key: []const u8) ?*Ast.ArrayObject {
    if (obj.properties.get(key)) |raw| {
        if (raw == .array) return raw.array;
    }
    const arr = Ast.ArrayObject.init(env.allocator) catch return null;
    env.root().arrays.append(env.root().allocator, arr) catch {
        arr.deinit();
        return null;
    };
    obj.properties.put(key, .{ .array = arr }) catch {};
    return arr;
}

fn makeErrorValue(env: *Environment, message: []const u8) Value {
    _ = throwError(env, "Error", .{ .string = message });
    const err = env.throw_value;
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    return err;
}

fn makeErrorWithCode(env: *Environment, message: []const u8, code: []const u8) Value {
    const err = makeErrorValue(env, message);
    if (err == .js_object) err.js_object.properties.put("code", .{ .string = code }) catch {};
    return err;
}

fn emit(env: *Environment, obj: *Ast.ObjectValue, name: []const u8, payload: []const Value) void {
    var args = std.ArrayList(Value).empty;
    defer args.deinit(env.allocator);
    args.append(env.allocator, .{ .js_object = obj }) catch return;
    args.append(env.allocator, .{ .string = name }) catch return;
    for (payload) |p| args.append(env.allocator, p) catch return;
    _ = events.Emit(args.items, env);
}

fn hasListeners(env: *Environment, obj: *Ast.ObjectValue, name: []const u8) bool {
    const res = evListeners(&.{ .{ .js_object = obj }, .{ .string = name } }, env);
    if (res == .value and res.value == .array) return res.value.array.elements.items.len > 0;
    return false;
}

fn findMethod(obj: *Ast.ObjectValue, name: []const u8) ?Value {
    var cur: ?*Ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get(name)) |v| {
            if (v == .js_object) {
                if (v.js_object.properties.get("@@native")) |native| {
                    if (native == .string and std.mem.eql(u8, native.string, "Accessor")) return null;
                }
            }
            return v;
        }
        cur = o.prototype;
    }
    return null;
}

fn callNamedMethod(env: *Environment, obj: *Ast.ObjectValue, name: []const u8, args: []const Value) ?Value {
    const method = findMethod(obj, name) orelse return null;
    if (!evaluator.isCallableValue(method)) return null;
    return callFn(method, @constCast(args), env, .{ .js_object = obj }) catch null;
}

fn byteLenOf(chunk: Value) usize {
    return switch (chunk) {
        .string => |s| s.len,
        .array => |a| a.elements.items.len,
        .js_object => |o| blk: {
            if (typedArrayMod.rawBytes(chunk)) |raw| break :blk raw.len;
            if (o.properties.get("@@bytes")) |bytes| {
                if (bytes == .array) break :blk bytes.array.elements.items.len;
            }
            if (o.properties.get("length")) |len| {
                if (len == .integer and len.integer > 0) break :blk @intCast(len.integer);
            }
            break :blk 1;
        },
        else => 1,
    };
}

fn readableSide(obj: *Ast.ObjectValue) bool {
    const tag = propString(obj, "@@type") orelse return false;
    return std.mem.eql(u8, tag, TAG_READABLE) or std.mem.eql(u8, tag, TAG_DUPLEX) or
        std.mem.eql(u8, tag, TAG_TRANSFORM) or std.mem.eql(u8, tag, TAG_PASSTHROUGH) or
        std.mem.eql(u8, tag, TAG_STREAM);
}

fn writableSide(obj: *Ast.ObjectValue) bool {
    const tag = propString(obj, "@@type") orelse return false;
    return std.mem.eql(u8, tag, TAG_WRITABLE) or std.mem.eql(u8, tag, TAG_DUPLEX) or
        std.mem.eql(u8, tag, TAG_TRANSFORM) or std.mem.eql(u8, tag, TAG_PASSTHROUGH) or
        std.mem.eql(u8, tag, TAG_STREAM);
}

fn isTransformTag(obj: *Ast.ObjectValue) bool {
    const tag = propString(obj, "@@type") orelse return false;
    return std.mem.eql(u8, tag, TAG_TRANSFORM) or std.mem.eql(u8, tag, TAG_PASSTHROUGH);
}

fn isDestroyed(obj: *Ast.ObjectValue) bool {
    return propBool(obj, "@@destroyed", false);
}

fn bufferedBytes(env: *Environment, obj: *Ast.ObjectValue, readable: bool) usize {
    const arr = ensureArray(env, obj, if (readable) "@@readableBuffer" else "@@writableBuffer") orelse return 0;
    var total: usize = 0;
    if (readable) {
        for (arr.elements.items) |chunk| {
            if (chunk != .hole) total += byteLenOf(chunk);
        }
    } else {
        for (arr.elements.items) |item| {
            if (item == .js_object) {
                if (item.js_object.properties.get("chunk")) |chunk| total += byteLenOf(chunk);
            }
        }
    }
    return total;
}

fn iterResult(env: *Environment, value: Value, done: bool) Value {
    const obj = Ast.ObjectValue.init(env.allocator) catch return .{ .void = {} };
    env.root().objects.append(env.root().allocator, obj) catch {
        obj.deinit();
        return .{ .void = {} };
    };
    obj.properties.put("value", value) catch {};
    obj.properties.put("done", .{ .boolean = done }) catch {};
    return .{ .js_object = obj };
}

fn popPending(env: *Environment, obj: *Ast.ObjectValue) ?*Ast.ObjectValue {
    const arr = ensureArray(env, obj, "@@asyncPending") orelse return null;
    if (arr.elements.items.len == 0) return null;
    const holder = arr.elements.orderedRemove(0);
    return if (holder == .js_object) holder.js_object else null;
}

fn resolvePendingChunk(env: *Environment, obj: *Ast.ObjectValue, chunk: Value) bool {
    const holder = popPending(env, obj) orelse return false;
    const promise = holder.properties.get("promise") orelse return true;
    if (promise == .js_object) {
        promiseMod.resolvePromise(env, promise.js_object, iterResult(env, dataValueFor(env, obj, chunk), false));
    }
    return true;
}

fn resolvePendingDone(env: *Environment, obj: *Ast.ObjectValue) void {
    while (popPending(env, obj)) |holder| {
        const promise = holder.properties.get("promise") orelse continue;
        if (promise == .js_object) {
            promiseMod.resolvePromise(env, promise.js_object, iterResult(env, .{ .void = {} }, true));
        }
    }
}

fn rejectPending(env: *Environment, obj: *Ast.ObjectValue, err: Value) void {
    while (popPending(env, obj)) |holder| {
        const promise = holder.properties.get("promise") orelse continue;
        if (promise == .js_object) promiseMod.rejectPromise(promise.js_object, err);
    }
}

fn maybeEmitClose(env: *Environment, obj: *Ast.ObjectValue) void {
    if (propBool(obj, "@@closeEmitted", false)) return;
    const readable_done = !readableSide(obj) or propBool(obj, "@@endEmitted", false) or isDestroyed(obj);
    const writable_done = !writableSide(obj) or propBool(obj, "@@finished", false) or isDestroyed(obj);
    if (readable_done and writable_done) {
        setBool(obj, "@@closeEmitted", true);
        emit(env, obj, "close", &.{});
    }
}

fn destroyStream(env: *Environment, obj: *Ast.ObjectValue, err: ?Value) void {
    if (isDestroyed(obj)) return;
    setBool(obj, "@@destroyed", true);
    setBool(obj, "@@writing", false);
    if (ensureArray(env, obj, "@@readableBuffer")) |arr| arr.elements.shrinkRetainingCapacity(0);
    if (ensureArray(env, obj, "@@writableBuffer")) |arr| arr.elements.shrinkRetainingCapacity(0);
    const effective_err: Value = err orelse makeErrorWithCode(env, "Stream was prematurely closed", "ERR_STREAM_PREMATURE_CLOSE");
    rejectPending(env, obj, effective_err);
    if (err != null) {
        obj.properties.put("@@error", err.?) catch {};
        emit(env, obj, "error", &.{err.?});
        if (env.throw_hit) return;
    }
    maybeEmitClose(env, obj);
}

fn dataValueFor(env: *Environment, obj: *Ast.ObjectValue, chunk: Value) Value {
    const encoding = propString(obj, "@@encoding") orelse return chunk;
    _ = encoding;
    if (chunk == .string) return chunk;
    // Bytes-like chunks become strings under an encoding.
    var bytes = std.ArrayList(u8).empty;
    defer bytes.deinit(env.allocator);
    switch (chunk) {
        .array => |arr| {
            for (arr.elements.items) |el| {
                if (el == .integer and el.integer >= 0 and el.integer <= 255) {
                    bytes.append(env.allocator, @intCast(el.integer)) catch {};
                }
            }
        },
        .js_object => |o| {
            if (typedArrayMod.rawBytes(chunk)) |raw| {
                bytes.appendSlice(env.allocator, raw) catch {};
            } else if (o.properties.get("@@bytes")) |raw| {
                if (raw == .array) {
                    for (raw.array.elements.items) |el| {
                        if (el == .integer and el.integer >= 0 and el.integer <= 255) {
                            bytes.append(env.allocator, @intCast(el.integer)) catch {};
                        }
                    }
                }
            }
        },
        else => return chunk,
    }
    if (bytes.items.len == 0) return .{ .string = "" };
    const owned = env.allocator.dupe(u8, bytes.items) catch return chunk;
    env.root().owned_strings.append(env.root().allocator, owned) catch {};
    return .{ .string = owned };
}

/// Flowing-mode emission is deferred to a microtask (like Node):
/// data pushed synchronously is emitted after the current turn, so
/// consumers attaching in the same turn (async iterators, pipes)
/// never lose chunks.
fn scheduleDrain(env: *Environment, obj: *Ast.ObjectValue) void {
    if (propBool(obj, "@@drainScheduled", false)) return;
    setBool(obj, "@@drainScheduled", true);
    const cb = bindHandler(env, "drainMicrotask", .{ .js_object = obj }, &.{.{ .js_object = obj }});
    eventLoop.enqueueMicrotask(env, cb);
}

pub fn DrainMicrotask(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = args[0].js_object;
    setBool(obj, "@@drainScheduled", false);
    drainReadable(env, obj);
    return .{ .value = .{ .void = {} } };
}

fn drainReadable(env: *Environment, obj: *Ast.ObjectValue) void {
    const queue = ensureArray(env, obj, "@@readableBuffer") orelse return;
    while (propBool(obj, "@@flowing", false) and queue.elements.items.len > 0 and !isDestroyed(obj)) {
        const chunk = queue.elements.orderedRemove(0);
        if (chunk == .hole) continue;
        setBool(obj, "@@disturbed", true);
        emit(env, obj, "data", &.{dataValueFor(env, obj, chunk)});
        if (env.throw_hit) return;
    }
    if (queue.elements.items.len == 0 and propBool(obj, "@@flowing", false)) {
        if (propBool(obj, "@@ended", false)) {
            if (!propBool(obj, "@@endEmitted", false)) {
                setBool(obj, "@@endEmitted", true);
                emit(env, obj, "end", &.{});
                if (env.throw_hit) return;
                maybeEmitClose(env, obj);
            }
        } else {
            maybeRead(env, obj);
        }
    }
}

fn maybeRead(env: *Environment, obj: *Ast.ObjectValue) void {
    if (isDestroyed(obj) or propBool(obj, "@@ended", false)) return;
    if (propBool(obj, "@@reading", false)) return;
    const queue = ensureArray(env, obj, "@@readableBuffer") orelse return;
    if (queue.elements.items.len > 0) return;
    const hwm = propInt(obj, "@@hwmR", 16384);
    const read_fn = findMethod(obj, "_read") orelse return;
    if (!evaluator.isCallableValue(read_fn)) return;
    setBool(obj, "@@reading", true);
    defer setBool(obj, "@@reading", false);
    if (callFn(read_fn, &[_]Value{.{ .integer = hwm }}, env, .{ .js_object = obj })) |_| {} else |_| {
        if (env.throw_hit) {
            const err = env.throw_value;
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
            destroyStream(env, obj, if (err == .void) null else err);
        }
    }
}

fn pushChunkInternal(env: *Environment, obj: *Ast.ObjectValue, chunk: Value) bool {
    if (isDestroyed(obj)) return false;
    if (obj.properties.contains("@@error")) return false;
    const hwm: usize = @intCast(@max(propInt(obj, "@@hwmR", 16384), 0));
    if (chunk == .null) {
        if (propBool(obj, "@@ended", false)) return false;
        setBool(obj, "@@ended", true);
        resolvePendingDone(env, obj);
        if (propBool(obj, "@@flowing", false)) drainReadable(env, obj);
        return false;
    }
    setBool(obj, "@@disturbed", true);
    if (resolvePendingChunk(env, obj, chunk)) return true;
    const queue = ensureArray(env, obj, "@@readableBuffer") orelse return false;
    queue.elements.append(env.allocator, chunk) catch return false;
    if (propBool(obj, "@@flowing", false)) drainReadable(env, obj);
    return bufferedBytes(env, obj, true) < hwm;
}

fn pauseStream(env: *Environment, obj: *Ast.ObjectValue) void {
    if (propBool(obj, "@@flowing", false)) {
        setBool(obj, "@@flowing", false);
        emit(env, obj, "pause", &.{});
    }
}

fn resumeStream(env: *Environment, obj: *Ast.ObjectValue) void {
    if (isDestroyed(obj)) return;
    if (!propBool(obj, "@@flowing", false)) {
        setBool(obj, "@@flowing", true);
        scheduleDrain(env, obj);
    }
}

fn bindHandler(env: *Environment, method: []const u8, bound_this: Value, bound_args: []const Value) Value {
    const stub = evaluator.createBuiltinInstanceMethodStub(env, "Readable", method) catch return .{ .void = {} };
    const bound = functionMod.makeBoundFunction(env, stub, bound_this, bound_args);
    // events.On/addListenerImpl gate on isCallableValue, which requires
    // an @@callable marker on js_objects (bound wrappers lack one).
    bound.properties.put("@@callable", .{ .boolean = true }) catch {};
    return .{ .js_object = bound };
}

fn removeListener(env: *Environment, obj: *Ast.ObjectValue, event: []const u8, handler: Value) void {
    _ = evOff(&.{ .{ .js_object = obj }, .{ .string = event }, handler }, env);
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
}

fn unpipeInternal(env: *Environment, obj: *Ast.ObjectValue, dest: ?*Ast.ObjectValue) void {
    const pipes = ensureArray(env, obj, "@@pipes") orelse return;
    var i: usize = pipes.elements.items.len;
    while (i > 0) {
        i -= 1;
        const rec = pipes.elements.items[i];
        if (rec != .js_object) continue;
        const rec_dest = rec.js_object.properties.get("dest") orelse continue;
        if (dest) |d| {
            if (rec_dest != .js_object or rec_dest.js_object != d) continue;
        }
        if (rec.js_object.properties.get("dataHandler")) |h| removeListener(env, obj, "data", h);
        if (rec.js_object.properties.get("endHandler")) |h| removeListener(env, obj, "end", h);
        if (rec_dest == .js_object) {
            if (rec.js_object.properties.get("errHandler")) |h| removeListener(env, rec_dest.js_object, "error", h);
        }
        _ = pipes.elements.orderedRemove(i);
        emit(env, obj, "unpipe", &.{rec_dest});
        if (env.throw_hit) {
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
    }
}

fn pipeStreams(env: *Environment, source: *Ast.ObjectValue, dest: *Ast.ObjectValue, end_after: bool, dest_val: Value) bool {
    const src_val: Value = .{ .js_object = source };
    const write_fn = findMethod(dest, "write");
    if (write_fn == null or !evaluator.isCallableValue(write_fn.?)) {
        _ = throwError(env, "TypeError", .{ .string = "destination is not writable" });
        return false;
    }
    const rec = Ast.ObjectValue.init(env.allocator) catch return false;
    env.root().objects.append(env.root().allocator, rec) catch {
        rec.deinit();
        return false;
    };
    rec.properties.put("dest", dest_val) catch {};
    rec.properties.put("endAfter", .{ .boolean = end_after }) catch {};
    const data_handler = bindHandler(env, "pipeDataHandler", src_val, &.{dest_val});
    const end_handler = bindHandler(env, "pipeEndHandler", src_val, &.{ dest_val, .{ .boolean = end_after } });
    const err_handler = bindHandler(env, "pipeErrorHandler", src_val, &.{dest_val});
    rec.properties.put("dataHandler", data_handler) catch {};
    rec.properties.put("endHandler", end_handler) catch {};
    rec.properties.put("errHandler", err_handler) catch {};
    const pipes = ensureArray(env, source, "@@pipes") orelse return false;
    pipes.elements.append(env.allocator, .{ .js_object = rec }) catch return false;
    _ = evOn(&.{ src_val, .{ .string = "data" }, data_handler }, env);
    _ = evOnce(&.{ src_val, .{ .string = "end" }, end_handler }, env);
    _ = evOn(&.{ dest_val, .{ .string = "error" }, err_handler }, env);
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    resumeStream(env, source);
    return true;
}

fn completeWrite(env: *Environment, obj: *Ast.ObjectValue, item: *Ast.ObjectValue, err: ?Value) void {
    setBool(obj, "@@writing", false);
    const user_cb: Value = item.properties.get("callback") orelse .{ .void = {} };
    if (err) |e| {
        if (evaluator.isCallableValue(user_cb)) {
            if (callFn(user_cb, &[_]Value{e}, env, .{ .js_object = obj }) ) |_| {} else |_| {}
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
        destroyStream(env, obj, e);
        return;
    }
    if (evaluator.isCallableValue(user_cb)) {
        if (callFn(user_cb, &[_]Value{}, env, .{ .js_object = obj }) ) |_| {} else |_| {}
        if (env.throw_hit) return;
    }
    const hwm: usize = @intCast(@max(propInt(obj, "@@hwmW", 16384), 0));
    if (propBool(obj, "@@needDrain", false) and bufferedBytes(env, obj, false) < hwm) {
        setBool(obj, "@@needDrain", false);
        emit(env, obj, "drain", &.{});
        if (env.throw_hit) return;
    }
    if (!propBool(obj, "@@processing", false)) processWritable(env, obj);
}

fn finishWritable(env: *Environment, obj: *Ast.ObjectValue) void {
    if (propBool(obj, "@@finished", false)) return;
    if (findMethod(obj, "_flush")) |flush_fn| {
        if (evaluator.isCallableValue(flush_fn) and !propBool(obj, "@@flushCalled", false)) {
            setBool(obj, "@@flushCalled", true);
            const cb = bindHandler(env, "flushCallback", .{ .js_object = obj }, &.{.{ .js_object = obj }});
            if (callFn(flush_fn, &[_]Value{cb}, env, .{ .js_object = obj })) |_| {} else |_| {
                if (env.throw_hit) {
                    const err = env.throw_value;
                    env.throw_hit = false;
                    env.throw_value = .{ .void = {} };
                    destroyStream(env, obj, if (err == .void) null else err);
                }
            }
            return;
        }
    }
    doFinishWritable(env, obj);
}

fn doFinishWritable(env: *Environment, obj: *Ast.ObjectValue) void {
    if (propBool(obj, "@@finished", false)) return;
    setBool(obj, "@@finished", true);
    emit(env, obj, "finish", &.{});
    if (env.throw_hit) return;
    if (obj.properties.get("@@endCallback")) |cb| {
        if (evaluator.isCallableValue(cb)) {
            if (callFn(cb, &[_]Value{}, env, .{ .js_object = obj }) ) |_| {} else |_| {}
            if (env.throw_hit) return;
        }
    }
    if (readableSide(obj)) _ = pushChunkInternal(env, obj, .{ .null = {} });
    maybeEmitClose(env, obj);
}

fn processWritable(env: *Environment, obj: *Ast.ObjectValue) void {
    if (propBool(obj, "@@processing", false)) return;
    setBool(obj, "@@processing", true);
    defer setBool(obj, "@@processing", false);
    const queue = ensureArray(env, obj, "@@writableBuffer") orelse return;
    while (!propBool(obj, "@@writing", false) and propInt(obj, "@@corked", 0) == 0 and !isDestroyed(obj)) {
        if (queue.elements.items.len == 0) {
            if (propBool(obj, "@@writableEnded", false)) finishWritable(env, obj);
            return;
        }
        const item_val = queue.elements.orderedRemove(0);
        if (item_val != .js_object) continue;
        const item = item_val.js_object;
        const chunk: Value = item.properties.get("chunk") orelse .{ .void = {} };
        const enc_val: Value = item.properties.get("encoding") orelse .{ .void = {} };
        setBool(obj, "@@writing", true);

        var invoked = false;
        var failed = false;
        if (isTransformTag(obj)) {
            if (findMethod(obj, "_transform")) |tf| {
                if (evaluator.isCallableValue(tf)) {
                    const cb = bindHandler(env, "transformCallback", .{ .js_object = obj }, &.{item_val});
                    if (callFn(tf, &[_]Value{ chunk, enc_val, cb }, env, .{ .js_object = obj })) |_| {} else |_| {
                        failed = true;
                    }
                    invoked = true;
                }
            }
            if (!invoked) {
                _ = pushChunkInternal(env, obj, chunk);
                completeWrite(env, obj, item, null);
                if (env.throw_hit) return;
                continue;
            }
        } else if (findMethod(obj, "_write")) |wf| {
            if (evaluator.isCallableValue(wf)) {
                const cb = bindHandler(env, "writeCallback", .{ .js_object = obj }, &.{item_val});
                if (callFn(wf, &[_]Value{ chunk, enc_val, cb }, env, .{ .js_object = obj })) |_| {} else |_| {
                    failed = true;
                }
                invoked = true;
            }
        }
        if (failed) {
            const err = env.throw_value;
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
            setBool(obj, "@@writing", false);
            destroyStream(env, obj, if (err == .void) null else err);
            return;
        }
        if (!invoked) {
            if (obj.properties.get("@@peer")) |peer| {
                if (peer == .js_object) _ = pushChunkInternal(env, peer.js_object, chunk);
            }
            completeWrite(env, obj, item, null);
            if (env.throw_hit) return;
            continue;
        }
        // Async _write in flight: loop condition exits via @@writing.
        if (propBool(obj, "@@writing", false)) return;
        if (env.throw_hit) return;
    }
}

fn enqueueWrite(env: *Environment, obj: *Ast.ObjectValue, chunk: Value, encoding: Value, callback: Value) void {
    const item = Ast.ObjectValue.init(env.allocator) catch return;
    env.root().objects.append(env.root().allocator, item) catch {
        item.deinit();
        return;
    };
    item.properties.put("chunk", chunk) catch {};
    item.properties.put("encoding", encoding) catch {};
    item.properties.put("callback", callback) catch {};
    const queue = ensureArray(env, obj, "@@writableBuffer") orelse return;
    queue.elements.append(env.allocator, .{ .js_object = item }) catch return;
    const hwm: usize = @intCast(@max(propInt(obj, "@@hwmW", 16384), 0));
    if (bufferedBytes(env, obj, false) >= hwm) setBool(obj, "@@needDrain", true);
    processWritable(env, obj);
}

// --- Constructors ---

const EMITTER_METHODS = [_][]const u8{
    "constructor", "on", "addListener", "once", "off", "removeListener",
    "removeAllListeners", "emit", "listeners", "rawListeners", "listenerCount",
    "eventNames", "setMaxListeners", "getMaxListeners",
};

fn makeStream(env: *Environment, tag: []const u8, impl_name: []const u8, readable: bool, writable: bool, opts: Value, method_names: []const []const u8) ?*Ast.ObjectValue {
    const base = events.EventEmitterConstructor(&.{}, env);
    if (base != .value or base.value != .js_object) return null;
    const obj = base.value.js_object;
    if (env.getBuiltinPrototype(impl_name)) |proto| obj.prototype = proto;
    obj.properties.put("@@type", .{ .string = tag }) catch {};
    obj.properties.put("@@stream", .{ .boolean = true }) catch {};

    var object_mode = false;
    var hwm_readable: i64 = default_hwm;
    var hwm_writable: i64 = default_hwm;
    if (opts == .js_object) {
        const o = opts.js_object;
        if (o.properties.get("objectMode")) |v| {
            if (v == .boolean) object_mode = v.boolean;
        }
        if (o.properties.get("readableObjectMode")) |v| {
            if (v == .boolean) object_mode = v.boolean;
        }
        if (o.properties.get("writableObjectMode")) |v| {
            if (v == .boolean) object_mode = v.boolean;
        }
        if (o.properties.get("highWaterMark")) |v| {
            if (v == .integer) hwm_readable = v.integer;
            if (v == .float) hwm_readable = @intFromFloat(v.float);
            hwm_writable = hwm_readable;
        }
        if (o.properties.get("readableHighWaterMark")) |v| {
            if (v == .integer) hwm_readable = v.integer;
            if (v == .float) hwm_readable = @intFromFloat(v.float);
        }
        if (o.properties.get("writableHighWaterMark")) |v| {
            if (v == .integer) hwm_writable = v.integer;
            if (v == .float) hwm_writable = @intFromFloat(v.float);
        }
        if (o.properties.get("encoding")) |v| {
            if (v == .string) obj.properties.put("@@encoding", v) catch {};
        }
        const opt_fns = [_]struct { key: []const u8, prop: []const u8 }{
            .{ .key = "read", .prop = "_read" },
            .{ .key = "write", .prop = "_write" },
            .{ .key = "transform", .prop = "_transform" },
            .{ .key = "flush", .prop = "_flush" },
        };
        for (opt_fns) |of| {
            if (o.properties.get(of.key)) |fn_val| {
                obj.properties.put(of.prop, fn_val) catch {};
            }
        }
    }
    if (object_mode) {
        if (hwm_readable == default_hwm) hwm_readable = 16;
        if (hwm_writable == default_hwm) hwm_writable = 16;
    }
    obj.properties.put("@@objectMode", .{ .boolean = object_mode }) catch {};
    obj.properties.put("@@hwmR", .{ .integer = hwm_readable }) catch {};
    obj.properties.put("@@hwmW", .{ .integer = hwm_writable }) catch {};
    obj.properties.put("readableHighWaterMark", .{ .integer = hwm_readable }) catch {};
    obj.properties.put("writableHighWaterMark", .{ .integer = hwm_writable }) catch {};
    if (readable) {
        _ = ensureArray(env, obj, "@@readableBuffer");
        _ = ensureArray(env, obj, "@@asyncPending");
        _ = ensureArray(env, obj, "@@pipes");
        setBool(obj, "@@flowing", false);
        if (evaluator.createBuiltinInstanceMethodStub(env, "Readable", "asyncIterator")) |stub| {
            obj.properties.put("@@asyncIterator", stub) catch {};
        } else |_| {}
    }
    if (writable) {
        _ = ensureArray(env, obj, "@@writableBuffer");
    }
    for (method_names) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, impl_name, name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    // Listener registration must resume flowing on 'data' — route
    // on/addListener/once through this class's table (StreamOn),
    // overriding the plain EventEmitter stubs from the base object.
    for ([_][]const u8{ "on", "addListener", "once" }) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, impl_name, name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    return obj;
}

fn optsArg(args: []Value) Value {
    return if (args.len > 0) args[0] else .{ .void = {} };
}

pub fn StreamConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = makeStream(env, TAG_STREAM, "Stream", true, true, optsArg(args), &STREAM_METHOD_NAMES) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn ReadableConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = makeStream(env, TAG_READABLE, "Readable", true, false, optsArg(args), &READABLE_METHOD_NAMES) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn WritableConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = makeStream(env, TAG_WRITABLE, "Writable", false, true, optsArg(args), &WRITABLE_METHOD_NAMES) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn DuplexConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = makeStream(env, TAG_DUPLEX, "Duplex", true, true, optsArg(args), &DUPLEX_METHOD_NAMES) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn TransformConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = makeStream(env, TAG_TRANSFORM, "Transform", true, true, optsArg(args), &DUPLEX_METHOD_NAMES) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn PassThroughConstructor(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = makeStream(env, TAG_PASSTHROUGH, "PassThrough", true, true, optsArg(args), &DUPLEX_METHOD_NAMES) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

// --- Emitter wrappers (data resumes flowing) ---

pub fn StreamOn(args: []Value, env: *Environment) Types.BuiltinResult {
    const res = evOn(args, env);
    if (res == .value and args.len > 1 and args[1] == .string and std.mem.eql(u8, args[1].string, "data")) {
        if (args[0] == .js_object) resumeStream(env, args[0].js_object);
    }
    return res;
}

pub fn StreamAddListener(args: []Value, env: *Environment) Types.BuiltinResult {
    return StreamOn(args, env);
}

pub fn StreamOnce(args: []Value, env: *Environment) Types.BuiltinResult {
    const res = evOnce(args, env);
    if (res == .value and args.len > 1 and args[1] == .string and std.mem.eql(u8, args[1].string, "data")) {
        if (args[0] == .js_object) resumeStream(env, args[0].js_object);
    }
    return res;
}

// --- Readable methods ---

pub fn ReadablePush(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2) return .{ .value = .{ .boolean = false } };
    const ok = pushChunkInternal(env, obj, args[1]);
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .boolean = ok } };
}

pub fn ReadableRead(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    const queue = ensureArray(env, obj, "@@readableBuffer") orelse return .{ .value = .{ .null = {} } };
    if (queue.elements.items.len == 0 and !propBool(obj, "@@ended", false)) maybeRead(env, obj);
    if (queue.elements.items.len == 0) return .{ .value = .{ .null = {} } };
    setBool(obj, "@@disturbed", true);
    var n: ?usize = null;
    if (args.len > 1) {
        switch (args[1]) {
            .integer => |i| if (i > 0) {
                n = @intCast(i);
            },
            .float => |f| if (f > 0 and !std.math.isNan(f)) {
                n = @intFromFloat(f);
            },
            else => {},
        }
    }
    const first = queue.elements.items[0];
    if (n) |want| {
        if (first == .string and first.string.len > want) {
            const rest = first.string[want..];
            const head = first.string[0..want];
            queue.elements.items[0] = .{ .string = rest };
            return .{ .value = .{ .string = head } };
        }
        if (first == .array and first.array.elements.items.len > want) {
            const sub = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .null = {} } };
            for (first.array.elements.items[want..]) |el| sub.elements.append(env.allocator, el) catch {};
            const head = first.array.elements.items[0..want];
            var out = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .null = {} } };
            env.root().arrays.append(env.root().allocator, out) catch {
                out.deinit();
                return .{ .value = .{ .null = {} } };
            };
            for (head) |el| out.elements.append(env.allocator, el) catch {};
            first.array.elements.shrinkRetainingCapacity(0);
            for (sub.elements.items) |el| first.array.elements.append(env.allocator, el) catch {};
            sub.deinit();
            return .{ .value = .{ .array = out } };
        }
    }
    _ = queue.elements.orderedRemove(0);
    return .{ .value = dataValueFor(env, obj, first) };
}

pub fn ReadablePause(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    pauseStream(env, obj);
    return .{ .value = args[0] };
}

pub fn ReadableResume(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    resumeStream(env, obj);
    return .{ .value = args[0] };
}

pub fn ReadableIsPaused(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .boolean = !propBool(obj, "@@flowing", false) } };
}

pub fn ReadableSetEncoding(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len > 1 and args[1] == .string) {
        obj.properties.put("@@encoding", args[1]) catch {};
    }
    resumeStream(env, obj);
    return .{ .value = args[0] };
}

pub fn ReadablePipe(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2 or args[1] != .js_object) {
        return failStream(env, "TypeError", "The \"dest\" argument must be of type Writable");
    }
    const dest = args[1].js_object;
    var end_after = true;
    if (args.len > 2 and args[2] == .js_object) {
        if (args[2].js_object.properties.get("end")) |e| {
            if (e == .boolean) end_after = e.boolean;
        }
    }
    if (!pipeStreams(env, obj, dest, end_after, args[1])) return .{ .value = .{ .void = {} } };
    return .{ .value = args[1] };
}

pub fn ReadableUnpipe(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    const dest: ?*Ast.ObjectValue = if (args.len > 1 and args[1] == .js_object) args[1].js_object else null;
    unpipeInternal(env, obj, dest);
    return .{ .value = args[0] };
}

pub fn ReadableWrap(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len < 2 or args[1] != .js_object) return failStream(env, "TypeError", "The \"oldStream\" argument must be a readable stream");
    const old = args[1].js_object;
    const data_handler = bindHandler(env, "composeDataHandler", .{ .js_object = obj }, &.{.{ .js_object = obj }});
    const end_handler = bindHandler(env, "composeEndHandler", .{ .js_object = obj }, &.{.{ .js_object = obj }});
    _ = evOn(&.{ args[1], .{ .string = "data" }, data_handler }, env);
    _ = evOnce(&.{ args[1], .{ .string = "end" }, end_handler }, env);
    _ = old;
    resumeStream(env, obj);
    return .{ .value = args[0] };
}

pub fn StreamDestroy(args: []Value, env: *Environment) Types.BuiltinResult {
    // Module-level destroy(stream, err) and instance destroy(err) share
    // this implementation; the receiver shift is handled by callers
    // that pass clean args (see moduleDestroy below for the module fn).
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    const err: ?Value = if (args.len > 1 and args[1] != .void and args[1] != .null) args[1] else null;
    destroyStream(env, obj, err);
    return .{ .value = args[0] };
}

fn failStream(env: *Environment, subtype: []const u8, msg: []const u8) Types.BuiltinResult {
    _ = throwError(env, subtype, .{ .string = msg });
    return .{ .value = .{ .void = {} } };
}

pub fn ReadableAsyncIterator(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    const iter = Ast.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.root().objects.append(env.root().allocator, iter) catch {
        iter.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const next_stub = evaluator.createBuiltinInstanceMethodStub(env, "Readable", "asyncIteratorNext") catch return .{ .value = .{ .void = {} } };
    const bound_next = functionMod.makeBoundFunction(env, next_stub, .{ .js_object = obj }, &[_]Value{});
    iter.properties.put("next", .{ .js_object = bound_next }) catch {};
    const return_stub = evaluator.createBuiltinInstanceMethodStub(env, "Readable", "asyncIteratorReturn") catch return .{ .value = .{ .void = {} } };
    const bound_return = functionMod.makeBoundFunction(env, return_stub, .{ .js_object = obj }, &[_]Value{});
    iter.properties.put("return", .{ .js_object = bound_return }) catch {};
    iter.properties.put("@@asyncIterator", .{ .js_object = bound_next }) catch {};
    return .{ .value = .{ .js_object = iter } };
}

pub fn AsyncIteratorNext(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = args[0].js_object;
    const promise = promiseMod.createPending(env);
    if (promise != .js_object) return .{ .value = promise };
    const queue = ensureArray(env, obj, "@@readableBuffer");
    if (queue) |q| {
        if (q.elements.items.len > 0) {
            const chunk = q.elements.orderedRemove(0);
            setBool(obj, "@@disturbed", true);
            promiseMod.resolvePromise(env, promise.js_object, iterResult(env, dataValueFor(env, obj, chunk), false));
            return .{ .value = promise };
        }
    }
    if (obj.properties.get("@@error")) |err| {
        promiseMod.rejectPromise(promise.js_object, err);
        return .{ .value = promise };
    }
    if (propBool(obj, "@@ended", false) or isDestroyed(obj)) {
        promiseMod.resolvePromise(env, promise.js_object, iterResult(env, .{ .void = {} }, true));
        return .{ .value = promise };
    }
    const holder = Ast.ObjectValue.init(env.allocator) catch return .{ .value = promise };
    env.root().objects.append(env.root().allocator, holder) catch {
        holder.deinit();
        return .{ .value = promise };
    };
    holder.properties.put("promise", promise) catch {};
    const pending = ensureArray(env, obj, "@@asyncPending") orelse return .{ .value = promise };
    pending.elements.append(env.allocator, .{ .js_object = holder }) catch {};
    _ = maybeCallReadForIterator(env, obj);
    return .{ .value = promise };
}

fn maybeCallReadForIterator(env: *Environment, obj: *Ast.ObjectValue) bool {
    maybeRead(env, obj);
    return true;
}

pub fn AsyncIteratorReturn(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = args[0].js_object;
    const promise = promiseMod.createPending(env);
    destroyStream(env, obj, null);
    if (promise == .js_object) {
        promiseMod.resolvePromise(env, promise.js_object, iterResult(env, .{ .void = {} }, true));
    }
    return .{ .value = promise };
}

fn fromDriveAsync(env: *Environment, readable: *Ast.ObjectValue, iter: *Ast.ObjectValue) void {
    const next_fn = findMethod(iter, "next") orelse {
        _ = pushChunkInternal(env, readable, .{ .null = {} });
        return;
    };
    const res = callFn(next_fn, &[_]Value{}, env, .{ .js_object = iter }) catch {
        _ = pushChunkInternal(env, readable, .{ .null = {} });
        return;
    };
    if (res != .js_object) {
        _ = pushChunkInternal(env, readable, .{ .null = {} });
        return;
    }
    const then_fn = findMethod(res.js_object, "then") orelse {
        _ = pushChunkInternal(env, readable, .{ .null = {} });
        return;
    };
    const ctx = Ast.ObjectValue.init(env.allocator) catch return;
    env.root().objects.append(env.root().allocator, ctx) catch {
        ctx.deinit();
        return;
    };
    ctx.properties.put("readable", .{ .js_object = readable }) catch {};
    ctx.properties.put("iterator", .{ .js_object = iter }) catch {};
    const on_ok = bindHandler(env, "fromAsyncResolve", .{ .js_object = readable }, &.{.{ .js_object = ctx }});
    const on_err = bindHandler(env, "fromAsyncReject", .{ .js_object = readable }, &.{.{ .js_object = ctx }});
    if (callFn(then_fn, &[_]Value{ on_ok, on_err }, env, res)) |_| {} else |_| {
        _ = pushChunkInternal(env, readable, .{ .null = {} });
    }
}

pub fn FromAsyncResolve(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [readable, ctx, result]
    if (args.len < 3 or args[1] != .js_object or args[2] != .js_object) return .{ .value = .{ .void = {} } };
    const ctx = args[1].js_object;
    const readable = ctx.properties.get("readable") orelse return .{ .value = .{ .void = {} } };
    const iter = ctx.properties.get("iterator") orelse return .{ .value = .{ .void = {} } };
    if (readable != .js_object or iter != .js_object) return .{ .value = .{ .void = {} } };
    const done_val: Value = args[2].js_object.properties.get("done") orelse .{ .boolean = true };
    if (done_val == .boolean and done_val.boolean) {
        _ = pushChunkInternal(env, readable.js_object, .{ .null = {} });
        return .{ .value = .{ .void = {} } };
    }
    const value: Value = args[2].js_object.properties.get("value") orelse .{ .void = {} };
    _ = pushChunkInternal(env, readable.js_object, value);
    fromDriveAsync(env, readable.js_object, iter.js_object);
    return .{ .value = .{ .void = {} } };
}

pub fn FromAsyncReject(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 3 or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const ctx = args[1].js_object;
    if (ctx.properties.get("readable")) |r| {
        if (r == .js_object) destroyStream(env, r.js_object, args[2]);
    }
    return .{ .value = .{ .void = {} } };
}

/// `Readable.from(iterable[, options])` static. Sync iterables are
/// pulled lazily through `_read`; async iterables are driven as they
/// produce values.
pub fn ReadableFrom(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return failStream(env, "TypeError", "Readable.from requires an iterable");
    const src = args[0];
    // Validate the source before creating the stream.
    switch (src) {
        .array, .string => {},
        .js_object => {
            if (findMethod(src.js_object, "@@asyncIterator") == null and findMethod(src.js_object, "@@iterator") == null) {
                return failStream(env, "TypeError", "Readable.from requires an iterable");
            }
        },
        else => return failStream(env, "TypeError", "Readable.from requires an iterable"),
    }
    const opts: Value = if (args.len > 1) args[1] else .{ .void = {} };
    const obj = makeStream(env, TAG_READABLE, "Readable", true, false, opts, &READABLE_METHOD_NAMES) orelse return .{ .value = .{ .void = {} } };
    const obj_val: Value = .{ .js_object = obj };

    const state = Ast.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.root().objects.append(env.root().allocator, state) catch {
        state.deinit();
        return .{ .value = .{ .void = {} } };
    };

    switch (src) {
        .array, .string => {
            const items = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
            env.root().arrays.append(env.root().allocator, items) catch {
                items.deinit();
                return .{ .value = .{ .void = {} } };
            };
            if (src == .array) {
                for (src.array.elements.items) |el| items.elements.append(env.allocator, el) catch {};
            } else {
                var it = std.unicode.Utf8View.init(src.string) catch {
                    _ = pushChunkInternal(env, obj, .{ .null = {} });
                    return .{ .value = obj_val };
                };
                var iter = it.iterator();
                while (iter.nextCodepointSlice()) |slice| {
                    items.elements.append(env.allocator, .{ .string = slice }) catch {};
                }
            }
            state.properties.put("kind", .{ .string = "array" }) catch {};
            state.properties.put("items", .{ .array = items }) catch {};
            state.properties.put("index", .{ .integer = 0 }) catch {};
            const read_stub = bindHandler(env, "fromRead", obj_val, &.{.{ .js_object = state }});
            obj.properties.put("_read", read_stub) catch {};
        },
        .js_object => {
            if (findMethod(src.js_object, "@@asyncIterator")) |async_fn| {
                if (evaluator.isCallableValue(async_fn)) {
                    const iter_val: Value = if (callFn(async_fn, &[_]Value{}, env, src)) |v| v else |_| .{ .void = {} };
                    if (iter_val == .js_object) fromDriveAsync(env, obj, iter_val.js_object);
                    return .{ .value = obj_val };
                }
            }
            if (findMethod(src.js_object, "@@iterator")) |iter_fn| {
                if (evaluator.isCallableValue(iter_fn)) {
                    const iter_val: Value = if (callFn(iter_fn, &[_]Value{}, env, src)) |v| v else |_| .{ .void = {} };
                    if (iter_val == .js_object) {
                        state.properties.put("kind", .{ .string = "iterator" }) catch {};
                        state.properties.put("iterator", iter_val) catch {};
                        const read_stub = bindHandler(env, "fromRead", obj_val, &.{.{ .js_object = state }});
                        obj.properties.put("_read", read_stub) catch {};
                        return .{ .value = obj_val };
                    }
                }
            }
            _ = pushChunkInternal(env, obj, .{ .null = {} });
        },
        else => unreachable,
    }
    return .{ .value = obj_val };
}

/// `_read` implementation backing `Readable.from` over sync iterables.
/// args: [readable, state, sizeIgnored]
pub fn FromRead(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const readable = args[0].js_object;
    const state = args[1].js_object;
    const kind = propString(state, "kind") orelse "array";
    const hwm: usize = @intCast(@max(propInt(readable, "@@hwmR", 16384), 0));
    if (std.mem.eql(u8, kind, "iterator")) {
        const iter_val = state.properties.get("iterator") orelse return .{ .value = .{ .void = {} } };
        if (iter_val != .js_object) return .{ .value = .{ .void = {} } };
        const iter = iter_val.js_object;
        while (bufferedBytes(env, readable, true) < hwm) {
            const next_fn = findMethod(iter, "next") orelse break;
            const step = callFn(next_fn, &[_]Value{}, env, iter_val) catch {
                if (env.throw_hit) {
                    const err = env.throw_value;
                    env.throw_hit = false;
                    env.throw_value = .{ .void = {} };
                    destroyStream(env, readable, if (err == .void) null else err);
                }
                break;
            };
            if (step != .js_object) break;
            const done_val: Value = step.js_object.properties.get("done") orelse .{ .boolean = true };
            if (done_val == .boolean and done_val.boolean) {
                _ = pushChunkInternal(env, readable, .{ .null = {} });
                break;
            }
            const v: Value = step.js_object.properties.get("value") orelse .{ .void = {} };
            _ = pushChunkInternal(env, readable, v);
            if (env.throw_hit) break;
        }
        return .{ .value = .{ .void = {} } };
    }
    const items_val = state.properties.get("items") orelse return .{ .value = .{ .void = {} } };
    if (items_val != .array) return .{ .value = .{ .void = {} } };
    const items = items_val.array;
    var index: usize = @intCast(@max(propInt(state, "index", 0), 0));
    while (index < items.elements.items.len and bufferedBytes(env, readable, true) < hwm) {
        const el = items.elements.items[index];
        index += 1;
        state.properties.put("index", .{ .integer = @intCast(index) }) catch {};
        if (el == .hole) continue;
        _ = pushChunkInternal(env, readable, el);
        if (env.throw_hit) break;
    }
    if (index >= items.elements.items.len) {
        _ = pushChunkInternal(env, readable, .{ .null = {} });
    }
    return .{ .value = .{ .void = {} } };
}

// --- Writable methods ---

fn parseWriteArgs(args: []Value, start: usize) struct { chunk: Value, encoding: Value, callback: Value } {
    var chunk: Value = .{ .void = {} };
    var encoding: Value = .{ .string = "utf8" };
    var callback: Value = .{ .void = {} };
    if (start < args.len) chunk = args[start];
    if (start + 1 < args.len) {
        if (args[start + 1] == .string) {
            encoding = args[start + 1];
        } else if (evaluator.isCallableValue(args[start + 1])) {
            callback = args[start + 1];
        }
    }
    if (start + 2 < args.len and evaluator.isCallableValue(args[start + 2])) {
        callback = args[start + 2];
    }
    return .{ .chunk = chunk, .encoding = encoding, .callback = callback };
}

pub fn WritableWrite(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    const parsed = parseWriteArgs(args, 1);
    if (isDestroyed(obj)) {
        if (evaluator.isCallableValue(parsed.callback)) {
            const err = makeErrorWithCode(env, "Stream was destroyed", "ERR_STREAM_DESTROYED");
            if (callFn(parsed.callback, &[_]Value{err}, env, .{ .js_object = obj }) ) |_| {} else |_| {}
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
        return .{ .value = .{ .boolean = false } };
    }
    if (propBool(obj, "@@writableEnded", false)) {
        if (evaluator.isCallableValue(parsed.callback)) {
            const err = makeErrorWithCode(env, "write after end", "ERR_STREAM_WRITE_AFTER_END");
            if (callFn(parsed.callback, &[_]Value{err}, env, .{ .js_object = obj }) ) |_| {} else |_| {}
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
        return .{ .value = .{ .boolean = false } };
    }
    enqueueWrite(env, obj, parsed.chunk, parsed.encoding, parsed.callback);
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    const hwm: usize = @intCast(@max(propInt(obj, "@@hwmW", 16384), 0));
    return .{ .value = .{ .boolean = bufferedBytes(env, obj, false) < hwm } };
}

pub fn WritableEnd(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    if (args.len > 1 and args[1] != .void and !evaluator.isCallableValue(args[1])) {
        const parsed = parseWriteArgs(args, 1);
        enqueueWrite(env, obj, parsed.chunk, parsed.encoding, .{ .void = {} });
        if (evaluator.isCallableValue(parsed.callback)) {
            obj.properties.put("@@endCallback", parsed.callback) catch {};
        }
    } else if (args.len > 1 and evaluator.isCallableValue(args[1])) {
        obj.properties.put("@@endCallback", args[1]) catch {};
    }
    setBool(obj, "@@writableEnded", true);
    processWritable(env, obj);
    return .{ .value = args[0] };
}

pub fn WritableCork(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    obj.properties.put("@@corked", .{ .integer = propInt(obj, "@@corked", 0) + 1 }) catch {};
    return .{ .value = args[0] };
}

pub fn WritableUncork(args: []Value, env: *Environment) Types.BuiltinResult {
    const obj = receiverOf(args, env) orelse return .{ .value = .{ .void = {} } };
    const corked = propInt(obj, "@@corked", 0);
    obj.properties.put("@@corked", .{ .integer = @max(corked - 1, 0) }) catch {};
    if (corked <= 1) processWritable(env, obj);
    return .{ .value = args[0] };
}

pub fn WritableWriteCallback(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [stream, item, err?]
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = args[0].js_object;
    const item = args[1].js_object;
    const err: ?Value = if (args.len > 2 and args[2] != .void and args[2] != .null) args[2] else null;
    completeWrite(env, obj, item, err);
    return .{ .value = .{ .void = {} } };
}

pub fn TransformCallback(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [stream, item, err?, data?]
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = args[0].js_object;
    const item = args[1].js_object;
    const err: ?Value = if (args.len > 2 and args[2] != .void and args[2] != .null) args[2] else null;
    if (err != null) {
        completeWrite(env, obj, item, err);
        return .{ .value = .{ .void = {} } };
    }
    if (args.len > 3 and args[3] != .void) {
        _ = pushChunkInternal(env, obj, args[3]);
    }
    completeWrite(env, obj, item, null);
    return .{ .value = .{ .void = {} } };
}

pub fn FlushCallback(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = args[0].js_object;
    if (args.len > 1 and args[1] != .void and args[1] != .null) {
        destroyStream(env, obj, args[1]);
        return .{ .value = .{ .void = {} } };
    }
    doFinishWritable(env, obj);
    return .{ .value = .{ .void = {} } };
}

// --- Pipe handlers (bound internal stubs) ---

pub fn PipeDataHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [source, dest, chunk]
    if (args.len < 3 or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const source = args[0].js_object;
    const dest = args[1].js_object;
    const write_fn = findMethod(dest, "write") orelse return .{ .value = .{ .void = {} } };
    const res = callFn(write_fn, &[_]Value{args[2]}, env, .{ .js_object = dest }) catch return .{ .value = .{ .void = {} } };
    if (res == .boolean and !res.boolean) {
        pauseStream(env, source);
        const drain_handler = bindHandler(env, "pipeDrainHandler", args[0], &.{args[0]});
        _ = evOnce(&.{ args[1], .{ .string = "drain" }, drain_handler }, env);
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn PipeDrainHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    resumeStream(env, args[0].js_object);
    return .{ .value = .{ .void = {} } };
}

pub fn PipeEndHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [source, dest, endAfter]
    if (args.len < 2 or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const end_after = args.len > 2 and args[2] == .boolean and args[2].boolean;
    if (end_after) {
        const dest = args[1].js_object;
        if (findMethod(dest, "end")) |end_fn| {
            if (callFn(end_fn, &[_]Value{}, env, args[1]) ) |_| {} else |_| {}
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
    }
    return .{ .value = .{ .void = {} } };
}

pub fn PipeErrorHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [source, dest, err]
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const dest: ?*Ast.ObjectValue = if (args[1] == .js_object) args[1].js_object else null;
    unpipeInternal(env, args[0].js_object, dest);
    return .{ .value = .{ .void = {} } };
}

pub fn ComposeDataHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [targetStream(receiver), targetStream(bound), chunk]
    if (args.len < 3 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    _ = pushChunkInternal(env, args[0].js_object, args[2]);
    return .{ .value = .{ .void = {} } };
}

pub fn ComposeEndHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    _ = pushChunkInternal(env, args[0].js_object, .{ .null = {} });
    return .{ .value = .{ .void = {} } };
}

pub fn ComposeWrite(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [resultStream, firstStream, chunk, encoding, callback]
    if (args.len < 5 or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const first = args[1].js_object;
    const write_fn = findMethod(first, "write") orelse return .{ .value = .{ .void = {} } };
    const cb = bindHandler(env, "composeWriteCallback", args[0], &.{ args[4], args[0] });
    if (callFn(write_fn, &[_]Value{ args[2], args[3], cb }, env, args[1]) ) |_| {} else |_| {}
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    return .{ .value = .{ .void = {} } };
}

pub fn ComposeWriteCallback(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [resultStream(receiver), userCallback, resultStream, err?]
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const user_cb = args[1];
    if (evaluator.isCallableValue(user_cb)) {
        const call_args: []const Value = if (args.len > 3) args[3..] else &[_]Value{};
        if (callFn(user_cb, @constCast(call_args), env, args[2]) ) |_| {} else |_| {}
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
    return .{ .value = .{ .void = {} } };
}

// --- Module-level helpers: pipeline / finished ---

fn collectStreams(env: *Environment, args: []Value, start: usize) ?std.ArrayList(Value) {
    var list = std.ArrayList(Value).empty;
    if (args.len == start + 1 and args[start] == .array) {
        for (args[start].array.elements.items) |el| list.append(env.allocator, el) catch {};
        return list;
    }
    for (args[start..]) |a| list.append(env.allocator, a) catch {};
    return list;
}

fn pipelineContext(env: *Environment, streams: []const Value, cb: Value, holder: ?*Ast.ObjectValue) ?*Ast.ObjectValue {
    const ctx = Ast.ObjectValue.init(env.allocator) catch return null;
    env.root().objects.append(env.root().allocator, ctx) catch {
        ctx.deinit();
        return null;
    };
    const arr = Ast.ArrayObject.init(env.allocator) catch return null;
    env.root().arrays.append(env.root().allocator, arr) catch {
        arr.deinit();
        return null;
    };
    for (streams) |s| arr.elements.append(env.allocator, s) catch {};
    ctx.properties.put("streams", .{ .array = arr }) catch {};
    ctx.properties.put("callback", cb) catch {};
    if (holder) |h| ctx.properties.put("promise", .{ .js_object = h }) catch {};
    ctx.properties.put("done", .{ .boolean = false }) catch {};
    ctx.properties.put("finishSeen", .{ .boolean = false }) catch {};
    ctx.properties.put("endSeen", .{ .boolean = false }) catch {};
    return ctx;
}

fn pipelineFail(env: *Environment, ctx: *Ast.ObjectValue, err: Value) void {
    if (propBool(ctx, "done", false)) return;
    ctx.properties.put("done", .{ .boolean = true }) catch {};
    if (ctx.properties.get("streams")) |raw| {
        if (raw == .array) {
            for (raw.array.elements.items) |s| {
                if (s == .js_object) destroyStream(env, s.js_object, err);
            }
        }
    }
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    if (ctx.properties.get("promise")) |p| {
        if (p == .js_object) {
            promiseMod.rejectPromise(p.js_object, err);
            return;
        }
    }
    const cb: Value = ctx.properties.get("callback") orelse .{ .void = {} };
    if (evaluator.isCallableValue(cb)) {
        if (callFn(cb, &[_]Value{err}, env, .{ .void = {} }) ) |_| {} else |_| {}
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
}

fn pipelineSucceed(env: *Environment, ctx: *Ast.ObjectValue) void {
    if (propBool(ctx, "done", false)) return;
    ctx.properties.put("done", .{ .boolean = true }) catch {};
    if (ctx.properties.get("promise")) |p| {
        if (p == .js_object) {
            promiseMod.resolvePromise(env, p.js_object, .{ .void = {} });
            return;
        }
    }
    const cb: Value = ctx.properties.get("callback") orelse .{ .void = {} };
    if (evaluator.isCallableValue(cb)) {
        if (callFn(cb, &[_]Value{.{ .null = {} }}, env, .{ .void = {} })) |_| {} else |_| {}
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
    }
}

pub fn PipelineErrorHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [stream, ctx, err]
    if (args.len < 3 or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    pipelineFail(env, args[1].js_object, args[2]);
    return .{ .value = .{ .void = {} } };
}

pub fn PipelineDoneHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [lastStream, ctx, eventName]
    if (args.len < 3 or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const ctx = args[1].js_object;
    if (args[2] == .string and std.mem.eql(u8, args[2].string, "finish")) {
        ctx.properties.put("finishSeen", .{ .boolean = true }) catch {};
    }
    if (args[2] == .string and std.mem.eql(u8, args[2].string, "end")) {
        ctx.properties.put("endSeen", .{ .boolean = true }) catch {};
    }
    const last = args[0].js_object;
    const need_finish = writableSide(last);
    const need_end = readableSide(last) and !writableSide(last);
    const finish_ok = !need_finish or propBool(ctx, "finishSeen", false);
    const end_ok = !need_end or propBool(ctx, "endSeen", false);
    if (finish_ok and end_ok) pipelineSucceed(env, ctx);
    return .{ .value = .{ .void = {} } };
}

fn pipelineImpl(env: *Environment, args: []Value, cb: Value, holder: ?*Ast.ObjectValue) ?Value {
    var streams = collectStreams(env, args, 0) orelse return null;
    defer streams.deinit(env.allocator);
    // Drop empty slots (callback position already removed by caller).
    var kept = std.ArrayList(Value).empty;
    defer kept.deinit(env.allocator);
    for (streams.items) |s| {
        if (s != .void) kept.append(env.allocator, s) catch {};
    }
    if (kept.items.len == 0) {
        _ = throwError(env, "TypeError", .{ .string = "pipeline requires at least one stream" });
        return null;
    }
    for (kept.items) |s| {
        if (s != .js_object or !isStreamObject(s)) {
            _ = throwError(env, "TypeError", .{ .string = "pipeline streams must be stream instances" });
            return null;
        }
    }
    const ctx = pipelineContext(env, kept.items, cb, holder) orelse return null;
    const ctx_val: Value = .{ .js_object = ctx };
    for (kept.items) |s| {
        const h = bindHandler(env, "pipelineErrorHandler", s, &.{ctx_val});
        _ = evOn(&.{ s, .{ .string = "error" }, h }, env);
    }
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    const last = kept.items[kept.items.len - 1];
    const finish_h = bindHandler(env, "pipelineDoneHandler", last, &.{ ctx_val, .{ .string = "finish" } });
    const end_h = bindHandler(env, "pipelineDoneHandler", last, &.{ ctx_val, .{ .string = "end" } });
    _ = evOnce(&.{ last, .{ .string = "finish" }, finish_h }, env);
    _ = evOnce(&.{ last, .{ .string = "end" }, end_h }, env);
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    for (0..kept.items.len - 1) |i| {
        const src = kept.items[i].js_object;
        const dst = kept.items[i + 1].js_object;
        _ = pipeStreams(env, src, dst, true, kept.items[i + 1]);
        if (env.throw_hit) return null;
    }
    return kept.items[kept.items.len - 1];
}

fn dropModuleReceiver(args: []Value) []Value {
    if (args.len > 0 and args[0] == .js_object and !isStreamObject(args[0])) {
        return args[1..];
    }
    if (args.len > 0 and args[0] == .object) return args[1..];
    return args;
}

pub fn ModulePipeline(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest = dropModuleReceiver(args);
    if (rest.len == 0) return failStream(env, "TypeError", "pipeline requires at least one stream");
    const last = rest[rest.len - 1];
    const has_cb = evaluator.isCallableValue(last);
    const stream_args = if (has_cb) rest[0 .. rest.len - 1] else rest;
    const cb: Value = if (has_cb) last else .{ .void = {} };
    const result = pipelineImpl(env, stream_args, cb, null) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = result };
}

pub fn ModulePipelinePromise(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest = dropModuleReceiver(args);
    const promise = promiseMod.createPending(env);
    if (promise != .js_object) return .{ .value = promise };
    const holder = promise.js_object;
    _ = pipelineImpl(env, rest, .{ .void = {} }, holder);
    return .{ .value = promise };
}

pub fn FinishedHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [stream, ctx, eventName, err?]
    if (args.len < 3 or args[1] != .js_object) return .{ .value = .{ .void = {} } };
    const ctx = args[1].js_object;
    if (propBool(ctx, "done", false)) return .{ .value = .{ .void = {} } };
    const event_name = if (args[2] == .string) args[2].string else "";
    if (std.mem.eql(u8, event_name, "error")) {
        pipelineFail(env, ctx, if (args.len > 3) args[3] else makeErrorValue(env, "Stream error"));
        return .{ .value = .{ .void = {} } };
    }
    if (std.mem.eql(u8, event_name, "finish")) ctx.properties.put("finishSeen", .{ .boolean = true }) catch {};
    if (std.mem.eql(u8, event_name, "end")) ctx.properties.put("endSeen", .{ .boolean = true }) catch {};
    const stream = args[0].js_object;
    const need_finish = writableSide(stream);
    const need_end = readableSide(stream);
    const finish_ok = !need_finish or propBool(ctx, "finishSeen", false);
    const end_ok = !need_end or propBool(ctx, "endSeen", false);
    if (std.mem.eql(u8, event_name, "close")) {
        if (stream.properties.get("@@error")) |e| {
            pipelineFail(env, ctx, e);
        } else {
            pipelineSucceed(env, ctx);
        }
        return .{ .value = .{ .void = {} } };
    }
    if (finish_ok and end_ok) pipelineSucceed(env, ctx);
    return .{ .value = .{ .void = {} } };
}

fn finishedImpl(env: *Environment, stream_val: Value, cb: Value, holder: ?*Ast.ObjectValue) void {
    const ctx = pipelineContext(env, &.{stream_val}, cb, holder) orelse return;
    const ctx_val: Value = .{ .js_object = ctx };
    for ([_][]const u8{ "finish", "end", "error", "close" }) |ev| {
        const extra: []const Value = if (std.mem.eql(u8, ev, "error"))
            &.{ ctx_val, .{ .string = ev } }
        else
            &.{ ctx_val, .{ .string = ev } };
        _ = extra;
        const h = bindHandler(env, "finishedHandler", stream_val, &.{ ctx_val, .{ .string = ev } });
        _ = evOn(&.{ stream_val, .{ .string = ev }, h }, env);
    }
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    // Already-finished streams still notify (Node defers to nextTick;
    // firing synchronously here is close enough for finished()).
    const stream = stream_val.js_object;
    const already_writable_done = !writableSide(stream) or propBool(stream, "@@finished", false);
    const already_readable_done = !readableSide(stream) or propBool(stream, "@@endEmitted", false);
    if (already_writable_done and already_readable_done) {
        if (stream.properties.get("@@error")) |e| {
            pipelineFail(env, ctx, e);
        } else {
            pipelineSucceed(env, ctx);
        }
    }
}

pub fn ModuleFinished(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest = dropModuleReceiver(args);
    if (rest.len < 2 or rest[0] != .js_object) return failStream(env, "TypeError", "finished requires a stream and callback");
    finishedImpl(env, rest[0], rest[1], null);
    return .{ .value = .{ .void = {} } };
}

pub fn ModuleFinishedPromise(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest = dropModuleReceiver(args);
    const promise = promiseMod.createPending(env);
    if (promise != .js_object) return .{ .value = promise };
    if (rest.len < 1 or rest[0] != .js_object) return .{ .value = promise };
    finishedImpl(env, rest[0], .{ .void = {} }, promise.js_object);
    return .{ .value = promise };
}

pub fn ModuleDestroy(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest = dropModuleReceiver(args);
    if (rest.len < 1 or rest[0] != .js_object) return .{ .value = .{ .void = {} } };
    const err: ?Value = if (rest.len > 1 and rest[1] != .void and rest[1] != .null) rest[1] else null;
    destroyStream(env, rest[0].js_object, err);
    return .{ .value = rest[0] };
}

pub fn ModuleCompose(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest = dropModuleReceiver(args);
    var streams = collectStreams(env, rest, 0) orelse return .{ .value = .{ .void = {} } };
    defer streams.deinit(env.allocator);
    var dup_opts1 = [_]Value{.{ .void = {} }};
    const result_val = DuplexConstructor(&dup_opts1, env);
    if (result_val != .value or result_val.value != .js_object) return .{ .value = .{ .void = {} } };
    const result = result_val.value.js_object;
    if (streams.items.len == 0) return .{ .value = result_val.value };
    const first = streams.items[0].js_object;
    const last = streams.items[streams.items.len - 1].js_object;
    for (0..streams.items.len - 1) |i| {
        if (streams.items[i] == .js_object and streams.items[i + 1] == .js_object) {
            _ = pipeStreams(env, streams.items[i].js_object, streams.items[i + 1].js_object, true, streams.items[i + 1]);
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
        }
    }
    const data_handler = bindHandler(env, "composeDataHandler", result_val.value, &.{result_val.value});
    const end_handler = bindHandler(env, "composeEndHandler", result_val.value, &.{result_val.value});
    _ = evOn(&.{ .{ .js_object = last }, .{ .string = "data" }, data_handler }, env);
    _ = evOnce(&.{ .{ .js_object = last }, .{ .string = "end" }, end_handler }, env);
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    resumeStream(env, last);
    const write_stub = bindHandler(env, "composeWrite", result_val.value, &.{.{ .js_object = first }});
    result.properties.put("_write", write_stub) catch {};
    return .{ .value = result_val.value };
}

pub fn ModuleDuplexPair(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = args;
    const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.root().arrays.append(env.root().allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    var dup_opts2 = [_]Value{.{ .void = {} }};
    var dup_opts3 = [_]Value{.{ .void = {} }};
    const a = DuplexConstructor(&dup_opts2, env);
    const b = DuplexConstructor(&dup_opts3, env);
    if (a != .value or b != .value or a.value != .js_object or b.value != .js_object) return .{ .value = .{ .array = arr } };
    a.value.js_object.properties.put("@@peer", b.value) catch {};
    b.value.js_object.properties.put("@@peer", a.value) catch {};
    arr.elements.append(env.allocator, a.value) catch {};
    arr.elements.append(env.allocator, b.value) catch {};
    return .{ .value = .{ .array = arr } };
}

pub fn ModuleAddAbortSignal(args: []Value, env: *Environment) Types.BuiltinResult {
    const rest = dropModuleReceiver(args);
    if (rest.len < 2 or rest[0] != .js_object or rest[1] != .js_object) {
        return failStream(env, "TypeError", "addAbortSignal requires a signal and a stream");
    }
    const signal = rest[0].js_object;
    const stream = rest[1].js_object;
    const aborted = signal.properties.get("aborted");
    if (aborted != null and aborted.? == .boolean and aborted.?.boolean) {
        const reason = signal.properties.get("reason") orelse makeErrorWithCode(env, "The operation was aborted", "AbortError");
        destroyStream(env, stream, reason);
        return .{ .value = rest[1] };
    }
    const handler = bindHandler(env, "abortSignalHandler", rest[1], &.{rest[1]});
    if (signal.properties.get("@@listeners")) |listeners| {
        if (listeners == .array) listeners.array.elements.append(env.allocator, handler) catch {};
    }
    return .{ .value = rest[1] };
}

pub fn AbortSignalHandler(args: []Value, env: *Environment) Types.BuiltinResult {
    // args: [stream, event]
    if (args.len < 1 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const stream = args[0].js_object;
    var reason: Value = makeErrorWithCode(env, "The operation was aborted", "AbortError");
    if (args.len > 1 and args[1] == .js_object) {
        if (args[1].js_object.properties.get("target")) |target| {
            if (target == .js_object) {
                if (target.js_object.properties.get("reason")) |r| reason = r;
            }
        }
    }
    destroyStream(env, stream, reason);
    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    return .{ .value = .{ .void = {} } };
}

pub fn ModuleIsReadable(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    const rest = dropModuleReceiver(args);
    if (rest.len == 0 or rest[0] != .js_object or !isStreamObject(rest[0])) return .{ .value = .{ .null = {} } };
    const obj = rest[0].js_object;
    if (!readableSide(obj)) return .{ .value = .{ .null = {} } };
    return .{ .value = .{ .boolean = !propBool(obj, "@@ended", false) and !propBool(obj, "@@endEmitted", false) and !isDestroyed(obj) } };
}

pub fn ModuleIsWritable(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    const rest = dropModuleReceiver(args);
    if (rest.len == 0 or rest[0] != .js_object or !isStreamObject(rest[0])) return .{ .value = .{ .null = {} } };
    const obj = rest[0].js_object;
    if (!writableSide(obj)) return .{ .value = .{ .null = {} } };
    return .{ .value = .{ .boolean = !propBool(obj, "@@writableEnded", false) and !propBool(obj, "@@finished", false) and !isDestroyed(obj) } };
}

pub fn ModuleIsDestroyed(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    const rest = dropModuleReceiver(args);
    if (rest.len == 0 or rest[0] != .js_object or !isStreamObject(rest[0])) return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = isDestroyed(rest[0].js_object) } };
}

pub fn ModuleIsDisturbed(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    const rest = dropModuleReceiver(args);
    if (rest.len == 0 or rest[0] != .js_object or !isStreamObject(rest[0])) return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = propBool(rest[0].js_object, "@@disturbed", false) } };
}

pub fn ModuleIsErrored(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    const rest = dropModuleReceiver(args);
    if (rest.len == 0 or rest[0] != .js_object or !isStreamObject(rest[0])) return .{ .value = .{ .boolean = false } };
    const obj = rest[0].js_object;
    if (obj.properties.get("@@error")) |e| return .{ .value = e };
    return .{ .value = .{ .boolean = false } };
}

pub fn ModuleSetDefaultHighWaterMark(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    const rest = dropModuleReceiver(args);
    if (rest.len > 0) {
        default_hwm = switch (rest[0]) {
            .integer => |i| @max(i, 0),
            .float => |f| if (std.math.isNan(f) or f < 0) 0 else @intFromFloat(f),
            else => default_hwm,
        };
    }
    return .{ .value = .{ .void = {} } };
}

pub fn ModuleGetDefaultHighWaterMark(args: []Value, env: *Environment) Types.BuiltinResult {
    _ = env;
    _ = dropModuleReceiver(args);
    return .{ .value = .{ .integer = default_hwm } };
}

// --- Method name lists per class ---

const READABLE_METHOD_NAMES = [_][]const u8{
    "push", "read", "pause", "resume", "pipe", "unpipe", "wrap", "setEncoding", "isPaused", "destroy",
};
const WRITABLE_METHOD_NAMES = [_][]const u8{
    "write", "end", "cork", "uncork", "destroy",
};
const DUPLEX_METHOD_NAMES = [_][]const u8{
    "push", "read", "pause", "resume", "pipe", "unpipe", "wrap", "setEncoding", "isPaused", "destroy",
    "write", "end", "cork", "uncork",
};
const STREAM_METHOD_NAMES = DUPLEX_METHOD_NAMES;

const EMITTER_DELEGATES = [_]Types.BuiltinMethod{
    .{ .name = "on", .func = StreamOn },
    .{ .name = "addListener", .func = StreamAddListener },
    .{ .name = "once", .func = StreamOnce },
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

const READABLE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = ReadableConstructor },
    .{ .name = "push", .func = ReadablePush },
    .{ .name = "read", .func = ReadableRead },
    .{ .name = "pause", .func = ReadablePause },
    .{ .name = "resume", .func = ReadableResume },
    .{ .name = "pipe", .func = ReadablePipe },
    .{ .name = "unpipe", .func = ReadableUnpipe },
    .{ .name = "wrap", .func = ReadableWrap },
    .{ .name = "setEncoding", .func = ReadableSetEncoding },
    .{ .name = "isPaused", .func = ReadableIsPaused },
    .{ .name = "destroy", .func = StreamDestroy },
    .{ .name = "asyncIterator", .func = ReadableAsyncIterator },
    .{ .name = "asyncIteratorNext", .func = AsyncIteratorNext },
    .{ .name = "asyncIteratorReturn", .func = AsyncIteratorReturn },
    .{ .name = "pipeDataHandler", .func = PipeDataHandler },
    .{ .name = "pipeDrainHandler", .func = PipeDrainHandler },
    .{ .name = "pipeEndHandler", .func = PipeEndHandler },
    .{ .name = "pipeErrorHandler", .func = PipeErrorHandler },
    .{ .name = "pipelineErrorHandler", .func = PipelineErrorHandler },
    .{ .name = "pipelineDoneHandler", .func = PipelineDoneHandler },
    .{ .name = "finishedHandler", .func = FinishedHandler },
    .{ .name = "composeDataHandler", .func = ComposeDataHandler },
    .{ .name = "composeEndHandler", .func = ComposeEndHandler },
    .{ .name = "composeWrite", .func = ComposeWrite },
    .{ .name = "composeWriteCallback", .func = ComposeWriteCallback },
    .{ .name = "abortSignalHandler", .func = AbortSignalHandler },
    .{ .name = "fromAsyncResolve", .func = FromAsyncResolve },
    .{ .name = "fromAsyncReject", .func = FromAsyncReject },
    .{ .name = "writeCallback", .func = WritableWriteCallback },
    .{ .name = "transformCallback", .func = TransformCallback },
    .{ .name = "flushCallback", .func = FlushCallback },
    .{ .name = "drainMicrotask", .func = DrainMicrotask },
    .{ .name = "fromRead", .func = FromRead },
} ++ EMITTER_DELEGATES;

const WRITABLE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = WritableConstructor },
    .{ .name = "write", .func = WritableWrite },
    .{ .name = "end", .func = WritableEnd },
    .{ .name = "cork", .func = WritableCork },
    .{ .name = "uncork", .func = WritableUncork },
    .{ .name = "destroy", .func = StreamDestroy },
    .{ .name = "writeCallback", .func = WritableWriteCallback },
} ++ EMITTER_DELEGATES;

const DUPLEX_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = DuplexConstructor },
    .{ .name = "push", .func = ReadablePush },
    .{ .name = "read", .func = ReadableRead },
    .{ .name = "pause", .func = ReadablePause },
    .{ .name = "resume", .func = ReadableResume },
    .{ .name = "pipe", .func = ReadablePipe },
    .{ .name = "unpipe", .func = ReadableUnpipe },
    .{ .name = "wrap", .func = ReadableWrap },
    .{ .name = "setEncoding", .func = ReadableSetEncoding },
    .{ .name = "isPaused", .func = ReadableIsPaused },
    .{ .name = "destroy", .func = StreamDestroy },
    .{ .name = "asyncIterator", .func = ReadableAsyncIterator },
    .{ .name = "asyncIteratorNext", .func = AsyncIteratorNext },
    .{ .name = "asyncIteratorReturn", .func = AsyncIteratorReturn },
    .{ .name = "write", .func = WritableWrite },
    .{ .name = "end", .func = WritableEnd },
    .{ .name = "cork", .func = WritableCork },
    .{ .name = "uncork", .func = WritableUncork },
    .{ .name = "writeCallback", .func = WritableWriteCallback },
    .{ .name = "transformCallback", .func = TransformCallback },
    .{ .name = "flushCallback", .func = FlushCallback },
    .{ .name = "pipeDataHandler", .func = PipeDataHandler },
    .{ .name = "pipeDrainHandler", .func = PipeDrainHandler },
    .{ .name = "pipeEndHandler", .func = PipeEndHandler },
    .{ .name = "pipeErrorHandler", .func = PipeErrorHandler },
    .{ .name = "pipelineErrorHandler", .func = PipelineErrorHandler },
    .{ .name = "pipelineDoneHandler", .func = PipelineDoneHandler },
    .{ .name = "finishedHandler", .func = FinishedHandler },
    .{ .name = "composeDataHandler", .func = ComposeDataHandler },
    .{ .name = "composeEndHandler", .func = ComposeEndHandler },
    .{ .name = "composeWrite", .func = ComposeWrite },
    .{ .name = "composeWriteCallback", .func = ComposeWriteCallback },
    .{ .name = "abortSignalHandler", .func = AbortSignalHandler },
} ++ EMITTER_DELEGATES;

const TRANSFORM_ONLY_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = TransformConstructor },
    .{ .name = "push", .func = ReadablePush },
    .{ .name = "read", .func = ReadableRead },
    .{ .name = "pause", .func = ReadablePause },
    .{ .name = "resume", .func = ReadableResume },
    .{ .name = "pipe", .func = ReadablePipe },
    .{ .name = "unpipe", .func = ReadableUnpipe },
    .{ .name = "wrap", .func = ReadableWrap },
    .{ .name = "setEncoding", .func = ReadableSetEncoding },
    .{ .name = "isPaused", .func = ReadableIsPaused },
    .{ .name = "destroy", .func = StreamDestroy },
    .{ .name = "asyncIterator", .func = ReadableAsyncIterator },
    .{ .name = "asyncIteratorNext", .func = AsyncIteratorNext },
    .{ .name = "asyncIteratorReturn", .func = AsyncIteratorReturn },
    .{ .name = "write", .func = WritableWrite },
    .{ .name = "end", .func = WritableEnd },
    .{ .name = "cork", .func = WritableCork },
    .{ .name = "uncork", .func = WritableUncork },
    .{ .name = "writeCallback", .func = WritableWriteCallback },
    .{ .name = "transformCallback", .func = TransformCallback },
    .{ .name = "flushCallback", .func = FlushCallback },
    .{ .name = "pipeDataHandler", .func = PipeDataHandler },
    .{ .name = "pipeDrainHandler", .func = PipeDrainHandler },
    .{ .name = "pipeEndHandler", .func = PipeEndHandler },
    .{ .name = "pipeErrorHandler", .func = PipeErrorHandler },
    .{ .name = "pipelineErrorHandler", .func = PipelineErrorHandler },
    .{ .name = "pipelineDoneHandler", .func = PipelineDoneHandler },
    .{ .name = "finishedHandler", .func = FinishedHandler },
    .{ .name = "composeDataHandler", .func = ComposeDataHandler },
    .{ .name = "composeEndHandler", .func = ComposeEndHandler },
    .{ .name = "composeWrite", .func = ComposeWrite },
    .{ .name = "composeWriteCallback", .func = ComposeWriteCallback },
    .{ .name = "abortSignalHandler", .func = AbortSignalHandler },
} ++ EMITTER_DELEGATES;

const PASSTHROUGH_ONLY_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = PassThroughConstructor },
    .{ .name = "push", .func = ReadablePush },
    .{ .name = "read", .func = ReadableRead },
    .{ .name = "pause", .func = ReadablePause },
    .{ .name = "resume", .func = ReadableResume },
    .{ .name = "pipe", .func = ReadablePipe },
    .{ .name = "unpipe", .func = ReadableUnpipe },
    .{ .name = "wrap", .func = ReadableWrap },
    .{ .name = "setEncoding", .func = ReadableSetEncoding },
    .{ .name = "isPaused", .func = ReadableIsPaused },
    .{ .name = "destroy", .func = StreamDestroy },
    .{ .name = "asyncIterator", .func = ReadableAsyncIterator },
    .{ .name = "asyncIteratorNext", .func = AsyncIteratorNext },
    .{ .name = "asyncIteratorReturn", .func = AsyncIteratorReturn },
    .{ .name = "write", .func = WritableWrite },
    .{ .name = "end", .func = WritableEnd },
    .{ .name = "cork", .func = WritableCork },
    .{ .name = "uncork", .func = WritableUncork },
    .{ .name = "writeCallback", .func = WritableWriteCallback },
    .{ .name = "transformCallback", .func = TransformCallback },
    .{ .name = "flushCallback", .func = FlushCallback },
    .{ .name = "pipeDataHandler", .func = PipeDataHandler },
    .{ .name = "pipeDrainHandler", .func = PipeDrainHandler },
    .{ .name = "pipeEndHandler", .func = PipeEndHandler },
    .{ .name = "pipeErrorHandler", .func = PipeErrorHandler },
    .{ .name = "pipelineErrorHandler", .func = PipelineErrorHandler },
    .{ .name = "pipelineDoneHandler", .func = PipelineDoneHandler },
    .{ .name = "finishedHandler", .func = FinishedHandler },
    .{ .name = "composeDataHandler", .func = ComposeDataHandler },
    .{ .name = "composeEndHandler", .func = ComposeEndHandler },
    .{ .name = "composeWrite", .func = ComposeWrite },
    .{ .name = "composeWriteCallback", .func = ComposeWriteCallback },
    .{ .name = "abortSignalHandler", .func = AbortSignalHandler },
} ++ EMITTER_DELEGATES;

const STREAM_ONLY_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "constructor", .func = StreamConstructor },
    .{ .name = "push", .func = ReadablePush },
    .{ .name = "read", .func = ReadableRead },
    .{ .name = "pause", .func = ReadablePause },
    .{ .name = "resume", .func = ReadableResume },
    .{ .name = "pipe", .func = ReadablePipe },
    .{ .name = "unpipe", .func = ReadableUnpipe },
    .{ .name = "wrap", .func = ReadableWrap },
    .{ .name = "setEncoding", .func = ReadableSetEncoding },
    .{ .name = "isPaused", .func = ReadableIsPaused },
    .{ .name = "destroy", .func = StreamDestroy },
    .{ .name = "asyncIterator", .func = ReadableAsyncIterator },
    .{ .name = "asyncIteratorNext", .func = AsyncIteratorNext },
    .{ .name = "asyncIteratorReturn", .func = AsyncIteratorReturn },
    .{ .name = "write", .func = WritableWrite },
    .{ .name = "end", .func = WritableEnd },
    .{ .name = "cork", .func = WritableCork },
    .{ .name = "uncork", .func = WritableUncork },
    .{ .name = "writeCallback", .func = WritableWriteCallback },
    .{ .name = "transformCallback", .func = TransformCallback },
    .{ .name = "flushCallback", .func = FlushCallback },
    .{ .name = "pipeDataHandler", .func = PipeDataHandler },
    .{ .name = "pipeDrainHandler", .func = PipeDrainHandler },
    .{ .name = "pipeEndHandler", .func = PipeEndHandler },
    .{ .name = "pipeErrorHandler", .func = PipeErrorHandler },
    .{ .name = "pipelineErrorHandler", .func = PipelineErrorHandler },
    .{ .name = "pipelineDoneHandler", .func = PipelineDoneHandler },
    .{ .name = "finishedHandler", .func = FinishedHandler },
    .{ .name = "composeDataHandler", .func = ComposeDataHandler },
    .{ .name = "composeEndHandler", .func = ComposeEndHandler },
    .{ .name = "composeWrite", .func = ComposeWrite },
    .{ .name = "composeWriteCallback", .func = ComposeWriteCallback },
    .{ .name = "abortSignalHandler", .func = AbortSignalHandler },
} ++ EMITTER_DELEGATES;

const TRANSFORM_METHODS = TRANSFORM_ONLY_METHODS;
const STREAM_METHODS = STREAM_ONLY_METHODS ++ MODULE_METHODS;

pub const READABLE_OBJECT = Types.BuiltinObjectImpl{
    .name = "Readable",
    .methods = &READABLE_METHODS,
    .properties = &.{},
    .statics = &.{
        .{ .name = "from", .func = ReadableFrom },
    },
};

pub const WRITABLE_OBJECT = Types.BuiltinObjectImpl{
    .name = "Writable",
    .methods = &WRITABLE_METHODS,
    .properties = &.{},
};

pub const DUPLEX_OBJECT = Types.BuiltinObjectImpl{
    .name = "Duplex",
    .methods = &DUPLEX_METHODS,
    .properties = &.{},
};

pub const TRANSFORM_OBJECT = Types.BuiltinObjectImpl{
    .name = "Transform",
    .methods = &TRANSFORM_METHODS,
    .properties = &.{},
};

pub const PASSTHROUGH_OBJECT = Types.BuiltinObjectImpl{
    .name = "PassThrough",
    .methods = &PASSTHROUGH_ONLY_METHODS,
    .properties = &.{},
};

pub const STREAM_OBJECT = Types.BuiltinObjectImpl{
    .name = "Stream",
    .methods = &STREAM_METHODS,
    .properties = &.{},
};

pub const MODULE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "pipeline", .func = ModulePipeline },
    .{ .name = "pipelinePromise", .func = ModulePipelinePromise },
    .{ .name = "finished", .func = ModuleFinished },
    .{ .name = "finishedPromise", .func = ModuleFinishedPromise },
    .{ .name = "destroy", .func = ModuleDestroy },
    .{ .name = "addAbortSignal", .func = ModuleAddAbortSignal },
    .{ .name = "compose", .func = ModuleCompose },
    .{ .name = "duplexPair", .func = ModuleDuplexPair },
    .{ .name = "isReadable", .func = ModuleIsReadable },
    .{ .name = "isWritable", .func = ModuleIsWritable },
    .{ .name = "isDestroyed", .func = ModuleIsDestroyed },
    .{ .name = "isDisturbed", .func = ModuleIsDisturbed },
    .{ .name = "isErrored", .func = ModuleIsErrored },
    .{ .name = "setDefaultHighWaterMark", .func = ModuleSetDefaultHighWaterMark },
    .{ .name = "getDefaultHighWaterMark", .func = ModuleGetDefaultHighWaterMark },
};

/// Create a bare Readable instance (used by http's IncomingMessage).
pub fn newReadable(env: *Environment) ?*Ast.ObjectValue {
    var nopts = [_]Value{.{ .void = {} }};
    const res = ReadableConstructor(&nopts, env);
    if (res != .value or res.value != .js_object) return null;
    return res.value.js_object;
}

/// Push a chunk (or null for EOF) into a readable stream from Zig.
pub fn streamPush(env: *Environment, obj: *Ast.ObjectValue, chunk: Value) bool {
    return pushChunkInternal(env, obj, chunk);
}

/// Build the memoized `require("stream")` namespace object.
pub fn makeModule(env: *Environment) !Value {
    const root = env.root();
    const obj = try Ast.ObjectValue.initWithProto(root.allocator, root.objectPrototype());
    try root.objects.append(root.allocator, obj);
    obj.properties.put("Stream", .{ .object = @ptrCast(@alignCast(&STREAM_OBJECT)) }) catch {};
    obj.properties.put("Readable", .{ .object = @ptrCast(@alignCast(&READABLE_OBJECT)) }) catch {};
    obj.properties.put("Writable", .{ .object = @ptrCast(@alignCast(&WRITABLE_OBJECT)) }) catch {};
    obj.properties.put("Duplex", .{ .object = @ptrCast(@alignCast(&DUPLEX_OBJECT)) }) catch {};
    obj.properties.put("Transform", .{ .object = @ptrCast(@alignCast(&TRANSFORM_OBJECT)) }) catch {};
    obj.properties.put("PassThrough", .{ .object = @ptrCast(@alignCast(&PASSTHROUGH_OBJECT)) }) catch {};
    const mod_names = [_][]const u8{
        "pipeline", "finished", "destroy", "addAbortSignal", "compose", "duplexPair",
        "isReadable", "isWritable", "isDestroyed", "isDisturbed", "isErrored",
        "setDefaultHighWaterMark", "getDefaultHighWaterMark",
    };
    for (mod_names) |name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(env, "Stream", name) catch continue;
        obj.properties.put(name, stub) catch {};
    }
    const promises = try Ast.ObjectValue.initWithProto(root.allocator, root.objectPrototype());
    try root.objects.append(root.allocator, promises);
    const p_pipe = evaluator.createBuiltinInstanceMethodStub(env, "Stream", "pipelinePromise") catch return error.OutOfMemory;
    promises.properties.put("pipeline", p_pipe) catch {};
    const p_fin = evaluator.createBuiltinInstanceMethodStub(env, "Stream", "finishedPromise") catch return error.OutOfMemory;
    promises.properties.put("finished", p_fin) catch {};
    obj.properties.put("promises", .{ .js_object = promises }) catch {};
    return .{ .js_object = obj };
}
