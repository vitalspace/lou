const std = @import("std");
const Types = @import("../types/types.zig");

/// List of all 9 Error class names used by the hierarchy check
/// for `e instanceof Error` (which must match ALL error subclasses).
pub const ERROR_SUBTYPES = [_][]const u8{
    "Error",
    "TypeError",
    "RangeError",
    "ReferenceError",
    "SyntaxError",
    "EvalError",
    "URIError",
    "AggregateError",
    "SuppressedError",
};

/// Build an Error class instance as a `.js_object` with:
///   `@@type      = "Error"`     (string literal — used by MethodCall to
///                                dispatch `.toString()`)
///   `@@subtype   = <subtype>`   (used by `instanceof` to discriminate subclasses)
///   `name        = <subtype>`   (display name, e.g. `e.name === "TypeError"`)
///   `message     = <message>`   (first arg coerced to string, or "" if absent)
///
/// Memory ownership:
///   - The new `ObjectValue` is appended to `env.objects` (freed on env deinit).
///   - All owned strings (typed duplicates) are appended to `env.owned_strings`
///     so they outlive the constructor call and are released on env deinit.
///   - `@@type` uses a static-literal `"Error"` — same shape as `Date.@@type`
///     in `date/constructor.zig`, no allocation / no leak risk.
///
/// On any alloc failure we explicitly `alloc.free()` the just-allocated
/// dangling string AND pop/deinit the partial object, so the env stays
/// consistent. (Pattern matches `date/constructor.zig`.)
/// Build an Error class instance via `makeErrorObject` AND throw it via the
/// environment's throw state (`throw_value` + `throw_hit`). Returns `.void`
/// so the caller can `return throwError(env, "RangeError", msg)` directly.
///
/// Use from any path that needs to surface a JS exception (e.g. an infix
/// operator that detects a runtime error). The caller must NOT also `return
/// try` the value as if it were a normal evaluation — the throw state is
/// what unrolls through `try { } catch(e)`, the returned `.void` is what
/// reaches the catch-block binding.
///
/// Memory: the new `ObjectValue` is appended to `env.objects` by
/// `makeErrorObject`; storing the same pointer in `env.throw_value` is just
/// an additional reference. No double-free risk because the lifecycle is
/// exclusively owned by `env.objects` + the env's `deinit`.
pub fn throwError(env: *Types.Environment, subtype: []const u8, message_arg: ?Types.Value) Types.Value {
    const result = makeErrorObject(env, subtype, message_arg, null);
    switch (result) {
        .value => |val| {
            if (val == .js_object) {
                env.throw_value = val;
                env.throw_hit = true;
            }
        },
        .void => {},
    }
    return .{ .void = {} };
}

fn makeErrorObject(env: *Types.Environment, subtype: []const u8, message_arg: ?Types.Value, options_arg: ?Types.Value) Types.BuiltinResult {
    const alloc = env.allocator;
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };

    const obj = Types.ObjectValue.init(alloc) catch return fail;
    env.objects.append(alloc, obj) catch {
        obj.deinit();
        return fail;
    };

    const name_owned = alloc.dupe(u8, subtype) catch {
        _ = env.objects.pop();
        obj.deinit();
        return fail;
    };
    env.owned_strings.append(alloc, name_owned) catch {
        alloc.free(name_owned);
        _ = env.objects.pop();
        obj.deinit();
        return fail;
    };

    // Link the instance into the prototype chain of its concrete error type
    // (TypeError.prototype, ...), falling back to Error.prototype.
    obj.prototype = env.getBuiltinPrototype(subtype) orelse env.getBuiltinPrototype("Error");
    // Static-literal `@@type` — matches Date pattern, no allocation needed.
    obj.slotSet("@@type", .{ .string = "Error" }) catch {};
    obj.slotSet("@@subtype", .{ .string = name_owned }) catch {};
    // No own `name`/`constructor` for the standard error types: both
    // resolve through the prototype chain (`TypeError.prototype.name`,
    // `.constructor`), as in Node. `@@subtype` keeps the concrete type
    // for brand checks. Non-standard subtypes (DOMException-style
    // names like "DataCloneError"/"TypeMismatchError") have no
    // prototype carrying their name, so they keep an own `name`.
    if (Types.errorPrototypeName(subtype) == null) {
        obj.properties.put("name", .{ .string = name_owned }) catch {};
    }

    // `message`: coerce first arg to string, fallback to "" on failure.
    const message_owned: []const u8 = blk: {
        const arg = message_arg orelse break :blk "";
        break :blk switch (arg) {
            .string => |s| blk2: {
                if (s.len == 0) break :blk2 "";
                const dup = alloc.dupe(u8, s) catch break :blk2 "";
                env.owned_strings.append(alloc, dup) catch {
                    alloc.free(dup);
                    break :blk2 "";
                };
                break :blk2 dup;
            },
            .integer => |i| blk2: {
                var buf: [32]u8 = undefined;
                const w = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break :blk2 "";
                const dup = alloc.dupe(u8, buf[0..w.len]) catch break :blk2 "";
                env.owned_strings.append(alloc, dup) catch {
                    alloc.free(dup);
                    break :blk2 "";
                };
                break :blk2 dup;
            },
            .float => |f| blk2: {
                if (std.math.isNan(f)) {
                    const dup = alloc.dupe(u8, "NaN") catch break :blk2 "";
                    env.owned_strings.append(alloc, dup) catch {
                        alloc.free(dup);
                        break :blk2 "";
                    };
                    break :blk2 dup;
                }
                var buf: [64]u8 = undefined;
                const w = std.fmt.bufPrint(&buf, "{d}", .{f}) catch break :blk2 "";
                const dup = alloc.dupe(u8, buf[0..w.len]) catch break :blk2 "";
                env.owned_strings.append(alloc, dup) catch {
                    alloc.free(dup);
                    break :blk2 "";
                };
                break :blk2 dup;
            },
            .boolean => |b| blk2: {
                const dup = alloc.dupe(u8, if (b) "true" else "false") catch break :blk2 "";
                env.owned_strings.append(alloc, dup) catch {
                    alloc.free(dup);
                    break :blk2 "";
                };
                break :blk2 dup;
            },
            .void => blk2: {
                const dup = alloc.dupe(u8, "undefined") catch break :blk2 "";
                env.owned_strings.append(alloc, dup) catch {
                    alloc.free(dup);
                    break :blk2 "";
                };
                break :blk2 dup;
            },
            .null => blk2: {
                const dup = alloc.dupe(u8, "null") catch break :blk2 "";
                env.owned_strings.append(alloc, dup) catch {
                    alloc.free(dup);
                    break :blk2 "";
                };
                break :blk2 dup;
            },
            .big_int => |bi| blk2: {
                const digits = bi.toString(alloc) catch break :blk2 "";
                env.owned_strings.append(alloc, digits) catch {
                    alloc.free(digits);
                    break :blk2 "";
                };
                break :blk2 digits;
            },
            else => "",
        };
    };
    obj.properties.put("message", .{ .string = message_owned }) catch {};

    // Capture `Error.stack` from the trace frames (innermost first).
    // Frame lines come from call-site tracking (setTraceLine); the
    // script-level frame (if any) has no function frame of its own.
    {
        const root = env.root();
        const file: []const u8 = if (root.source_name.len > 0) root.source_name else "<anonymous>";
        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(alloc);
        buf.appendSlice(alloc, subtype) catch {};
        if (message_owned.len > 0) {
            buf.appendSlice(alloc, ": ") catch {};
            buf.appendSlice(alloc, message_owned) catch {};
        }
        if (root.trace_frames.items.len == 0) {
            const line: u32 = @max(root.current_call_line, 1);
            if (std.fmt.allocPrint(alloc, "\n    at {s}:{d}:1", .{ file, line })) |piece| {
                buf.appendSlice(alloc, piece) catch {};
                alloc.free(piece);
            } else |_| {}
        } else {
            var idx: usize = root.trace_frames.items.len;
            while (idx > 0) {
                idx -= 1;
                const frame = root.trace_frames.items[idx];
                const line: u32 = @max(frame.line, 1);
                const piece = if (frame.name.len > 0 and !std.mem.eql(u8, frame.name, "<anonymous>"))
                    std.fmt.allocPrint(alloc, "\n    at {s} ({s}:{d}:1)", .{ frame.name, file, line })
                else
                    std.fmt.allocPrint(alloc, "\n    at {s}:{d}:1", .{ file, line });
                if (piece) |p| {
                    buf.appendSlice(alloc, p) catch {};
                    alloc.free(p);
                } else |_| {}
            }
        }
        if (buf.toOwnedSlice(alloc)) |stack_owned| {
            env.owned_strings.append(alloc, stack_owned) catch {
                alloc.free(stack_owned);
            };
            obj.properties.put("stack", .{ .string = stack_owned }) catch {};
        } else |_| {}
    }

    // ES2022 error cause: installed only when the options object has an
    // own "cause" property, as a non-enumerable own data property.
    if (options_arg) |opts| {
        const cause_val: ?Types.Value = switch (opts) {
            .js_object => |o| o.properties.get("cause"),
            .object => |ob| blk: {
                const impl: *const Types.BuiltinObjectImpl = @ptrCast(@alignCast(ob));
                break :blk impl.getProperty("cause");
            },
            else => null,
        };
        if (cause_val) |cv| {
            obj.properties.put("cause", cv) catch {};
        }
    }

    // Error own properties are non-enumerable in Node/V8
    // (Object.keys(new Error()) === []): message, stack and cause are
    // own non-enumerable data properties; name/constructor live on
    // the prototype (except `name` for non-standard subtypes above).
    for ([_][]const u8{ "name", "message", "stack", "cause" }) |key| {
        if (obj.properties.contains(key)) {
            obj.setDescriptor(key, .{ .writable = true, .enumerable = false, .configurable = true }) catch {};
        }
    }

    return .{ .value = .{ .js_object = obj } };
}

pub fn ErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return makeErrorObject(env, "Error", if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null);
}

pub fn TypeErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return makeErrorObject(env, "TypeError", if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null);
}

pub fn RangeErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return makeErrorObject(env, "RangeError", if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null);
}

pub fn ReferenceErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return makeErrorObject(env, "ReferenceError", if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null);
}

pub fn SyntaxErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return makeErrorObject(env, "SyntaxError", if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null);
}

pub fn EvalErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return makeErrorObject(env, "EvalError", if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null);
}

pub fn URIErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return makeErrorObject(env, "URIError", if (args.len > 0) args[0] else null, if (args.len > 1) args[1] else null);
}

/// `AggregateError(errors, message, options)` — copies the iterable
/// `errors` into an own non-enumerable `errors` array.
pub fn AggregateErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] == .void) {
        _ = throwError(env, "TypeError", .{ .string = "undefined is not iterable (cannot read property Symbol(Symbol.iterator))" });
        return .{ .value = .{ .void = {} } };
    }
    const errors_arr = Types.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, errors_arr) catch {
        errors_arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    if (args.len > 0) {
        switch (args[0]) {
            .array => |arr| {
                for (arr.elements.items) |el| {
                    if (el == .hole) {
                        errors_arr.elements.append(env.allocator, .{ .void = {} }) catch {};
                    } else {
                        errors_arr.elements.append(env.allocator, el) catch {};
                    }
                }
            },
            .string => |s| {
                var i: usize = 0;
                while (i < s.len) {
                    const seq_len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
                    const end = @min(i + seq_len, s.len);
                    const ch = env.allocator.dupe(u8, s[i..end]) catch break;
                    env.owned_strings.append(env.allocator, ch) catch {};
                    errors_arr.elements.append(env.allocator, .{ .string = ch }) catch {};
                    i = end;
                }
            },
            else => {
                _ = throwError(env, "TypeError", .{ .string = "AggregateError errors must be iterable" });
                return .{ .value = .{ .void = {} } };
            },
        }
    }
    const result = makeErrorObject(env, "AggregateError", if (args.len > 1) args[1] else null, if (args.len > 2) args[2] else null);
    if (result == .value and result.value == .js_object) {
        const obj = result.value.js_object;
        obj.properties.put("errors", .{ .array = errors_arr }) catch {};
        obj.setDescriptor("errors", .{ .writable = true, .enumerable = false, .configurable = true }) catch {};
    }
    return result;
}

/// `SuppressedError(error, suppressed, message)` — Error subclass whose
/// instances also carry own non-enumerable `error` and `suppressed`
/// properties (ES2025 explicit resource management).
pub fn SuppressedErrorConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const result = makeErrorObject(env, "SuppressedError", if (args.len > 2) args[2] else null, null);
    if (result == .value and result.value == .js_object) {
        const obj = result.value.js_object;
        obj.properties.put("error", if (args.len > 0) args[0] else .{ .void = {} }) catch {};
        obj.properties.put("suppressed", if (args.len > 1) args[1] else .{ .void = {} }) catch {};
        obj.setDescriptor("error", .{ .writable = true, .enumerable = false, .configurable = true }) catch {};
        obj.setDescriptor("suppressed", .{ .writable = true, .enumerable = false, .configurable = true }) catch {};
    }
    return result;
}

/// `Error.isError(arg)` — true when `arg` carries the Error internal
/// brand (@@type "Error" in Lou's representation).
pub fn ErrorIsError(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .boolean = false } };
    const tag = args[0].js_object.slotGet("@@type") orelse return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = tag == .string and std.mem.eql(u8, tag.string, "Error") } };
}

/// `Error.prototype.toString()` — returns `"<name>: <message>"` or just
/// `"<name>"` if message is empty (per ES2025).
pub fn ErrorToString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1) return .{ .value = .{ .void = {} } };
    if (args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = args[0].js_object;

    const name: []const u8 = blk: {
        var cur: ?*Types.ObjectValue = obj;
        while (cur) |o| {
            if (o.properties.get("name")) |n| {
                if (n == .string and n.string.len > 0) break :blk n.string;
            }
            cur = o.prototype;
        }
        break :blk "Error";
    };
    const message: []const u8 = blk: {
        if (obj.properties.get("message")) |m| {
            if (m == .string) break :blk m.string;
        }
        break :blk "";
    };

    // Use shared allocator idioms instead of ArrayList to dodge managed-
    // vs-unmanaged API confusion that was silently swallowing into void.
    const owned: []const u8 = if (message.len > 0)
        std.fmt.allocPrint(env.allocator, "{s}: {s}", .{ name, message }) catch {
            return .{ .value = .{ .void = {} } };
        }
    else
        env.allocator.dupe(u8, name) catch {
            return .{ .value = .{ .void = {} } };
        };
    env.owned_strings.append(env.allocator, owned) catch {
        env.allocator.free(owned);
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .string = owned } };
}

/// `Error.captureStackTrace(target, constructorOpt)` — installs an own
/// `stack` string on `target` captured from the current trace frames
/// (Node API), formatted like an Error stack.
pub fn ErrorCaptureStackTrace(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    if (args.len == 0 or args[0] != .js_object) {
        _ = throwError(env, "TypeError", .{ .string = "captureStackTrace requires an object" });
        return fail;
    }
    const target = args[0].js_object;
    const alloc = env.allocator;
    const root = env.root();
    const file: []const u8 = if (root.source_name.len > 0) root.source_name else "<anonymous>";
    var name: []const u8 = "Error";
    {
        var cur: ?*Types.ObjectValue = target;
        while (cur) |o| {
            if (o.properties.get("name")) |n| {
                if (n == .string and n.string.len > 0) {
                    name = n.string;
                    break;
                }
            }
            cur = o.prototype;
        }
    }
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(alloc);
    buf.appendSlice(alloc, name) catch {};
    if (target.properties.get("message")) |m| {
        if (m == .string and m.string.len > 0) {
            buf.appendSlice(alloc, ": ") catch {};
            buf.appendSlice(alloc, m.string) catch {};
        }
    }
    if (root.trace_frames.items.len == 0) {
        const line: u32 = @max(root.current_call_line, 1);
        if (std.fmt.allocPrint(alloc, "\n    at {s}:{d}:1", .{ file, line })) |piece| {
            buf.appendSlice(alloc, piece) catch {};
            alloc.free(piece);
        } else |_| {}
    } else {
        var idx: usize = root.trace_frames.items.len;
        while (idx > 0) {
            idx -= 1;
            const frame = root.trace_frames.items[idx];
            const line: u32 = @max(frame.line, 1);
            const piece = if (frame.name.len > 0 and !std.mem.eql(u8, frame.name, "<anonymous>"))
                std.fmt.allocPrint(alloc, "\n    at {s} ({s}:{d}:1)", .{ frame.name, file, line })
            else
                std.fmt.allocPrint(alloc, "\n    at {s}:{d}:1", .{ file, line });
            if (piece) |p| {
                buf.appendSlice(alloc, p) catch {};
                alloc.free(p);
            } else |_| {}
        }
    }
    if (buf.toOwnedSlice(alloc)) |stack_owned| {
        env.owned_strings.append(alloc, stack_owned) catch {
            alloc.free(stack_owned);
            return fail;
        };
        target.properties.put("stack", .{ .string = stack_owned }) catch {};
        target.setDescriptor("stack", .{ .writable = true, .enumerable = false, .configurable = true }) catch {};
    } else |_| {}
    return fail;
}

pub const ERROR_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "toString", .func = ErrorToString },
};

pub const ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "Error",
    .methods = &ERROR_METHODS,
    .statics = &.{
        .{ .name = "isError", .func = ErrorIsError, .length = 1 },
        .{ .name = "captureStackTrace", .func = ErrorCaptureStackTrace, .length = 2 },
    },
    .properties = &.{
        .{ .name = "stackTraceLimit", .value = .{ .integer = 10 } },
    },
};

/// BuiltinObject entries for each Error subtype so `instanceof` works
/// (e.g. `e instanceof SyntaxError`). Each needs a `.name` matching the
/// constructor name so the `instanceof` handler can compare.
pub const SYNTAX_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "SyntaxError",
    .methods = &.{},
};
pub const TYPE_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "TypeError",
    .methods = &.{},
};
pub const RANGE_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "RangeError",
    .methods = &.{},
};
pub const REFERENCE_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "ReferenceError",
    .methods = &.{},
};
pub const EVAL_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "EvalError",
    .methods = &.{},
};
pub const URI_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "URIError",
    .methods = &.{},
};
pub const AGGREGATE_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "AggregateError",
    .methods = &.{},
};
pub const SUPPRESSED_ERROR_OBJECT = Types.BuiltinObjectImpl{
    .name = "SuppressedError",
    .methods = &.{},
};

const testing = std.testing;

// Helper: assert that an object's property `key` (resolved through the
// prototype chain, like a JS read) is the given string.
fn expectPropString(obj: *const Types.ObjectValue, key: []const u8, expected: []const u8) !void {
    var cur: ?*const Types.ObjectValue = obj;
    while (cur) |o| {
        if (o.slotGet(key) orelse o.properties.get(key)) |v| {
            if (v != .string) return error.TestExpectedStringProperty;
            try testing.expectEqualStrings(expected, v.string);
            return;
        }
        cur = o.prototype;
    }
    std.debug.print("missing key: {s}\n", .{key});
    return error.TestExpectedProperty;
}

test "Error() with no args creates Error name and empty message" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const result = ErrorConstructor(&[_]Types.Value{}, &env);
    try testing.expect(result == .value);
    try testing.expect(result.value == .js_object);
    const obj = result.value.js_object;

    try expectPropString(obj, "name", "Error");
    // `@@type` is a static-literal "Error" (allocated nowhere).
    try expectPropString(obj, "@@type", "Error");
    try expectPropString(obj, "@@subtype", "Error");
    try expectPropString(obj, "message", "");

    // `name` is NOT an own property: it resolves through the prototype
    // (`Error.prototype.name`), and `@@subtype` carries the type for
    // brand checks. Same for `constructor`.
    try testing.expect(obj.properties.get("name") == null);
    try testing.expect(obj.properties.get("constructor") == null);
}

test "Error(string) sets message verbatim" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const msg = try testing.allocator.dupe(u8, "boom!");
    env.owned_strings.append(testing.allocator, msg) catch {};

    var args = [_]Types.Value{.{ .string = msg }};
    const result = ErrorConstructor(&args, &env);
    try testing.expect(result.value == .js_object);
    try expectPropString(result.value.js_object, "name", "Error");
    try expectPropString(result.value.js_object, "message", "boom!");
}

test "TypeError/RangeError/ReferenceError/SyntaxError/EvalError/URIError set correct name and @@subtype" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const msg = try testing.allocator.dupe(u8, "x");
    env.owned_strings.append(testing.allocator, msg) catch {};
    var args = [_]Types.Value{.{ .string = msg }};

    const type_obj = TypeErrorConstructor(&args, &env).value.js_object;
    try expectPropString(type_obj, "name", "TypeError");
    try expectPropString(type_obj, "@@subtype", "TypeError");

    const range_obj = RangeErrorConstructor(&args, &env).value.js_object;
    try expectPropString(range_obj, "name", "RangeError");
    try expectPropString(range_obj, "@@subtype", "RangeError");

    const ref_obj = ReferenceErrorConstructor(&args, &env).value.js_object;
    try expectPropString(ref_obj, "name", "ReferenceError");
    try expectPropString(ref_obj, "@@subtype", "ReferenceError");

    const syntax_obj = SyntaxErrorConstructor(&args, &env).value.js_object;
    try expectPropString(syntax_obj, "name", "SyntaxError");
    try expectPropString(syntax_obj, "@@subtype", "SyntaxError");

    const eval_obj = EvalErrorConstructor(&args, &env).value.js_object;
    try expectPropString(eval_obj, "name", "EvalError");
    try expectPropString(eval_obj, "@@subtype", "EvalError");

    const uri_obj = URIErrorConstructor(&args, &env).value.js_object;
    try expectPropString(uri_obj, "name", "URIError");
    try expectPropString(uri_obj, "@@subtype", "URIError");

    // All 7 subclasses share `@@type = "Error"` (this is the marker the
    // evaluator's `instanceof Error` branch matches — see evaluator.zig).
    const all = [_]*const Types.ObjectValue{
        type_obj, range_obj, ref_obj, syntax_obj, eval_obj, uri_obj,
    };
    for (all) |o| try expectPropString(o, "@@type", "Error");
}

test "Error coerces non-string messages via ToString-like coercion" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    // integer
    var i_args = [_]Types.Value{.{ .integer = 42 }};
    try expectPropString(ErrorConstructor(&i_args, &env).value.js_object, "message", "42");

    // float — `1.5` is short enough that `{d}` formats it as `"1.5"`
    var f_args = [_]Types.Value{.{ .float = 1.5 }};
    try expectPropString(ErrorConstructor(&f_args, &env).value.js_object, "message", "1.5");

    // float NaN -> "NaN"
    var nan_args = [_]Types.Value{.{ .float = std.math.nan(f64) }};
    try expectPropString(ErrorConstructor(&nan_args, &env).value.js_object, "message", "NaN");

    // boolean
    var t_args = [_]Types.Value{.{ .boolean = true }};
    try expectPropString(ErrorConstructor(&t_args, &env).value.js_object, "message", "true");
    var f2_args = [_]Types.Value{.{ .boolean = false }};
    try expectPropString(ErrorConstructor(&f2_args, &env).value.js_object, "message", "false");

    // void -> "undefined"
    var v_args = [_]Types.Value{.{ .void = {} }};
    try expectPropString(ErrorConstructor(&v_args, &env).value.js_object, "message", "undefined");

    // null -> "null"
    var n_args = [_]Types.Value{.{ .null = {} }};
    try expectPropString(ErrorConstructor(&n_args, &env).value.js_object, "message", "null");
}

test "Error coerces BigInt message to decimal digits" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const bi = try @import("../ast.zig").BigIntValue.fromString(testing.allocator, "12345");
    env.bigints.append(testing.allocator, bi) catch {};

    var args = [_]Types.Value{.{ .big_int = bi }};
    try expectPropString(ErrorConstructor(&args, &env).value.js_object, "message", "12345");
}

test "ErrorToString formats \"Name: message\"" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const msg = try testing.allocator.dupe(u8, "boom!");
    env.owned_strings.append(testing.allocator, msg) catch {};
    var ctor_args = [_]Types.Value{.{ .string = msg }};

    const obj = ErrorConstructor(&ctor_args, &env).value.js_object;
    var args = [_]Types.Value{.{ .js_object = obj }};
    const result = ErrorToString(&args, &env);
    try testing.expect(result.value == .string);
    try testing.expectEqualStrings("Error: boom!", result.value.string);
}

test "ErrorToString with empty message returns just the name" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const obj = ErrorConstructor(&[_]Types.Value{}, &env).value.js_object;
    var args = [_]Types.Value{.{ .js_object = obj }};
    const result = ErrorToString(&args, &env);
    try testing.expect(result.value == .string);
    try testing.expectEqualStrings("Error", result.value.string);
}

test "TypeError.prototype.toString uses TypeError name" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const msg = try testing.allocator.dupe(u8, "bad type");
    env.owned_strings.append(testing.allocator, msg) catch {};
    var ctor_args = [_]Types.Value{.{ .string = msg }};

    const obj = TypeErrorConstructor(&ctor_args, &env).value.js_object;
    var args = [_]Types.Value{.{ .js_object = obj }};
    const result = ErrorToString(&args, &env);
    try testing.expectEqualStrings("TypeError: bad type", result.value.string);
}

test "ErrorToString returns void for empty args" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    try testing.expect(ErrorToString(&[_]Types.Value{}, &env).value == .void);
}

test "Error() produces an object with the Error class identity markers" {
    // Locks down the shape that the evaluator's `instanceof Error` branch
    // (evaluator.zig, BinaryExpression::InstanceOf) reads: `@@type` must
    // equal "Error" so `e instanceof Error` returns true.
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const obj = ErrorConstructor(&[_]Types.Value{}, &env).value.js_object;
    const tag = obj.slotGet("@@type") orelse return error.TestExpectedProperty;
    try testing.expect(tag == .string);
    try testing.expectEqualStrings("Error", tag.string);
    try testing.expectEqualStrings(
        "Error",
        obj.slotGet("@@subtype").?.string,
    );
}

test "ErrorObject is registered with single toString method" {
    try testing.expectEqualStrings("Error", ERROR_OBJECT.name);
    try testing.expect(ERROR_METHODS.len == 1);
    try testing.expectEqualStrings("toString", ERROR_METHODS[0].name);
}

test "ERROR_SUBTYPES lists the ES2025 Error subclasses in canonical order" {
    try testing.expect(ERROR_SUBTYPES.len == 9);
    const expected = [_][]const u8{
        "Error",          "TypeError",       "RangeError",
        "ReferenceError", "SyntaxError",     "EvalError",
        "URIError",       "AggregateError",  "SuppressedError",
    };
    for (expected, 0..) |name, i| try testing.expectEqualStrings(name, ERROR_SUBTYPES[i]);
}

test "throwError sets env.throw_hit + env.throw_value (.js_object) and returns .void" {
    const allocator = testing.allocator;
    var env = try @import("../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    // Baseline: env starts cleared.
    try testing.expect(!env.throw_hit);
    try testing.expect(env.throw_value == .void);

    const ret = throwError(&env, "RangeError", .{ .string = "Exponent must be positive" });
    try testing.expect(ret == .void);
    try testing.expect(env.throw_hit);

    // throw_value is the js_object built by makeErrorObject.
    try testing.expect(env.throw_value == .js_object);
    const obj = env.throw_value.js_object;
    try testing.expectEqualStrings("Error", obj.slotGet("@@type").?.string);
    try testing.expectEqualStrings("RangeError", obj.slotGet("@@subtype").?.string);
    try expectPropString(obj, "name", "RangeError");
    try testing.expectEqualStrings("Exponent must be positive", obj.properties.get("message").?.string);
}

test "throwError with no message arg still produces a valid error object with empty message" {
    const allocator = testing.allocator;
    var env = try @import("../evaluator.zig").Environment.init(allocator, null);
    defer env.deinit();

    _ = throwError(&env, "TypeError", null);
    try testing.expect(env.throw_hit);
    try testing.expect(env.throw_value == .js_object);
    try expectPropString(env.throw_value.js_object, "name", "TypeError");
    try testing.expectEqualStrings("TypeError", env.throw_value.js_object.slotGet("@@subtype").?.string);
    try testing.expectEqualStrings("", env.throw_value.js_object.properties.get("message").?.string);
}

test "Error cause option installs a non-enumerable cause" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const opts = try Types.ObjectValue.init(testing.allocator);
    try env.objects.append(testing.allocator, opts);
    try opts.properties.put("cause", .{ .integer = 42 });
    var args = [_]Types.Value{ .{ .string = "x" }, .{ .js_object = opts } };
    const obj = ErrorConstructor(&args, &env).value.js_object;
    try testing.expectEqual(@as(i64, 42), obj.properties.get("cause").?.integer);
    try testing.expect(!obj.descriptorOf("cause").enumerable);
    try testing.expect(!obj.descriptorOf("message").enumerable);
    // `name` is not own; the prototype's copy is non-enumerable.
    try testing.expect(obj.properties.get("name") == null);
    try testing.expect(!obj.prototype.?.descriptorOf("name").enumerable);

    // No options / options without cause: no own cause property.
    var plain_args = [_]Types.Value{.{ .string = "y" }};
    const plain = ErrorConstructor(&plain_args, &env).value.js_object;
    try testing.expect(plain.properties.get("cause") == null);
}

test "Error.isError brand check" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const err = ErrorConstructor(&[_]Types.Value{}, &env).value;
    var a1 = [_]Types.Value{err};
    try testing.expect(ErrorIsError(&a1, &env).value.boolean);
    const terr = TypeErrorConstructor(&[_]Types.Value{}, &env).value;
    var a2 = [_]Types.Value{terr};
    try testing.expect(ErrorIsError(&a2, &env).value.boolean);
    var a3 = [_]Types.Value{.{ .null = {} }};
    try testing.expect(!ErrorIsError(&a3, &env).value.boolean);
    const plain = try Types.ObjectValue.init(testing.allocator);
    try env.objects.append(testing.allocator, plain);
    var a4 = [_]Types.Value{.{ .js_object = plain }};
    try testing.expect(!ErrorIsError(&a4, &env).value.boolean);
}

test "AggregateError copies errors into a non-enumerable errors array" {
    var env = try @import("../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const arr = try Types.ArrayObject.init(testing.allocator);
    try env.arrays.append(testing.allocator, arr);
    try arr.elements.append(testing.allocator, .{ .integer = 1 });
    try arr.elements.append(testing.allocator, .{ .integer = 2 });
    var args = [_]Types.Value{ .{ .array = arr }, .{ .string = "many" } };
    const obj = AggregateErrorConstructor(&args, &env).value.js_object;
    try expectPropString(obj, "name", "AggregateError");
    try expectPropString(obj, "message", "many");
    const errs = obj.properties.get("errors").?.array;
    try testing.expectEqual(@as(usize, 2), errs.elements.items.len);
    try testing.expectEqual(@as(i64, 1), errs.elements.items[0].integer);
    try testing.expect(!obj.descriptorOf("errors").enumerable);
}
