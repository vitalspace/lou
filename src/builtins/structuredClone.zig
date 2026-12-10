//! `structuredClone` builtin.
//!
//! Clones the value graph, preserving cycles and shared references. The
//! implementation covers the structured-clone data types Lou models today:
//! plain objects, arrays, Date, RegExp, Map, Set, Error objects, ArrayBuffer,
//! SharedArrayBuffer, DataView and typed arrays. Functions, symbols, proxies
//! and other executable values raise a DataCloneError.

const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const typedArray = @import("typedarray.zig");
const proxyMod = @import("proxy.zig");
const functionMod = @import("function/function.zig");
const throwError = @import("error.zig").throwError;

const CloneCtx = struct {
    env: *Types.Environment,
    seen: std.AutoHashMap(usize, Types.Value),

    fn init(env: *Types.Environment) CloneCtx {
        return .{
            .env = env,
            .seen = std.AutoHashMap(usize, Types.Value).init(env.allocator),
        };
    }

    fn deinit(self: *CloneCtx) void {
        self.seen.deinit();
    }

    fn dataCloneError(self: *CloneCtx, message: []const u8) error{Thrown} {
        _ = throwError(self.env, "DataCloneError", .{ .string = message });
        return error.Thrown;
    }

    fn cloneProperties(self: *CloneCtx, source: *Ast.ObjectValue, target: *Ast.ObjectValue) !void {
        var it = source.properties.map.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            if (std.mem.eql(u8, key, typedArray.BUFFER_BYTES_KEY)) continue;
            const cloned = try self.clone(entry.value_ptr.*);
            try target.properties.put(key, cloned);
        }
        // Internal slots (Set/Map/Date/Intl data) are not properties,
        // but structured clone must deep-copy them or the clone would
        // lose its [[SetData]]/[[DateValue]]/… state.
        var slot_it = source.slots.iterator();
        while (slot_it.next()) |entry| {
            const cloned = try self.clone(entry.value_ptr.*);
            try target.slotSet(entry.key_ptr.*, cloned);
        }
    }

    fn cloneArrayBuffer(self: *CloneCtx, value: Types.Value) !Types.Value {
        const source = value.js_object;
        if (typedArray.bufferIsDetached(value)) return self.dataCloneError("ArrayBuffer is detached");
        const raw = source.properties.get(typedArray.BUFFER_BYTES_KEY) orelse return self.dataCloneError("Invalid ArrayBuffer");
        if (raw != .string) return self.dataCloneError("Invalid ArrayBuffer");

        const bytes = try self.env.allocator.alloc(u8, raw.string.len);
        @memcpy(bytes, raw.string);
        try self.env.owned_strings.append(self.env.allocator, bytes);

        const target = try Ast.ObjectValue.init(self.env.allocator);
        try self.env.objects.append(self.env.allocator, target);
        self.seen.put(@intFromPtr(source), .{ .js_object = target }) catch {};
        try target.properties.put(typedArray.BUFFER_BYTES_KEY, .{ .string = bytes });
        try self.cloneProperties(source, target);
        return .{ .js_object = target };
    }

    fn cloneRegexp(self: *CloneCtx, value: Types.Value) !Types.Value {
        const source = value.regexp;
        const target = try Ast.RegExpValue.init(self.env.allocator, source.pattern, source.flags);
        try self.env.regexp_objects.append(self.env.allocator, target);
        self.seen.put(@intFromPtr(source), .{ .regexp = target }) catch {};
        return .{ .regexp = target };
    }

    fn cloneArray(self: *CloneCtx, value: Types.Value) !Types.Value {
        const source = value.array;
        const target = if (source.extras != null)
            try Ast.ArrayObject.initExtras(self.env.allocator)
        else
            try Ast.ArrayObject.init(self.env.allocator);
        try self.env.arrays.append(self.env.allocator, target);
        self.seen.put(@intFromPtr(source), .{ .array = target }) catch {};

        try target.elements.ensureTotalCapacity(self.env.allocator, source.elements.items.len);
        for (source.elements.items) |element| {
            if (element == .hole) {
                target.elements.appendAssumeCapacity(element);
            } else {
                target.elements.appendAssumeCapacity(try self.clone(element));
            }
        }
        if (source.extras) |extras| {
            const target_extras = target.extras orelse try Ast.ObjectValue.init(self.env.allocator);
            target.extras = target_extras;
            try self.cloneProperties(extras, target_extras);
        }
        return .{ .array = target };
    }

    fn cloneObject(self: *CloneCtx, value: Types.Value) !Types.Value {
        const source = value.js_object;
        if (proxyMod.isProxy(value)) return self.dataCloneError("Proxy objects cannot be cloned");
        if (functionMod.isBoundFunction(source)) return self.dataCloneError("Functions cannot be cloned");

        if (typedArray.isArrayBuffer(value)) return self.cloneArrayBuffer(value);

        const target = try Ast.ObjectValue.init(self.env.allocator);
        try self.env.objects.append(self.env.allocator, target);
        target.prototype = source.prototype;
        self.seen.put(@intFromPtr(source), .{ .js_object = target }) catch {};
        try self.cloneProperties(source, target);
        return .{ .js_object = target };
    }

    fn clone(self: *CloneCtx, value: Types.Value) anyerror!Types.Value {
        switch (value) {
            .integer, .float, .string, .boolean, .null, .void, .big_int => return value,
            .hole => return .{ .void = {} },
            .symbol => return self.dataCloneError("Symbol values cannot be cloned"),
            .function, .closure, .generator, .object, .iterator, .array_iterator => return self.dataCloneError("Functions cannot be cloned"),
            .regexp => |source| {
                if (self.seen.get(@intFromPtr(source))) |cached| return cached;
                return self.cloneRegexp(value);
            },
            .array => |source| {
                if (self.seen.get(@intFromPtr(source))) |cached| return cached;
                return self.cloneArray(value);
            },
            .js_object => |source| {
                if (self.seen.get(@intFromPtr(source))) |cached| return cached;
                return self.cloneObject(value);
            },
        }
    }
};

fn cloneArrayBufferValue(ctx: *CloneCtx, value: Types.Value) !Types.Value {
    if (!typedArray.isArrayBuffer(value)) {
        _ = throwError(ctx.env, "TypeError", .{ .string = "Transfer list contains a non-ArrayBuffer value" });
        return error.Thrown;
    }
    if (value.js_object.properties.get(typedArray.TYPE_KEY)) |tag| {
        if (tag == .string and std.mem.eql(u8, tag.string, "SharedArrayBuffer")) {
            return ctx.dataCloneError("SharedArrayBuffer cannot be transferred");
        }
    }
    if (typedArray.bufferIsDetached(value)) {
        return ctx.dataCloneError("ArrayBuffer is detached");
    }
    const key = @intFromPtr(value.js_object);
    if (ctx.seen.get(key)) |cached| return cached;
    return ctx.cloneArrayBuffer(value);
}

pub fn StructuredClone(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    if (args.len == 0) return .{ .value = .{ .void = {} } };

    var ctx = CloneCtx.init(env);
    defer ctx.deinit();

    var transferred = std.ArrayList(Types.Value).empty;
    defer transferred.deinit(env.allocator);

    if (args.len >= 2 and args[1] == .js_object) {
        if (args[1].js_object.properties.get("transfer")) |list| {
            if (list == .array) {
                for (list.array.elements.items) |entry| {
                    if (entry == .hole) continue;
                    const key = if (entry == .js_object) @intFromPtr(entry.js_object) else 0;
                    const already = ctx.seen.get(key) != null;
                    if (!already) {
                        const cloned = cloneArrayBufferValue(&ctx, entry) catch return fail;
                        transferred.append(env.allocator, entry) catch return fail;
                        ctx.seen.put(key, cloned) catch {};
                    } else {
                        _ = throwError(env, "DataCloneError", .{ .string = "Transfer list contains duplicate values" });
                        return fail;
                    }
                }
            } else if (list != .void and list != .null) {
                _ = throwError(env, "TypeError", .{ .string = "transfer must be an array" });
                return fail;
            }
        }
    }

    const cloned = ctx.clone(args[0]) catch |err| switch (err) {
        error.Thrown => return fail,
        else => return fail,
    };
    if (env.throw_hit) return fail;

    // The transfer list detaches the source buffers once cloning succeeds.
    for (transferred.items) |source| {
        typedArray.detachBuffer(env, source);
    }

    return .{ .value = cloned };
}
