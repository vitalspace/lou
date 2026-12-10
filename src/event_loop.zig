const std = @import("std");
const Types = @import("types/types.zig");
const Ast = @import("ast.zig");
const runtime = @import("types/runtime.zig");
const evaluator = @import("evaluator.zig");
const throwError = @import("builtins/error.zig").throwError;

const Value = Types.Value;
const Environment = Types.Environment;

fn timerDelay(value: ?Value) f64 {
    const raw = value orelse return 0;
    const n: f64 = switch (raw) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) 1 else 0,
        .null => 0,
        .void => 0,
        .string => |s| std.fmt.parseFloat(f64, std.mem.trim(u8, s, " \t\r\n")) catch 0,
        else => 0,
    };
    if (std.math.isNan(n) or n < 0) return 0;
    return n;
}

fn makeTimer(env: *Environment, callback: Value, delay_ms: f64, interval_ms: ?f64, extra_args: []const Value, is_immediate: bool) Value {
    const root = env.root();
    const args_copy = root.allocator.dupe(Value, extra_args) catch return .{ .void = {} };
    const id = root.next_timer_id;
    root.next_timer_id += 1;
    // A zero-delay timer created by another timer belongs to the next timers
    // phase; nudge it past immediates due in the current check phase.
    const defer_epsilon: f64 = if (root.in_timer_callback and delay_ms == 0) 0.001 else 0;
    root.event_timers.append(root.allocator, .{
        .id = id,
        .due_ms = root.event_now_ms + delay_ms + defer_epsilon,
        .delay_ms = delay_ms,
        .interval_ms = interval_ms,
        .callback = callback,
        .args = args_copy,
        .is_immediate = is_immediate,
    }) catch {
        root.allocator.free(args_copy);
        return .{ .void = {} };
    };
    const handle = Ast.ObjectValue.init(root.allocator) catch return .{ .integer = @intCast(id) };
    root.objects.append(root.allocator, handle) catch {};
    handle.properties.put("@@type", .{ .string = "Timeout" }) catch {};
    handle.properties.put("@@timer_id", .{ .integer = @intCast(id) }) catch {};
    handle.properties.put("@@timer_ref", .{ .boolean = true }) catch {};
    for ([_][]const u8{ "ref", "unref", "hasRef", "refresh", "close" }) |method_name| {
        const stub = evaluator.createBuiltinInstanceMethodStub(root, "Timeout", method_name) catch continue;
        handle.properties.put(method_name, stub) catch {};
    }
    return .{ .js_object = handle };
}

pub fn SetTimeout(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or !runtime.isCallable(args[0])) {
        return .{ .value = throwError(env, "TypeError", .{ .string = "setTimeout: callback must be a function" }) };
    }
    const extra: []const Value = if (args.len > 2) args[2..] else &[_]Value{};
    return .{ .value = makeTimer(env, args[0], timerDelay(if (args.len > 1) args[1] else null), null, extra, false) };
}

pub fn SetInterval(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or !runtime.isCallable(args[0])) {
        return .{ .value = throwError(env, "TypeError", .{ .string = "setInterval: callback must be a function" }) };
    }
    const delay = @max(timerDelay(if (args.len > 1) args[1] else null), 1);
    const extra: []const Value = if (args.len > 2) args[2..] else &[_]Value{};
    return .{ .value = makeTimer(env, args[0], delay, delay, extra, false) };
}

pub fn SetImmediate(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or !runtime.isCallable(args[0])) {
        return .{ .value = throwError(env, "TypeError", .{ .string = "setImmediate: callback must be a function" }) };
    }
    const extra: []const Value = if (args.len > 1) args[1..] else &[_]Value{};
    return .{ .value = makeTimer(env, args[0], 0, null, extra, true) };
}

fn timerId(value: Value) ?u64 {
    return switch (value) {
        .integer => |i| if (i > 0) @intCast(i) else null,
        .float => |f| if (f > 0 and f == @trunc(f)) @intFromFloat(f) else null,
        .js_object => |obj| blk: {
            const id = obj.properties.get("@@timer_id") orelse break :blk null;
            break :blk switch (id) {
                .integer => |i| if (i > 0) @intCast(i) else null,
                else => null,
            };
        },
        else => null,
    };
}

pub fn clearTimer(env: *Environment, handle: Value) bool {
    const id = timerId(handle) orelse return false;
    const root = env.root();
    for (root.event_timers.items) |*timer| {
        if (timer.id == id) {
            timer.cancelled = true;
            return true;
        }
    }
    return false;
}

pub fn ClearTimeout(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len > 0) _ = clearTimer(env, args[0]);
    return .{ .value = .{ .void = {} } };
}

pub fn ClearInterval(args: []const Value, env: *Environment) Types.BuiltinResult {
    return ClearTimeout(args, env);
}

pub fn ClearImmediate(args: []const Value, env: *Environment) Types.BuiltinResult {
    return ClearTimeout(args, env);
}

fn timerHandleId(value: Value) ?u64 {
    return timerId(value);
}

fn setHandleRef(env: *Environment, handle: Value, ref: bool) bool {
    const id = timerHandleId(handle) orelse return false;
    const root = env.root();
    for (root.event_timers.items) |*timer| {
        if (timer.id == id) {
            timer.ref = ref;
            if (handle == .js_object) handle.js_object.properties.put("@@timer_ref", .{ .boolean = ref }) catch {};
            return true;
        }
    }
    return false;
}

pub fn TimerRef(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len > 0) _ = setHandleRef(env, args[0], true);
    return .{ .value = if (args.len > 0) args[0] else Value{ .void = {} } };
}

pub fn TimerUnref(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len > 0) _ = setHandleRef(env, args[0], false);
    return .{ .value = if (args.len > 0) args[0] else Value{ .void = {} } };
}

pub fn TimerHasRef(args: []const Value, _: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .boolean = false } };
    if (args[0] == .js_object) {
        const ref = args[0].js_object.properties.get("@@timer_ref") orelse return .{ .value = .{ .boolean = true } };
        return .{ .value = .{ .boolean = ref == .boolean and ref.boolean } };
    }
    return .{ .value = .{ .boolean = true } };
}

pub fn TimerRefresh(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    const id = timerHandleId(args[0]) orelse return .{ .value = args[0] };
    const root = env.root();
    for (root.event_timers.items) |*timer| {
        if (timer.id == id) {
            timer.cancelled = false;
            timer.due_ms = root.event_now_ms + @max(timer.delay_ms, 1);
            break;
        }
    }
    return .{ .value = args[0] };
}

pub fn TimerClose(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len > 0) _ = clearTimer(env, args[0]);
    return .{ .value = .{ .void = {} } };
}

pub const TIMEOUT_OBJECT = Types.BuiltinObjectImpl{
    .name = "Timeout",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "ref", .func = TimerRef },
        .{ .name = "unref", .func = TimerUnref },
        .{ .name = "hasRef", .func = TimerHasRef },
        .{ .name = "refresh", .func = TimerRefresh },
        .{ .name = "close", .func = TimerClose },
    },
};

/// Queue a microtask in the same FIFO as Promise reactions so their relative
/// order follows enqueue order.
pub fn enqueueMicrotask(env: *Environment, callback: Value) void {
    const root = env.root();
    const wrapper = Ast.ObjectValue.init(root.allocator) catch return;
    root.objects.append(root.allocator, wrapper) catch return;
    wrapper.properties.put("@@native", .{ .string = "Microtask" }) catch return;
    wrapper.properties.put("callback", callback) catch return;
    root.promise_jobs.append(root.allocator, .{ .js_object = wrapper }) catch {};
}

pub fn QueueMicrotask(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or !runtime.isCallable(args[0])) {
        return .{ .value = throwError(env, "TypeError", .{ .string = "queueMicrotask: callback must be a function" }) };
    }
    enqueueMicrotask(env, args[0]);
    return .{ .value = .{ .void = {} } };
}

pub fn enqueueNextTick(env: *Environment, callback: Value, extra_args: []const Value) void {
    const root = env.root();
    const args_array = Ast.ArrayObject.init(root.allocator) catch return;
    root.arrays.append(root.allocator, args_array) catch return;
    for (extra_args) |arg| args_array.elements.append(root.allocator, arg) catch {};
    const wrapper = Ast.ObjectValue.init(root.allocator) catch return;
    root.objects.append(root.allocator, wrapper) catch return;
    wrapper.properties.put("@@native", .{ .string = "NextTick" }) catch return;
    wrapper.properties.put("callback", callback) catch return;
    wrapper.properties.put("args", .{ .array = args_array }) catch return;
    root.next_tick_jobs.append(root.allocator, .{ .js_object = wrapper }) catch {};
}

pub fn ProcessNextTick(args: []const Value, env: *Environment) Types.BuiltinResult {
    if (args.len < 1 or !runtime.isCallable(args[0])) {
        return .{ .value = throwError(env, "TypeError", .{ .string = "process.nextTick: callback must be a function" }) };
    }
    const extra: []const Value = if (args.len > 1) args[1..] else &[_]Value{};
    enqueueNextTick(env, args[0], extra);
    return .{ .value = .{ .void = {} } };
}

pub fn ProcessExit(args: []const Value, env: *Environment) Types.BuiltinResult {
    const code: u8 = switch (if (args.len > 0) args[0] else Value{ .void = {} }) {
        .integer => |i| if (i < 0) 0 else if (i > 255) 255 else @intCast(i),
        .float => |f| if (f < 0) 0 else if (f > 255) 255 else @intFromFloat(f),
        .boolean => |b| if (b) 1 else 0,
        .void, .null => 0,
        else => 0,
    };
    env.root().exit_code = code;
    std.process.exit(code);
}

pub fn ProcessCwd(_: []const Value, env: *Environment) Types.BuiltinResult {
    const io = env.io orelse return .{ .value = .{ .string = "." } };
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = std.Io.Dir.cwd().realPath(io, &buffer) catch return .{ .value = .{ .string = "." } };
    const cwd = env.allocator.dupe(u8, buffer[0..len]) catch return .{ .value = .{ .string = "." } };
    env.owned_strings.append(env.allocator, cwd) catch {};
    return .{ .value = .{ .string = cwd } };
}

/// Resolve `name` through the prototype chain (error instances carry
/// no own `name` since the slots migration).
fn chainName(obj: *const Ast.ObjectValue) ?Value {
    var cur: ?*const Ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get("name")) |n| return n;
        cur = o.prototype;
    }
    return null;
}

fn reportUncaught(env: *Environment, err: anyerror) void {
    if (env.throw_hit) {
        env.throw_hit = false;
        const reason = env.throw_value;
        env.throw_value = .{ .void = {} };
        switch (reason) {
            .js_object => |obj| {
                if (chainName(obj)) |name| {
                    if (name == .string) {
                        const msg = obj.properties.get("message") orelse Value{ .void = {} };
                        if (msg == .string) {
                            std.debug.print("Uncaught {s}: {s}\n", .{ name.string, msg.string });
                            return;
                        }
                    }
                }
            },
            else => {},
        }
        std.debug.print("Uncaught exception\n", .{});
        return;
    }
    std.debug.print("Uncaught error: {s}\n", .{@errorName(err)});
}

fn drainNextTicks(env: *Environment) bool {
    const root = env.root();
    var progress = false;
    while (root.next_tick_jobs.items.len > 0) {
        const job = root.next_tick_jobs.orderedRemove(0);
        progress = true;
        var callback = job;
        var tick_args: []Value = &[_]Value{};
        if (job == .js_object) {
            if (job.js_object.properties.get("@@native")) |native| {
                if (native == .string and std.mem.eql(u8, native.string, "NextTick")) {
                    callback = job.js_object.properties.get("callback") orelse Value{ .void = {} };
                    const args_value = job.js_object.properties.get("args") orelse Value{ .void = {} };
                    if (args_value == .array) tick_args = args_value.array.elements.items;
                }
            }
        }
        _ = evaluator.callFunctionValue(callback, tick_args, env, null) catch |err| {
            reportUncaught(env, err);
            root.exit_code = 1;
            return progress;
        };
        if (env.throw_hit) {
            reportUncaught(env, error.Thrown);
            root.exit_code = 1;
            return progress;
        }
    }
    return progress;
}

fn hasActivePoll(root: *Environment) bool {
    for (root.poll_handles.items) |handle| {
        if (handle.is_active(handle.ptr)) return true;
    }
    return false;
}

fn pollHandles(env: *Environment) void {
    const root = env.root();
    // Poll every handle, not only active ones: a completing source
    // (e.g. a finished client request) flips to inactive exactly when
    // its result must still be delivered on the main thread.
    for (root.poll_handles.items) |handle| {
        handle.poll(handle.ptr, env);
        if (root.exit_code != null) return;
    }
}

fn hasRefTimer(root: *Environment) bool {
    for (root.event_timers.items) |timer| {
        if (!timer.cancelled and timer.ref) return true;
    }
    return false;
}

fn findNextTimer(root: *Environment) ?usize {
    var best: ?usize = null;
    for (root.event_timers.items, 0..) |timer, i| {
        if (timer.cancelled) continue;
        if (best) |b| {
            const current = root.event_timers.items[b];
            if (timer.due_ms < current.due_ms or
                (timer.due_ms == current.due_ms and !timer.is_immediate and current.is_immediate) or
                (timer.due_ms == current.due_ms and timer.is_immediate == current.is_immediate and timer.id < current.id)) best = i;
        } else {
            best = i;
        }
    }
    return best;
}

fn rejectionReason(reason: Value, buffer: []u8) []const u8 {
    if (reason == .string) return reason.string;
    if (reason == .js_object) {
        const name = chainName(reason.js_object);
        const message = reason.js_object.properties.get("message");
        if (name != null and name.? == .string) {
            if (message != null and message.? == .string) {
                return std.fmt.bufPrint(buffer, "{s}: {s}", .{ name.?.string, message.?.string }) catch name.?.string;
            }
            return name.?.string;
        }
    }
    return "Unhandled promise rejection";
}

fn reportUnhandledRejections(env: *Environment) void {
    const root = env.root();
    var buffer: [512]u8 = undefined;
    for (root.objects.items) |object| {
        const tag = object.properties.get("@@type") orelse continue;
        if (tag != .string or !std.mem.eql(u8, tag.string, "Promise")) continue;
        const state = object.properties.get("@@promise_state") orelse continue;
        if (state != .string or !std.mem.eql(u8, state.string, "rejected")) continue;
        const handled = object.properties.get("@@handled") orelse Value{ .boolean = false };
        if (handled == .boolean and handled.boolean) continue;
        const reason = object.properties.get("@@promise_value") orelse Value{ .void = {} };
        std.debug.print("UnhandledPromiseRejection: {s}\n", .{rejectionReason(reason, &buffer)});
        object.properties.put("@@handled", .{ .boolean = true }) catch {};
        root.exit_code = 1;
    }
}

/// Run timers (advancing virtual time and sleeping like the main loop)
/// until `is_done` reports true or no ref timer remains. Used by
/// `awaitValue` so `await` on a timer-resolved promise yields its value
/// instead of `undefined`. Returns true when the condition was met.
pub fn runTimersUntil(env: *Environment, comptime ctx: type, context: ctx, is_done: *const fn (ctx, *Environment) bool) bool {
    const root = env.root();
    if (root.in_await_drain) return is_done(context, env);
    root.in_await_drain = true;
    defer root.in_await_drain = false;

    var iterations: usize = 0;
    while (root.exit_code == null) {
        iterations += 1;
        if (iterations > 100000) break;
        _ = drainNextTicks(env);
        evaluator.drainPromiseJobs(env);
        if (is_done(context, env)) return true;
        if (env.throw_hit) return is_done(context, env);
        pollHandles(env);
        _ = drainNextTicks(env);
        evaluator.drainPromiseJobs(env);
        if (is_done(context, env)) return true;
        if (!hasRefTimer(root) and !hasActivePoll(root)) break;
        const index = findNextTimer(root) orelse {
            if (root.io) |io| {
                std.Io.sleep(io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
            }
            continue;
        };
        const timer = root.event_timers.items[index];
        if (timer.due_ms > root.event_now_ms) {
            if (root.io) |io| {
                const wait_ms = timer.due_ms - root.event_now_ms;
                if (wait_ms > 0 and wait_ms < @as(f64, std.math.maxInt(i32))) {
                    const sleep_ms: f64 = if (hasActivePoll(root)) @min(wait_ms, 4.0) else wait_ms;
                    const duration = std.Io.Duration.fromMilliseconds(@intFromFloat(@ceil(sleep_ms)));
                    std.Io.sleep(io, duration, .awake) catch {};
                    if (sleep_ms < wait_ms) continue;
                }
            }
            root.event_now_ms = timer.due_ms;
        }
        if (timer.interval_ms) |interval| {
            const current = &root.event_timers.items[index];
            current.due_ms = root.event_now_ms + @max(interval, 1);
        } else {
            root.event_timers.items[index].cancelled = true;
        }
        const args = root.allocator.dupe(Value, timer.args) catch continue;
        defer root.allocator.free(args);
        root.in_timer_callback = true;
        defer root.in_timer_callback = false;
        _ = evaluator.callFunctionValue(timer.callback, args, env, null) catch {};
        if (env.throw_hit) return is_done(context, env);
    }
    _ = drainNextTicks(env);
    evaluator.drainPromiseJobs(env);
    return is_done(context, env);
}

pub fn runEventLoop(env: *Environment) void {
    const root = env.root();
    while (root.exit_code == null) {
        _ = drainNextTicks(env);
        evaluator.drainPromiseJobs(env);
        pollHandles(env);
        if (env.throw_hit) {
            reportUncaught(env, error.Thrown);
            root.exit_code = 1;
            break;
        }
        _ = drainNextTicks(env);
        evaluator.drainPromiseJobs(env);
        if (root.exit_code != null) break;
        if (!hasRefTimer(root) and !hasActivePoll(root)) break;
        const index = findNextTimer(root) orelse {
            // No timers pending but poll sources are active: wait briefly
            // and loop so their events keep being delivered.
            if (root.io) |io| {
                std.Io.sleep(io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
            }
            continue;
        };
        const timer = root.event_timers.items[index];
        if (timer.due_ms > root.event_now_ms) {
            // Advance real time too: timers must not fire early just because
            // the loop processes virtual time. With poll sources active,
            // sleep in short slices so their events are delivered promptly
            // instead of at the next timer deadline.
            if (root.io) |io| {
                const wait_ms = timer.due_ms - root.event_now_ms;
                if (wait_ms > 0 and wait_ms < @as(f64, std.math.maxInt(i32))) {
                    const sleep_ms: f64 = if (hasActivePoll(root)) @min(wait_ms, 4.0) else wait_ms;
                    const duration = std.Io.Duration.fromMilliseconds(@intFromFloat(@ceil(sleep_ms)));
                    std.Io.sleep(io, duration, .awake) catch {};
                    if (sleep_ms < wait_ms) continue;
                }
            }
            root.event_now_ms = timer.due_ms;
        }
        // Reschedule intervals before running the callback so a callback that
        // clears its own interval is not run again.
        if (timer.interval_ms) |interval| {
            const current = &root.event_timers.items[index];
            current.due_ms = root.event_now_ms + @max(interval, 1);
        } else {
            root.event_timers.items[index].cancelled = true;
        }
        const args = root.allocator.dupe(Value, timer.args) catch continue;
        defer root.allocator.free(args);
        root.in_timer_callback = true;
        defer root.in_timer_callback = false;
        _ = evaluator.callFunctionValue(timer.callback, args, env, null) catch |err| {
            reportUncaught(env, err);
            root.exit_code = 1;
            break;
        };
        if (env.throw_hit) {
            reportUncaught(env, error.Thrown);
            root.exit_code = 1;
            break;
        }
    }
    // Drain the remaining microtask/nextTick work after the last timer.
    while (root.exit_code == null) {
        const had_ticks = drainNextTicks(env);
        const before = root.promise_jobs.items.len;
        evaluator.drainPromiseJobs(env);
        if (!had_ticks and before == root.promise_jobs.items.len) break;
    }
    if (root.exit_code == null) reportUnhandledRejections(env);
}