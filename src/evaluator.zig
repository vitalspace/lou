const std = @import("std");
const ast = @import("ast.zig");
const builtinsTypes = @import("./types/types.zig");
const env_mod = @import("environment.zig");
const debugPrint = env_mod.debugPrint;
const optimizations = @import("optimizations.zig");
const GeneratorObject = @import("./types/runtime.zig").GeneratorObject;
const throwError = @import("./builtins/error.zig").throwError;
const coercion = @import("coercion.zig");
const objectPrototypeMod = @import("./builtins/object/prototype.zig");
const booleanMod = @import("./builtins/boolean/boolean.zig");
const numberMod = @import("./builtins/number/number_object.zig");
const stringMod = @import("./builtins/string/string.zig");
const arrayLikeMod = @import("./builtins/array/array_like.zig");
const functionMod = @import("./builtins/function/function.zig");
const functionObjectMod = @import("./builtins/function.zig");
const regexpMod = @import("./builtins/regex/regexp.zig");
const promiseMod = @import("./builtins/promise/promise.zig");
const proxyMod = @import("./builtins/proxy.zig");
const dateMethods = @import("./builtins/date/methods.zig");
const symbolMod = @import("./builtins/symbol.zig");
const typedArrayMod = @import("./builtins/typedarray.zig");
const iteratorMod = @import("./builtins/iterator.zig");
const jsonMod = @import("./builtins/json/parse.zig");
const eventEmitterMod = @import("./builtins/events.zig");
const cleanupMod = @import("./builtins/disposable/cleanup.zig");
const streamMod = @import("./builtins/stream.zig");
const httpMod = @import("./builtins/http.zig");
const CjsRecord = env_mod.CjsRecord;

pub const Environment = env_mod.Environment;

/// JS ToIntegerOrInfinity truncated to i64 with saturation (NaN -> 0).
pub fn satI64(f: f64) i64 {
    if (std.math.isNan(f)) return 0;
    if (f >= 9223372036854775807.0) return std.math.maxInt(i64);
    if (f <= -9223372036854775808.0) return std.math.minInt(i64);
    return @intFromFloat(f);
}

/// ES ToInt32: modulo 2^32 into signed range (NaN/Infinity -> 0).
pub fn toInt32(f: f64) i64 {
    if (std.math.isNan(f) or std.math.isInf(f)) return 0;
    const t = @trunc(f);
    const m = @mod(t, 4294967296.0);
    const u: u64 = @intFromFloat(if (m >= 0) m else m + 4294967296.0);
    const as_i32: i32 = @bitCast(@as(u32, @intCast(u)));
    return as_i32;
}

/// ES ToUint32.
pub fn toUint32(f: f64) u32 {
    if (std.math.isNan(f) or std.math.isInf(f)) return 0;
    const t = @trunc(f);
    const m = @mod(t, 4294967296.0);
    const u: u64 = @intFromFloat(if (m >= 0) m else m + 4294967296.0);
    return @intCast(u);
}

fn evaluateArgs(args_nodes: []*ast.Node, env: *Environment) anyerror!std.ArrayList(ast.Value) {
    var result = try std.ArrayList(ast.Value).initCapacity(env.allocator, args_nodes.len);
    errdefer result.deinit(env.allocator);

    for (args_nodes) |arg_node| {
        if (arg_node.* == .SpreadExpression) {
            const spread_val = try evaluate(arg_node.SpreadExpression.value, env);
            switch (spread_val) {
                .array => |arr| {
                    for (arr.elements.items) |item| {
                        try result.append(env.allocator, item);
                    }
                },
                .js_object => |obj| {
                    var handled = false;
                    if (typedArrayMod.isTypedArray(spread_val)) {
                        const len = typedArrayMod.getLength(spread_val);
                        var i: usize = 0;
                        while (i < len) : (i += 1) try result.append(env.allocator, typedArrayMod.getElement(spread_val, i, env));
                        handled = true;
                    } else {
                        const type_tag = obj.slotGet("@@type");
                        if (type_tag != null and type_tag.? == .string) {
                            if (std.mem.eql(u8, type_tag.?.string, "Set")) {
                                handled = true;
                                if (obj.slotGet("@@setValues")) |vals| {
                                    if (vals == .array) {
                                        for (vals.array.elements.items) |item| {
                                            try result.append(env.allocator, item);
                                        }
                                    }
                                }
                            } else if (std.mem.eql(u8, type_tag.?.string, "Map")) {
                                handled = true;
                                if (obj.slotGet("@@mapEntries")) |ents| {
                                    if (ents == .array) {
                                        for (ents.array.elements.items) |item| {
                                            try result.append(env.allocator, item);
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (!handled) try appendIterableValues(env, &result, spread_val);
                },
                .string => |s| {
                    for (s, 0..) |_, i| {
                        const char_val = s[i .. i + 1];
                        try result.append(env.allocator, .{ .string = char_val });
                    }
                },
                .generator => |gen| {
                    while (true) {
                        const next_val = try evaluateGeneratorNext(gen, env);
                        if (next_val != .js_object) break;
                        const done = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                        if (done == .boolean and done.boolean) break;
                        const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                        try result.append(env.allocator, val);
                    }
                },
                .iterator => |it| {
                    while (true) {
                        const next_val = it.next(env.allocator, &env.arrays, &env.objects);
                        if (next_val != .js_object) break;
                        const done = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                        if (done == .boolean and done.boolean) break;
                        const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                        try result.append(env.allocator, val);
                    }
                },
                else => {
                    _ = throwError(env, "TypeError", .{ .string = "Spread value is not iterable" });
                    return error.Thrown;
                },
            }
        } else {
            const val = try evaluate(arg_node, env);
            try result.append(env.allocator, val);
        }
    }

    return result;
}

fn valuesEqual(left: ast.Value, right: ast.Value) bool {
    return switch (left) {
        .integer => |li| switch (right) {
            .integer => |ri| li == ri,
            .float => |rf| @as(f64, @floatFromInt(li)) == rf,
            else => false,
        },
        .float => |ln| switch (right) {
            .float => |rn| ln == rn,
            .integer => |ri| ln == @as(f64, @floatFromInt(ri)),
            else => false,
        },
        .big_int => |lb| switch (right) {
            .big_int => |rb| lb.compare(rb) == .eq,
            else => false,
        },
        .string => |ls| switch (right) {
            .string => |rs| std.mem.eql(u8, ls, rs),
            else => false,
        },
        .boolean => |lb| switch (right) {
            .boolean => |rb| lb == rb,
            else => false,
        },
        .array => |la| switch (right) {
            .array => |ra| la == ra,
            else => false,
        },
        .object => |lo| switch (right) {
            .object => |ro| lo == ro,
            else => false,
        },
        .function => |lf| switch (right) {
            .function => |rf| lf == rf,
            .closure => |rc| lf == rc.func_node,
            else => false,
        },
        .void => right == .void,
        .null => right == .null,
        .hole => right == .void,
        .array_iterator => |lo| switch (right) {
            .array_iterator => |ro| lo == ro,
            else => false,
        },
        .regexp => |lo| switch (right) {
            .regexp => |ro| lo == ro,
            else => false,
        },
        .closure => |lo| switch (right) {
            .closure => |ro| lo == ro,
            .function => |rf| lo.func_node == rf,
            else => false,
        },
        .iterator => |lo| switch (right) {
            .iterator => |ro| lo == ro,
            else => false,
        },
        .js_object => |lo| switch (right) {
            .js_object => |ro| lo == ro,
            else => false,
        },
        .symbol => |ls| switch (right) {
            .symbol => |rs| ls.id == rs.id,
            else => false,
        },
        .generator => |lg| switch (right) {
            .generator => |rg| lg == rg,
            else => false,
        },
    };
}

/// Try to coerce a Number (integer/float) into a `*BigIntValue` when the value
/// is integer-exact and fits in i64. Returns null otherwise (NaN, non-integer,
/// out of range, etc.). Used by loose equality for the BigInt↔Number path.
fn coerceNumberToBigInt(allocator: std.mem.Allocator, bigints_list: *std.ArrayList(*ast.BigIntValue), v: ast.Value) !?*ast.BigIntValue {
    switch (v) {
        .integer => |i| {
            const tmp = ast.BigIntValue.fromString(allocator, "0") catch return null;
            bigints_list.append(allocator, tmp) catch {};
            tmp.value.set(i) catch return null;
            return tmp;
        },
        .float => |f| {
            if (std.math.isNan(f)) return null;
            if (f < @as(f64, @floatFromInt(std.math.minInt(i64))) or f > @as(f64, @floatFromInt(std.math.maxInt(i64)))) return null;
            const i: i64 = @intFromFloat(f);
            if (@as(f64, @floatFromInt(i)) != f) return null; // must be integer-exact
            const tmp = ast.BigIntValue.fromString(allocator, "0") catch return null;
            bigints_list.append(allocator, tmp) catch {};
            tmp.value.set(i) catch return null;
            return tmp;
        },
        else => return null,
    }
}

/// ECMAScript 7.2.14 `IsLooselyEqual(x, y)` — `==` semantics.
///
/// Implements:
/// - same-type → strict comparison (NaN never equal)
/// - null == undefined (and vice-versa)
/// - null/undefined vs anything else → false
/// - String ↔ Number: coerce string to number
/// - BigInt ↔ Number: coerce number to BigInt if integer-exact
/// - BigInt ↔ String: parse string as BigInt (BigInt() rules: no `n`,
///   no `.`, no `e`; failure → false)
/// - Boolean vs anything: coerce boolean to number, then compare
/// - Object → ToPrimitive not implemented yet, returns false
fn looseValuesEqual(
    allocator: std.mem.Allocator,
    bigints_list: *std.ArrayList(*ast.BigIntValue),
    left: ast.Value,
    right: ast.Value,
) bool {
    // Step 1: same type → strict equality.
    if (std.meta.activeTag(left) == std.meta.activeTag(right)) {
        return switch (left) {
            .big_int => |lb| switch (right) {
                .big_int => |rb| lb.compare(rb) == .eq,
                else => unreachable,
            },
            .integer => |li| switch (right) {
                .integer => |ri| li == ri,
                else => unreachable,
            },
            .float => |lf| switch (right) {
                .float => |rf| lf == rf,
                else => unreachable,
            },
            .string => |ls| switch (right) {
                .string => |rs| std.mem.eql(u8, ls, rs),
                else => unreachable,
            },
            .boolean => |lb| switch (right) {
                .boolean => |rb| lb == rb,
                else => unreachable,
            },
            .void => true,
            .null => true,
            .hole => true,
            else => valuesEqual(left, right), // identity for arrays/objects/functions
        };
    }

    // Number <-> Number: integer/float are the same JS Number type.
    if ((left == .integer or left == .float) and (right == .integer or right == .float)) {
        const lf: f64 = if (left == .integer) @floatFromInt(left.integer) else left.float;
        const rf: f64 = if (right == .integer) @floatFromInt(right.integer) else right.float;
        return lf == rf;
    }

    // Step 2/3: null == undefined (and vice-versa).
    if ((left == .null and right == .void) or (left == .void and right == .null)) {
        return true;
    }

    // null/undefined vs anything else → false.
    if (left == .null or left == .void or right == .null or right == .void) {
        return false;
    }

    // Step 4/5: Boolean ↔ anything → coerce boolean to number and recurse.
    // Runs before the BigInt cases: coerceNumberToBigInt rejects booleans,
    // but == coerces them to 0/1 first.
    {
        const bool_side: ?ast.Value = if (left == .boolean) left else if (right == .boolean) right else null;
        if (bool_side != null) {
            const other = if (left == .boolean) right else left;
            const as_num: ast.Value = .{ .integer = if (bool_side.?.boolean) @as(i64, 1) else @as(i64, 0) };
            return looseValuesEqual(allocator, bigints_list, as_num, other);
        }
    }

    // Step 10: Object <-> primitive -> ToPrimitive(default), then recurse.
    {
        const l_obj = coercion.isObjectLike(left);
        const r_obj = coercion.isObjectLike(right);
        if (l_obj != r_obj) {
            const obj_side = if (l_obj) left else right;
            const other = if (l_obj) right else left;
            if (coercion.toPrimitiveString(allocator, obj_side)) |prim| {
                defer allocator.free(prim);
                return looseValuesEqual(allocator, bigints_list, .{ .string = prim }, other);
            }
        }
    }

    // Step 6: BigInt ↔ String → StringToBigInt (integer literal syntax only;
    // "1.0", "1e2" or "1n" parse to no value and compare false).
    {
        const big_side: ?ast.Value = if (left == .big_int) left else if (right == .big_int) right else null;
        const str_side: ?ast.Value = if (left == .string) left else if (right == .string) right else null;
        if (big_side != null and str_side != null) {
            const parsed = ast.BigIntValue.fromString(allocator, str_side.?.string) catch return false;
            bigints_list.append(allocator, parsed) catch {};
            return big_side.?.big_int.compare(parsed) == .eq;
        }
    }

    // Step 7: Number (integer/float) ↔ String → coerce string to number.
    {
        const str_side: ?ast.Value = if (left == .string) left else if (right == .string) right else null;
        if (str_side != null) {
            const num_side = if (left == .string) right else left;
            const parsed = coercion.stringToNumber(str_side.?.string);
            return switch (num_side) {
                .integer => |i| parsed == @as(f64, @floatFromInt(i)),
                .float => |f| parsed == f,
                else => false,
            };
        }
    }

    // Step 8: BigInt ↔ Number → coerce number to BigInt if integer-exact.
    {
        const big_side: ?ast.Value = if (left == .big_int) left else if (right == .big_int) right else null;
        if (big_side != null) {
            const num_side = if (left == .big_int) right else left;
            if (num_side != .integer and num_side != .float) return false;
            const coerced = coerceNumberToBigInt(allocator, bigints_list, num_side) catch return false;
            const other = coerced orelse return false;
            return big_side.?.big_int.compare(other) == .eq;
        }
    }

    // Step 11/12: Object ↔ primitive → ToPrimitive not implemented, return false.
    return false;
}

/// Propagate abrupt-completion flags from a child scope (with/block)
/// to its parent so loops and function boundaries observe them.
fn propagateAbruptFlags(child: *Environment, parent: *Environment) void {
    if (child.throw_hit and !parent.throw_hit) {
        parent.throw_hit = true;
        parent.throw_value = child.throw_value;
        child.throw_hit = false;
        child.throw_value = .{ .void = {} };
    }
    if (child.return_hit) parent.return_hit = true;
    if (child.break_hit) {
        parent.break_hit = true;
        parent.break_label = child.break_label;
    }
    if (child.continue_hit) {
        parent.continue_hit = true;
        parent.continue_label = child.continue_label;
    }
    if (child.yield_hit) {
        parent.yield_hit = true;
        parent.yield_value = child.yield_value;
    }
    if (child.yield_caught_by_loop) parent.yield_caught_by_loop = true;
}

fn labelSetContains(set: ?Environment.LabelSet, label: []const u8) bool {
    if (set) |labels| return labels.contains(label);
    return false;
}

fn consumeBreak(env: *Environment, my_label: ?Environment.LabelSet) void {
    if (!env.break_hit) return;
    if (env.break_label == null or labelSetContains(my_label, env.break_label.?)) {
        env.break_hit = false;
        env.break_label = null;
    }
}

fn consumeContinue(env: *Environment, my_label: ?Environment.LabelSet) bool {
    // Returns true if the continue was consumed (label matched or unlabeled)
    if (!env.continue_hit) return false;
    if (env.continue_label == null or labelSetContains(my_label, env.continue_label.?)) {
        env.continue_hit = false;
        env.continue_label = null;
        return true;
    }
    return false;
}

fn valueToF64(v: ast.Value) !f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) 1.0 else 0.0,
        .string => |s| std.fmt.parseFloat(f64, s) catch 0.0,
        .void => 0.0,
        else => error.TypeMismatch,
    };
}

fn appendRegExpString(allocator: std.mem.Allocator, buf: *std.ArrayList(u8), re: *const ast.RegExpValue) !void {
    try buf.append(allocator, '/');
    try buf.appendSlice(allocator, re.source);
    try buf.append(allocator, '/');
    const flags = [_]struct { on: bool, ch: u8 }{
        .{ .on = re.has_indices, .ch = 'd' },
        .{ .on = re.global, .ch = 'g' },
        .{ .on = re.ignore_case, .ch = 'i' },
        .{ .on = re.multiline, .ch = 'm' },
        .{ .on = re.dot_all, .ch = 's' },
        .{ .on = re.unicode, .ch = 'u' },
        .{ .on = re.unicode_sets, .ch = 'v' },
        .{ .on = re.sticky, .ch = 'y' },
    };
    for (flags) |flag| {
        if (flag.on) try buf.append(allocator, flag.ch);
    }
}

/// Append one value using JS string coercion (used by `+=`).
fn appendValueString(env: *Environment, buf: *std.ArrayList(u8), v: ast.Value) !void {
    switch (v) {
        .string => |s| try buf.appendSlice(env.allocator, s),
        .big_int => |bi| {
            const digits = try bi.toString(env.allocator);
            defer env.allocator.free(digits);
            try buf.appendSlice(env.allocator, digits);
        },
        .integer => |i| {
            var tmp: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch return error.OutOfMemory;
            try buf.appendSlice(env.allocator, s);
        },
        .float => |f| {
            try coercion.appendNumber(env.allocator, buf, f);
        },
        .boolean => |bl| try buf.appendSlice(env.allocator, if (bl) "true" else "false"),
        .void => try buf.appendSlice(env.allocator, "undefined"),
        .null => try buf.appendSlice(env.allocator, "null"),
        .hole => try buf.appendSlice(env.allocator, "undefined"),
        .regexp => |re| try appendRegExpString(env.allocator, buf, re),
        else => try buf.appendSlice(env.allocator, "[object]"),
    }
}

/// Property key coercion for computed member access (`obj[expr]`).
fn valueToKeyString(env: *Environment, key: ast.Value) ![]const u8 {
    switch (key) {
        .string => |s| return s,
        .integer => |i| {
            var tmp: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch return error.OutOfMemory;
            const owned = try env.allocator.dupe(u8, s);
            env.owned_strings.append(env.allocator, owned) catch {};
            return owned;
        },
        .float => |f| {
            const owned = coercion.toStringValue(env.allocator, .{ .float = f }) orelse return error.OutOfMemory;
            env.owned_strings.append(env.allocator, owned) catch {};
            return owned;
        },
        .boolean => |bl| return if (bl) "true" else "false",
        else => return error.InvalidIndex,
    }
}

fn keyToArrayIndex(key: ast.Value) ?usize {
    return switch (key) {
        .integer => |i| if (i < 0) null else @intCast(i),
        .float => |f| if (std.math.isNan(f) or f < 0.0) null else @intFromFloat(f),
        .big_int => |b| blk: {
            const i = b.toI64() orelse break :blk null;
            if (i < 0) break :blk null;
            break :blk @intCast(i);
        },
        .string => |s| blk: {
            if (s.len == 0) break :blk null;
            if (s.len > 1 and s[0] == '0') break :blk null;
            for (s) |ch| if (ch < '0' or ch > '9') break :blk null;
            break :blk std.fmt.parseInt(usize, s, 10) catch null;
        },
        else => null,
    };
}

fn readIndexed(env: *Environment, obj_val: ast.Value, key_val: ast.Value) !ast.Value {
    if (proxyMod.isProxy(obj_val)) {
        const key = try ocKeyString(key_val, env);
        return try proxyGet(env, obj_val, key, obj_val);
    }
    if (typedArrayMod.isTypedArray(obj_val)) {
        return typedArrayMod.getIndex(obj_val, key_val, env);
    }
    if (obj_val == .function or obj_val == .closure) {
        const key = try ocKeyString(key_val, env);
        const fn_node: *ast.Node = switch (obj_val) {
            .function => @ptrCast(@alignCast(obj_val.function)),
            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
            else => unreachable,
        };
        if (env.isFunctionPropertyDeleted(fn_node, key)) return .{ .void = {} };
        if (env.getFunctionProperty(fn_node, key)) |v| return v;
        if (std.mem.eql(u8, key, "prototype") and fn_node.* == .FunctionDeclaration) {
            return .{ .js_object = env.getFunctionPrototype(fn_node) catch return error.OutOfMemory };
        }
        if (std.mem.eql(u8, key, "name")) {
            const name = switch (fn_node.*) {
                .FunctionDeclaration => |f| f.name,
                .GeneratorDeclaration => |f| f.name,
                else => "",
            };
            return .{ .string = name };
        }
        if (std.mem.eql(u8, key, "length")) return functionLengthValue(fn_node);
        return .{ .void = {} };
    }
    if (obj_val == .js_object) {
        const key = try ocKeyString(key_val, env);
        if (std.mem.eql(u8, key, "name")) {
            if (obj_val.js_object.slotGet("@@native")) |native| {
                if (native == .string and std.mem.eql(u8, native.string, "BuiltinFunction")) {
                    if (obj_val.js_object.slotGet("@@builtin")) |b| {
                        if (b == .string) return .{ .string = b.string };
                    }
                }
            }
        }
        return obj_val.js_object.properties.get(key) orelse .{ .void = {} };
    }
    if (obj_val == .array) {
        if (keyToArrayIndex(key_val)) |index| {
            const value = obj_val.array.get(index) orelse return .{ .void = {} };
            return if (value == .hole) .{ .void = {} } else value;
        }
        // Non-index keys (strings, symbols) live in extras.
        if (key_val == .string and std.mem.eql(u8, key_val.string, "length")) {
            return .{ .integer = @as(i64, @intCast(obj_val.array.elements.items.len)) };
        }
        if (obj_val.array.extras) |extras| {
            const key = try ocKeyString(key_val, env);
            return extras.properties.get(key) orelse .{ .void = {} };
        }
        return .{ .void = {} };
    }
    return error.InvalidAssignment;
}

fn writeIndexed(env: *Environment, obj_val: ast.Value, key_val: ast.Value, val: ast.Value) !void {
    if (proxyMod.isProxy(obj_val)) {
        const key = try ocKeyString(key_val, env);
        return try proxySet(env, obj_val, key, val, obj_val);
    }
    if (typedArrayMod.isTypedArray(obj_val)) {
        return try typedArrayMod.setIndex(obj_val, key_val, val, env);
    }
    if (obj_val == .js_object) {
        const key = try ocKeyString(key_val, env);
        if (isPrivateName(key)) {
            if (try assignAccessorProperty(env, obj_val.js_object, key, val)) return;
            if (brandHas(env, obj_val.js_object, key) or brandHas(env, obj_val.js_object.prototype orelse obj_val.js_object, key)) {
                try brandSet(env, obj_val.js_object, key, val);
                return;
            }
            _ = throwNoPrivateBrand(env, key);
            return error.Thrown;
        }
        if (try assignAccessorProperty(env, obj_val.js_object, key, val)) return;
        if (obj_val.js_object.slotGet("@@class") != null and
            (std.mem.eql(u8, key, "name") or std.mem.eql(u8, key, "length")))
        {
            if (env.isStrict()) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                return error.Thrown;
            }
            return;
        }
        try obj_val.js_object.properties.put(key, val);
        return;
    }
    if (obj_val == .array) {
        if (keyToArrayIndex(key_val)) |index| {
            try obj_val.array.set(index, val);
            return;
        }
        if (key_val == .string and std.mem.eql(u8, key_val.string, "length")) {
            try arraySetLength(env, obj_val.array, val);
            return;
        }
        // Non-index keys (strings, symbols) are stored in extras.
        const key = try ocKeyString(key_val, env);
        if (obj_val.array.extras == null) {
            // Owned by the array (freed in ArrayObject.deinit), not the env.
            const extras = try ast.ObjectValue.init(env.allocator);
            obj_val.array.extras = extras;
        }
        try obj_val.array.extras.?.properties.put(key, val);
        return;
    }
    return error.InvalidAssignment;
}

fn readDestructureProperty(env: *Environment, source: ast.Value, key: []const u8) anyerror!ast.Value {
    if (source == .void or source == .null) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot destructure null or undefined" });
        return error.Thrown;
    }
    if (source == .js_object) {
        return (try getObjectProperty(env, source.js_object, key)) orelse .{ .void = {} };
    }
    if (source == .array) {
        if (keyToArrayIndex(.{ .string = key })) |index| {
            const v = source.array.get(index) orelse return .{ .void = {} };
            return if (v == .hole) .{ .void = {} } else v;
        }
        if (std.mem.eql(u8, key, "length")) return .{ .integer = @intCast(source.array.elements.items.len) };
        if (source.array.extras) |extras| {
            return extras.properties.get(key) orelse .{ .void = {} };
        }
        return .{ .void = {} };
    }
    if (source == .object) {
        const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(source.object));
        if (impl.getProperty(key)) |v| return v;
        return .{ .void = {} };
    }
    return .{ .void = {} };
}

fn assignDestructureBinding(env: *Environment, name: []const u8, value: ast.Value) anyerror!void {
    env.setInScope(name, value) catch |err| switch (err) {
        error.ConstantReassignment => {
            _ = throwError(env, "TypeError", .{ .string = "Assignment to constant variable." });
            return error.Thrown;
        },
        error.UninitializedVariable => {
            _ = throwError(env, "ReferenceError", .{ .string = "Cannot access variable before initialization" });
            return error.Thrown;
        },
        error.UndefinedVariable => {
            _ = throwError(env, "ReferenceError", .{ .string = "Assignment to unresolvable reference" });
            return error.Thrown;
        },
        else => return err,
    };
}

fn writeDestructureTarget(env: *Environment, target: *ast.Node, value: ast.Value) anyerror!void {
    switch (target.*) {
        .Identifier => |id| try assignDestructureBinding(env, id.name, value),
        .Assignment => |a| try assignDestructureBinding(env, a.name, value),
        .MemberAccess => |m| {
            const obj_val = try evaluate(m.object, env);
            if (obj_val == .void or obj_val == .null) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot set property of undefined or null" });
                return error.Thrown;
            }
            if (proxyMod.isProxy(obj_val)) return proxySet(env, obj_val, m.property, value, obj_val);
            if (obj_val == .function or obj_val == .closure) {
                const fn_node: *ast.Node = switch (obj_val) {
                    .function => @ptrCast(@alignCast(obj_val.function)),
                    .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                    else => unreachable,
                };
                return env.setFunctionProperty(fn_node, m.property, value);
            }
            if (obj_val == .js_object) {
                if (try assignAccessorProperty(env, obj_val.js_object, m.property, value)) return;
                if (!canPutProperty(obj_val.js_object, m.property)) {
                    if (env.isStrict()) {
                        _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                        return error.Thrown;
                    }
                    return;
                }
                try obj_val.js_object.properties.put(m.property, value);
                return;
            }
            if (obj_val == .array) {
                if (std.mem.eql(u8, m.property, "length")) return;
                if (obj_val.array.extras) |extras| try extras.properties.put(m.property, value);
                return;
            }
            return;
        },
        .ArrayIndex => |ai| {
            const obj_val = try evaluate(ai.array, env);
            const key_val = try evaluate(ai.index, env);
            if (obj_val == .void or obj_val == .null) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot set property of undefined or null" });
                return error.Thrown;
            }
            if (obj_val == .function or obj_val == .closure) {
                const key = try ocKeyString(key_val, env);
                const fn_node: *ast.Node = switch (obj_val) {
                    .function => @ptrCast(@alignCast(obj_val.function)),
                    .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                    else => unreachable,
                };
                return env.setFunctionProperty(fn_node, key, value);
            }
            return writeIndexed(env, obj_val, key_val, value);
        },
        else => return error.InvalidAssignment,
    }
}

fn isAnonymousFunctionNode(node: *ast.Node) bool {
    return switch (node.*) {
        .FunctionDeclaration => |f| f.name.len == 0,
        .GeneratorDeclaration => |f| f.name.len == 0,
        .ArrowFunction, .ClassExpression => true,
        else => false,
    };
}

fn assignDestructureElement(env: *Environment, target: *ast.Node, value: ast.Value) anyerror!void {
    if (target.* == .Assignment) {
        const a = target.Assignment;
        const used_default = value == .void;
        const chosen = if (used_default) try evaluate(a.value, env) else value;
        if (used_default and isAnonymousFunctionNode(a.value)) try inferFunctionName(env, chosen, a.name);
        return assignDestructureBinding(env, a.name, chosen);
    }
    if (target.* == .BinaryExpression and target.BinaryExpression.operator == .Assign) {
        const b = target.BinaryExpression;
        const used_default = value == .void;
        const chosen = if (used_default) try evaluate(b.right, env) else value;
        if (used_default and !b.parenthesized_lhs and b.left.* == .Identifier and isAnonymousFunctionNode(b.right)) {
            try inferFunctionName(env, chosen, b.left.Identifier.name);
        }
        if (b.left.* == .ArrayLiteral or b.left.* == .ObjectLiteral) {
            return assignDestructuringPattern(env, b.left, chosen);
        }
        return writeDestructureTarget(env, b.left, chosen);
    }
    if (target.* == .ArrayLiteral or target.* == .ObjectLiteral) {
        return assignDestructuringPattern(env, target, value);
    }
    return writeDestructureTarget(env, target, value);
}

/// Apply the inferred name from `var f = function () {}` / assignment
/// targets to anonymous function definitions. Explicitly named
/// functions keep their syntactic name.
fn inferFunctionName(env: *Environment, value: ast.Value, name: []const u8) anyerror!void {
    if (name.len == 0) return;
    if (value == .js_object and value.js_object.slotGet("@@class") != null) {
        if (value.js_object.properties.get("name")) |current| {
            // A non-empty string name, or an explicit static `name`
            // method, wins over the inferred binding name.
            if (current != .string or current.string.len != 0) return;
        }
        try value.js_object.properties.put("name", .{ .string = name });
        return;
    }
    const fn_node: *ast.Node = switch (value) {
        .function => @ptrCast(@alignCast(value.function)),
        .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
        else => return,
    };
    const anonymous = switch (fn_node.*) {
        .FunctionDeclaration => |f| f.name.len == 0,
        .GeneratorDeclaration => |f| f.name.len == 0,
        .ArrowFunction => true,
        else => false,
    };
    if (!anonymous) return;
    try env.setFunctionProperty(fn_node, "name", .{ .string = name });
}

fn assignDestructuringPattern(env: *Environment, pattern: *ast.Node, value: ast.Value) anyerror!void {
    switch (pattern.*) {
        .ArrayLiteral => |a| {
            var values = std.ArrayList(ast.Value).initCapacity(env.allocator, a.elements.len) catch return error.OutOfMemory;
            defer values.deinit(env.allocator);
            if (value == .array) {
                for (value.array.elements.items) |v| {
                    try values.append(env.allocator, if (v == .hole) .{ .void = {} } else v);
                }
            } else if (value == .js_object) {
                try appendIterableValues(env, &values, value);
            } else {
                _ = throwError(env, "TypeError", .{ .string = "Destructuring value is not iterable" });
                return error.Thrown;
            }
            var index: usize = 0;
            for (a.elements) |elem| {
                if (elem.* == .SpreadExpression) {
                    const rest_arr = try ast.ArrayObject.init(env.allocator);
                    try env.arrays.append(env.allocator, rest_arr);
                    while (index < values.items.len) : (index += 1) {
                        try rest_arr.elements.append(env.allocator, values.items[index]);
                    }
                    try assignDestructuringPattern(env, elem.SpreadExpression.value, .{ .array = rest_arr });
                    break;
                }
                if (elem.* == .Elision) {
                    index += 1;
                    continue;
                }
                const v = if (index < values.items.len) values.items[index] else ast.Value{ .void = {} };
                try assignDestructureElement(env, elem, v);
                index += 1;
            }
        },
        .ObjectLiteral => |o| {
            if (value == .void or value == .null) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot destructure null or undefined" });
                return error.Thrown;
            }
            var used_keys = std.ArrayList([]const u8).initCapacity(env.allocator, o.properties.len) catch return error.OutOfMemory;
            defer used_keys.deinit(env.allocator);
            for (o.properties) |prop| {
                if (prop.key.len == 0 and prop.value.* == .SpreadExpression) {
                    const rest_obj = try ast.ObjectValue.init(env.allocator);
                    try env.objects.append(env.allocator, rest_obj);
                    if (value == .js_object) {
                        var it = value.js_object.properties.iterator();
                        while (it.next()) |entry| {
                            const k = entry.key_ptr.*;
                            if (k.len >= 2 and k[0] == '@' and k[1] == '@') continue;
                            if (!value.js_object.descriptorOf(k).enumerable) continue;
                            var excluded = false;
                            for (used_keys.items) |uk| if (std.mem.eql(u8, uk, k)) {
                                excluded = true;
                                break;
                            };
                            if (!excluded) try rest_obj.properties.put(k, entry.value_ptr.*);
                        }
                    }
                    try assignDestructuringPattern(env, prop.value.SpreadExpression.value, .{ .js_object = rest_obj });
                    continue;
                }
                const key_val: ast.Value = if (prop.key_expr) |ke| try evaluate(ke, env) else .{ .string = prop.key };
                const key = try ocKeyString(key_val, env);
                try used_keys.append(env.allocator, key);
                const v = try readDestructureProperty(env, value, key);
                try assignDestructureElement(env, prop.value, v);
            }
        },
        else => try assignDestructureElement(env, pattern, value),
    }
}

fn moduleFileExists(env: *Environment, path: []const u8) bool {
    const io = env.io orelse return false;
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

fn tryResolvedModuleFile(env: *Environment, path: []const u8) !?[]u8 {
    const allocator = env.allocator;
    const normalized = try std.fs.path.resolve(allocator, &.{path});
    if (moduleFileExists(env, normalized)) return normalized;
    allocator.free(normalized);
    const extensions = [_][]const u8{ ".js", ".lou", ".mjs", ".cjs", ".ts", ".mts", ".cts" };
    for (extensions) |ext| {
        const candidate = try std.fmt.allocPrint(allocator, "{s}{s}", .{ path, ext });
        if (moduleFileExists(env, candidate)) {
            const result = try std.fs.path.resolve(allocator, &.{candidate});
            allocator.free(candidate);
            return result;
        }
        allocator.free(candidate);
    }
    const index_candidates = [_][]const u8{ "index.js", "index.lou", "index.mjs", "index.ts" };
    for (index_candidates) |index| {
        const candidate = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ path, index });
        if (moduleFileExists(env, candidate)) {
            const result = try std.fs.path.resolve(allocator, &.{candidate});
            allocator.free(candidate);
            return result;
        }
        allocator.free(candidate);
    }
    return null;
}

fn resolveBareModule(env: *Environment, specifier: []const u8) ![]u8 {
    const allocator = env.allocator;
    const split = splitPackageSpecifier(specifier);
    const base = env.module_dir orelse ".";
    const package_dir = (try findNodeModulesPackage(env, base, split.name)) orelse return error.ModuleNotFound;
    defer allocator.free(package_dir);

    if (try resolvePackageExports(env, package_dir, split.subpath, .esm)) |resolved| return resolved;

    if (split.subpath.len > 0) {
        const joined = try std.fs.path.resolve(allocator, &.{ package_dir, split.subpath });
        defer allocator.free(joined);
        if (try tryResolvedModuleFile(env, joined)) |resolved| return resolved;
        return error.ModuleNotFound;
    }
    // No `exports`: legacy `main`, then directory index.
    if (try readPackageInfo(env, package_dir)) |info| {
        defer if (info.main) |main| allocator.free(main);
        if (info.main) |main| {
            const main_path = try std.fs.path.resolve(allocator, &.{ package_dir, main });
            defer allocator.free(main_path);
            if (try tryResolvedModuleFile(env, main_path)) |resolved| return resolved;
        }
    }
    if (try tryResolvedModuleFile(env, package_dir)) |resolved| return resolved;
    return error.ModuleNotFound;
}

pub fn resolveModuleSpecifier(env: *Environment, specifier: []const u8) ![]u8 {
    const allocator = env.allocator;
    if (std.fs.path.isAbsolute(specifier)) {
        if (try tryResolvedModuleFile(env, specifier)) |resolved| return resolved;
        return error.ModuleNotFound;
    }
    if (std.mem.startsWith(u8, specifier, "./" ) or std.mem.startsWith(u8, specifier, "../")) {
        const base = moduleDirOf(env) orelse ".";
        const joined = try std.fs.path.resolve(allocator, &.{ base, specifier });
        defer allocator.free(joined);
        if (try tryResolvedModuleFile(env, joined)) |resolved| return resolved;
        return error.ModuleNotFound;
    }
    return resolveBareModule(env, specifier);
}

fn buildModuleNamespace(env: *Environment, exports: *const std.StringHashMap(ast.Value)) !ast.Value {
    const obj = try ast.ObjectValue.init(env.allocator);
    try env.objects.append(env.allocator, obj);
    var it = exports.iterator();
    while (it.next()) |entry| {
        try obj.properties.put(entry.key_ptr.*, entry.value_ptr.*);
    }
    try obj.slotSet("@@toStringTag", .{ .string = "Module" });
    obj.extensible = false;
    return .{ .js_object = obj };
}

/// Nearest enclosing module directory, walking the scope chain (child
/// block/function envs leave `module_dir` null).
pub fn moduleDirOf(env: *Environment) ?[]const u8 {
    var cur: ?*Environment = env;
    while (cur) |e| {
        if (e.module_dir) |d| return d;
        cur = e.outer;
    }
    return null;
}

pub fn loadModule(env: *Environment, specifier: []const u8) anyerror![]const u8 {
    const allocator = env.allocator;
    const root = env.root();
    const resolved = resolveModuleSpecifier(env, specifier) catch return error.ModuleNotFound;
    defer allocator.free(resolved);
    if (root.module_cache.getKey(resolved)) |key| return key;
    const io = env.io orelse return error.NoIo;
    const content = std.Io.Dir.cwd().readFileAlloc(io, resolved, allocator, std.Io.Limit.limited(10 * 1024 * 1024)) catch return error.ModuleNotFound;
    var content_stored = false;
    errdefer if (!content_stored) allocator.free(content);
    // JSON modules: the namespace exposes the parsed value as `default`.
    if (std.mem.endsWith(u8, resolved, ".json")) {
        try root.module_contents.append(root.allocator, content);
        content_stored = true;
        const parsed = jsonMod.Parse(&[_]ast.Value{.{ .string = content }}, env);
        if (env.throw_hit) return error.Thrown;
        const value: ast.Value = switch (parsed) {
            .value => |v| v,
            .void => .{ .void = {} },
        };
        const cache_key = try allocator.dupe(u8, resolved);
        try root.module_cache.put(cache_key, .{
            .exports = std.StringHashMap(ast.Value).init(allocator),
            .functions = std.StringHashMap(*ast.Node).init(allocator),
        });
        if (root.module_cache.getPtr(cache_key)) |entry| {
            try entry.exports.put("default", value);
            entry.status = .evaluated;
        }
        return cache_key;
    }
    const LexerT = @import("lexer.zig").Lexer;
    const ParserT = @import("parser.zig").Parser;
    var lexer = LexerT.init(content);
    var parser = try ParserT.init(&lexer, allocator);
    var parser_stored = false;
    errdefer if (!parser_stored) parser.deinit();
    const statements = try parser.parseProgram();
    try root.module_contents.append(root.allocator, content);
    content_stored = true;
    try root.module_arenas.append(root.allocator, parser.arena);
    parser_stored = true;
    const cache_key = try allocator.dupe(u8, resolved);
    var cache_stored = false;
    errdefer if (!cache_stored) allocator.free(cache_key);
    try root.module_cache.put(cache_key, .{
        .exports = std.StringHashMap(ast.Value).init(allocator),
        .functions = std.StringHashMap(*ast.Node).init(allocator),
    });
    cache_stored = true;
    const module_env = try allocator.create(Environment);
    module_env.* = try Environment.initWithIo(allocator, root, io);
    module_env.module_path = cache_key;
    module_env.module_dir = std.fs.path.dirname(cache_key) orelse ".";
    try root.module_envs.append(root.allocator, module_env);
    // Hoist exported function declarations before following imports so a
    // cycle can observe bindings that are already initialized.
    for (statements) |stmt| {
        var decl: ?*ast.Node = null;
        if (stmt.* == .FunctionDeclaration) decl = stmt
        else if (stmt.* == .ExportStatement and !stmt.ExportStatement.is_default and stmt.ExportStatement.from_module == null) {
            if (stmt.ExportStatement.declaration.* == .FunctionDeclaration) decl = stmt.ExportStatement.declaration;
        }
        if (decl) |function_node| {
            const value = evaluate(function_node, module_env) catch continue;
            if (root.module_cache.getPtr(cache_key)) |entry| {
                entry.exports.put(function_node.FunctionDeclaration.name, value) catch {};
                entry.functions.put(function_node.FunctionDeclaration.name, function_node) catch {};
            }
        }
    }
    for (statements) |stmt| {
        _ = try evaluate(stmt, module_env);
    }
    const entry = root.module_cache.getPtr(cache_key) orelse return error.ModuleNotFound;
    var export_it = module_env.exports.iterator();
    while (export_it.next()) |item| {
        entry.exports.put(item.key_ptr.*, item.value_ptr.*) catch {};
        if (module_env.functions.get(item.key_ptr.*)) |function_node| {
            entry.functions.put(item.key_ptr.*, function_node) catch {};
        }
    }
    entry.status = .evaluated;
    return cache_key;
}

const CjsResolution = union(enum) {
    builtin: []const u8,
    file: []u8,
};

const PackageInfo = struct {
    main: ?[]u8 = null,
    type_module: bool = false,
};

fn cjsPathKind(env: *Environment, path: []const u8) ?std.Io.File.Kind {
    const io = env.io orelse return null;
    const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return stat.kind;
}

fn readFileMaybe(env: *Environment, path: []const u8) ?[]u8 {
    const io = env.io orelse return null;
    return std.Io.Dir.cwd().readFileAlloc(io, path, env.allocator, std.Io.Limit.limited(10 * 1024 * 1024)) catch null;
}

fn readPackageInfo(env: *Environment, dir: []const u8) !?PackageInfo {
    const allocator = env.allocator;
    const package_path = try std.fs.path.resolve(allocator, &.{ dir, "package.json" });
    defer allocator.free(package_path);
    const content = readFileMaybe(env, package_path) orelse return null;
    defer allocator.free(content);
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, content, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    var info = PackageInfo{};
    if (parsed.value.object.get("main")) |main| {
        if (main == .string and main.string.len > 0) info.main = try allocator.dupe(u8, main.string);
    }
    if (parsed.value.object.get("type")) |kind| {
        if (kind == .string and std.mem.eql(u8, kind.string, "module")) info.type_module = true;
    }
    return info;
}

fn packageTypeIsModule(env: *Environment, filename: []const u8) !bool {
    var dir = std.fs.path.dirname(filename) orelse return false;
    while (true) {
        if (try readPackageInfo(env, dir)) |info| {
            const mod = info.type_module;
            if (info.main) |main| env.allocator.free(main);
            return mod;
        }
        const parent = std.fs.path.dirname(dir) orelse return false;
        if (std.mem.eql(u8, parent, dir)) return false;
        dir = parent;
    }
}

const ModuleKind = enum { esm, cjs };

const PackageSpecifier = struct { name: []const u8, subpath: []const u8 };

fn splitPackageSpecifier(specifier: []const u8) PackageSpecifier {
    var name_end = std.mem.indexOfScalar(u8, specifier, '/') orelse specifier.len;
    if (specifier.len > 0 and specifier[0] == '@') {
        const rest = specifier[1..];
        const first = std.mem.indexOfScalar(u8, rest, '/') orelse
            return .{ .name = specifier, .subpath = "" };
        const after = rest[first + 1 ..];
        if (std.mem.indexOfScalar(u8, after, '/')) |second| {
            name_end = 1 + first + 1 + second;
        } else {
            name_end = specifier.len;
        }
    }
    return .{
        .name = specifier[0..name_end],
        .subpath = if (name_end < specifier.len) specifier[name_end + 1 ..] else "",
    };
}

/// Walks up from `base_dir` looking for `node_modules/<name>`. The returned
/// directory is owned by the caller.
fn findNodeModulesPackage(env: *Environment, base_dir: []const u8, name: []const u8) !?[]u8 {
    const allocator = env.allocator;
    var dir: []const u8 = base_dir;
    while (true) {
        const candidate = try std.fs.path.resolve(allocator, &.{ dir, "node_modules", name });
        if (cjsPathKind(env, candidate) == .directory) return candidate;
        allocator.free(candidate);
        const parent = std.fs.path.dirname(dir) orelse return null;
        if (std.mem.eql(u8, parent, dir)) return null;
        dir = parent;
    }
}

fn exportsConditionApplies(key: []const u8, kind: ModuleKind) bool {
    if (std.mem.eql(u8, key, "default") or std.mem.eql(u8, key, "node")) return true;
    return switch (kind) {
        .esm => std.mem.eql(u8, key, "import") or std.mem.eql(u8, key, "module"),
        .cjs => std.mem.eql(u8, key, "require"),
    };
}

fn substituteExportsStar(allocator: std.mem.Allocator, target: []const u8, match: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (target) |c| {
        if (c == '*') {
            try out.appendSlice(allocator, match);
        } else {
            try out.append(allocator, c);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn resolveTargetPathForKind(env: *Environment, path: []const u8, kind: ModuleKind) !?[]u8 {
    return switch (kind) {
        .esm => try tryResolvedModuleFile(env, path),
        .cjs => try resolveCjsPath(env, path),
    };
}

fn resolveExportsTarget(
    env: *Environment,
    package_dir: []const u8,
    target: std.json.Value,
    match: ?[]const u8,
    kind: ModuleKind,
) anyerror!?[]u8 {
    const allocator = env.allocator;
    switch (target) {
        .string => |s| {
            const expanded = if (match) |m|
                try substituteExportsStar(allocator, s, m)
            else
                try allocator.dupe(u8, s);
            defer allocator.free(expanded);
            if (!std.mem.startsWith(u8, expanded, "./")) return null;
            const joined = try std.fs.path.resolve(allocator, &.{ package_dir, expanded });
            defer allocator.free(joined);
            if (try resolveTargetPathForKind(env, joined, kind)) |resolved| return resolved;
            return error.ModuleNotFound;
        },
        .object => |obj| {
            var it = obj.iterator();
            while (it.next()) |entry| {
                if (!exportsConditionApplies(entry.key_ptr.*, kind)) continue;
                if (try resolveExportsTarget(env, package_dir, entry.value_ptr.*, match, kind)) |resolved| {
                    return resolved;
                }
            }
            return null;
        },
        .array => |arr| {
            for (arr.items) |item| {
                if (resolveExportsTarget(env, package_dir, item, match, kind) catch null) |resolved| {
                    return resolved;
                }
            }
            return null;
        },
        .null => return null,
        else => return null,
    }
}

/// Resolves `package.json#exports` for a package-relative subpath ("" = the
/// package root). Returns null when the package has no `exports` field, so the
/// caller can fall back to `main`/`index`; errors when `exports` exists but
/// does not expose the requested subpath.
fn resolvePackageExports(
    env: *Environment,
    package_dir: []const u8,
    subpath: []const u8,
    kind: ModuleKind,
) anyerror!?[]u8 {
    const allocator = env.allocator;
    const package_path = try std.fs.path.resolve(allocator, &.{ package_dir, "package.json" });
    defer allocator.free(package_path);
    const content = readFileMaybe(env, package_path) orelse return null;
    defer allocator.free(content);
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, content, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const exports = parsed.value.object.get("exports") orelse return null;

    const request = if (subpath.len == 0)
        try allocator.dupe(u8, ".")
    else
        try std.fmt.allocPrint(allocator, "./{s}", .{subpath});
    defer allocator.free(request);

    var target: ?std.json.Value = null;
    var match: ?[]const u8 = null;
    if (exports == .object) {
        const obj = exports.object;
        var has_subpath_keys = false;
        var key_it = obj.iterator();
        while (key_it.next()) |entry| {
            if (entry.key_ptr.*.len > 0 and entry.key_ptr.*[0] == '.') {
                has_subpath_keys = true;
                break;
            }
        }
        if (!has_subpath_keys) {
            // A bare conditions object only describes the package root.
            if (std.mem.eql(u8, request, ".")) target = exports;
        } else if (obj.get(request)) |exact| {
            target = exact;
        } else {
            // Longest matching wildcard pattern wins.
            var best_prefix: usize = 0;
            var value_it = obj.iterator();
            while (value_it.next()) |entry| {
                const key = entry.key_ptr.*;
                const star = std.mem.indexOfScalar(u8, key, '*') orelse continue;
                const prefix = key[0..star];
                const suffix = key[star + 1 ..];
                if (request.len < prefix.len + suffix.len) continue;
                if (!std.mem.startsWith(u8, request, prefix)) continue;
                if (!std.mem.endsWith(u8, request, suffix)) continue;
                if (prefix.len < best_prefix) continue;
                best_prefix = prefix.len;
                target = entry.value_ptr.*;
                match = request[prefix.len .. request.len - suffix.len];
            }
        }
    } else if (std.mem.eql(u8, request, ".")) {
        // String/array/conditions form of `exports` is the root target.
        target = exports;
    }

    const t = target orelse return error.ModuleNotFound;
    return resolveExportsTarget(env, package_dir, t, match, kind);
}

fn canonicalCjsPath(env: *Environment, path: []const u8) ![]u8 {
    return std.fs.path.resolve(env.allocator, &.{path});
}

fn resolveCjsPathDepth(env: *Environment, path: []const u8, depth: u32) anyerror!?[]u8 {
    if (depth > 8) return error.ModuleNotFound;
    const allocator = env.allocator;
    if (cjsPathKind(env, path)) |kind| {
        switch (kind) {
            .file => {
                const ext = std.fs.path.extension(path);
                if (std.mem.eql(u8, ext, ".mjs")) return error.RequireEsm;
                if (std.mem.eql(u8, ext, ".node")) return error.UnknownFileExtension;
                return try canonicalCjsPath(env, path);
            },
            .directory => {
                if (try readPackageInfo(env, path)) |info| {
                    if (info.main) |main| {
                        defer allocator.free(main);
                        const main_path = try std.fs.path.resolve(allocator, &.{ path, main });
                        defer allocator.free(main_path);
                        if (try resolveCjsPathDepth(env, main_path, depth + 1)) |resolved| return resolved;
                    }
                }
                for ([_][]const u8{ "index.js", "index.json", "index.cjs" }) |index| {
                    const candidate = try std.fs.path.resolve(allocator, &.{ path, index });
                    defer allocator.free(candidate);
                    if (cjsPathKind(env, candidate) == .file) return try canonicalCjsPath(env, candidate);
                }
            },
            else => {},
        }
    }
    for ([_][]const u8{ ".js", ".json", ".cjs" }) |ext| {
        const candidate = try std.fmt.allocPrint(allocator, "{s}{s}", .{ path, ext });
        defer allocator.free(candidate);
        if (cjsPathKind(env, candidate) == .file) return try canonicalCjsPath(env, candidate);
    }
    return null;
}

fn resolveCjsPath(env: *Environment, path: []const u8) !?[]u8 {
    return resolveCjsPathDepth(env, path, 0);
}

fn isNodeBuiltin(name: []const u8) bool {
    return std.mem.eql(u8, name, "path") or std.mem.eql(u8, name, "fs") or
        std.mem.eql(u8, name, "os") or std.mem.eql(u8, name, "events") or
        std.mem.eql(u8, name, "buffer") or std.mem.eql(u8, name, "process") or
        std.mem.eql(u8, name, "stream") or std.mem.eql(u8, name, "http") or
        std.mem.eql(u8, name, "https");
}

fn callerModuleEnvironment(env: *Environment) *Environment {
    var cur: ?*Environment = env;
    while (cur) |e| {
        if (e.module_path != null or e.module_dir != null) return e;
        cur = e.outer;
    }
    return env.root();
}

fn resolveBareCjs(env: *Environment, specifier: []const u8) anyerror!?[]u8 {
    const allocator = env.allocator;
    const split = splitPackageSpecifier(specifier);
    const base = callerModuleEnvironment(env).module_dir orelse ".";
    const package_dir = (try findNodeModulesPackage(env, base, split.name)) orelse return null;
    defer allocator.free(package_dir);

    if (try resolvePackageExports(env, package_dir, split.subpath, .cjs)) |resolved| return resolved;

    const target = if (split.subpath.len > 0)
        try std.fs.path.resolve(allocator, &.{ package_dir, split.subpath })
    else
        try allocator.dupe(u8, package_dir);
    defer allocator.free(target);
    if (try resolveCjsPath(env, target)) |resolved| return resolved;
    return null;
}

fn resolveCjsSpecifier(env: *Environment, specifier: []const u8) anyerror!CjsResolution {
    const stripped = if (std.mem.startsWith(u8, specifier, "node:")) specifier[5..] else specifier;
    if (isNodeBuiltin(stripped)) return .{ .builtin = stripped };
    if (std.fs.path.isAbsolute(stripped)) {
        if (try resolveCjsPath(env, stripped)) |resolved| return .{ .file = resolved };
        return error.ModuleNotFound;
    }
    const relative = std.mem.eql(u8, stripped, ".") or std.mem.eql(u8, stripped, "..") or
        std.mem.startsWith(u8, stripped, "./") or std.mem.startsWith(u8, stripped, "../");
    if (relative) {
        const base = callerModuleEnvironment(env).module_dir orelse ".";
        const joined = try std.fs.path.resolve(env.allocator, &.{ base, stripped });
        defer env.allocator.free(joined);
        if (try resolveCjsPath(env, joined)) |resolved| return .{ .file = resolved };
        return error.ModuleNotFound;
    }
    if (try resolveBareCjs(env, stripped)) |resolved| return .{ .file = resolved };
    return error.ModuleNotFound;
}

fn cjsExports(record: *CjsRecord) ast.Value {
    return record.module.properties.get("exports") orelse .{ .void = {} };
}

fn makeCjsArray(env: *Environment) !ast.Value {
    const arr = try ast.ArrayObject.init(env.allocator);
    try env.root().arrays.append(env.root().allocator, arr);
    return .{ .array = arr };
}

fn makeCjsModule(env: *Environment, filename: []const u8, exports_value: ast.Value) !*ast.ObjectValue {
    const allocator = env.allocator;
    const module_obj = try ast.ObjectValue.initWithProto(allocator, env.objectPrototype());
    try env.root().objects.append(allocator, module_obj);
    try module_obj.properties.put("exports", exports_value);
    try module_obj.properties.put("id", .{ .string = filename });
    try module_obj.properties.put("filename", .{ .string = filename });
    try module_obj.properties.put("loaded", .{ .boolean = false });
    try module_obj.properties.put("children", try makeCjsArray(env));
    try module_obj.properties.put("paths", try makeCjsArray(env));
    return module_obj;
}

fn cacheCjsRecord(root: *Environment, record: *CjsRecord) !void {
    try root.cjs_cache.put(record.filename, record);
    if (root.cjs_cache_view) |view| {
        try view.properties.put(record.filename, .{ .js_object = record.module });
    }
}

pub fn removeCjsCacheEntry(root: *Environment, filename: []const u8, allow_loading: bool) bool {
    const record = root.cjs_cache.get(filename) orelse return true;
    if (!allow_loading and record.status == .loading) return false;
    const removed = root.cjs_cache.fetchRemove(filename) orelse return true;
    if (root.cjs_cache_view) |view| _ = view.properties.remove(removed.key);
    // A module env (and any closure it exported) still points at this key for
    // `__filename`/`module_path`; keep it alive until the root is torn down.
    root.owned_strings.append(root.allocator, removed.key) catch {};
    root.allocator.destroy(removed.value);
    return true;
}

fn installCjsRecord(env: *Environment, filename: []u8, exports_value: ast.Value, loaded: bool) !*CjsRecord {
    const root = env.root();
    const module_obj = try makeCjsModule(env, filename, exports_value);
    const record = try root.allocator.create(CjsRecord);
    record.* = .{ .filename = filename, .module = module_obj, .status = if (loaded) .loaded else .loading };
    cacheCjsRecord(root, record) catch |err| {
        root.allocator.destroy(record);
        return err;
    };
    if (loaded) try module_obj.properties.put("loaded", .{ .boolean = true });
    return record;
}

fn loadCjsJson(env: *Environment, filename: []const u8, content: []const u8) anyerror!ast.Value {
    const allocator = env.allocator;
    const root = env.root();
    const parsed = jsonMod.Parse(&[_]ast.Value{.{ .string = content }}, root);
    if (root.throw_hit) {
        if (env != root) {
            env.throw_hit = true;
            env.throw_value = root.throw_value;
            root.throw_hit = false;
            root.throw_value = .{ .void = {} };
        }
        return error.Thrown;
    }
    const value = switch (parsed) {
        .value => |v| v,
        .void => ast.Value{ .void = {} },
    };
    const cache_key = try allocator.dupe(u8, filename);
    _ = installCjsRecord(env, cache_key, value, true) catch |err| {
        allocator.free(cache_key);
        return err;
    };
    return value;
}

fn loadCjsFile(env: *Environment, filename: []const u8) anyerror!ast.Value {
    const allocator = env.allocator;
    const root = env.root();
    if (root.cjs_cache.get(filename)) |record| return cjsExports(record);
    const io = env.io orelse return error.NoIo;
    const ext = std.fs.path.extension(filename);
    if (std.mem.eql(u8, ext, ".mjs")) return error.RequireEsm;
    if (!std.mem.eql(u8, ext, ".json") and !std.mem.eql(u8, ext, ".cjs") and try packageTypeIsModule(env, filename)) {
        return error.RequireEsm;
    }
    const content = std.Io.Dir.cwd().readFileAlloc(io, filename, allocator, std.Io.Limit.limited(10 * 1024 * 1024)) catch return error.ModuleNotFound;
    var content_stored = false;
    errdefer if (!content_stored) allocator.free(content);
    if (std.mem.eql(u8, ext, ".json")) {
        defer allocator.free(content);
        return try loadCjsJson(env, filename, content);
    }

    const LexerT = @import("lexer.zig").Lexer;
    const ParserT = @import("parser.zig").Parser;
    var lexer = LexerT.init(content);
    var parser = ParserT.init(&lexer, allocator) catch return error.SyntaxError;
    var parser_stored = false;
    errdefer if (!parser_stored) parser.deinit();
    const statements = parser.parseProgram() catch return error.SyntaxError;
    try root.module_contents.append(allocator, content);
    content_stored = true;
    try root.module_arenas.append(allocator, parser.arena);
    parser_stored = true;

    const cache_key = try allocator.dupe(u8, filename);
    var key_stored = false;
    errdefer if (!key_stored) allocator.free(cache_key);
    const exports_obj = try ast.ObjectValue.initWithProto(allocator, env.objectPrototype());
    try root.objects.append(allocator, exports_obj);
    const record = try installCjsRecord(env, cache_key, .{ .js_object = exports_obj }, false);
    key_stored = true;

    const module_env = try allocator.create(Environment);
    module_env.* = try Environment.initWithIo(allocator, root, io);
    module_env.module_path = cache_key;
    module_env.module_dir = std.fs.path.dirname(cache_key) orelse ".";
    try root.module_envs.append(root.allocator, module_env);
    try module_env.values.put("module", .{ .js_object = record.module });
    try module_env.values.put("exports", .{ .js_object = exports_obj });
    try module_env.values.put("__filename", .{ .string = cache_key });
    try module_env.values.put("__dirname", .{ .string = module_env.module_dir.? });
    try module_env.values.put("this", .{ .js_object = exports_obj });

    for (statements) |stmt| {
        _ = evaluate(stmt, module_env) catch |err| {
            if (module_env.throw_hit and env != module_env) {
                env.throw_hit = true;
                env.throw_value = module_env.throw_value;
                module_env.throw_hit = false;
                module_env.throw_value = .{ .void = {} };
            }
            _ = removeCjsCacheEntry(root, cache_key, true);
            return err;
        };
        if (module_env.throw_hit) {
            if (env != module_env) {
                env.throw_hit = true;
                env.throw_value = module_env.throw_value;
                module_env.throw_hit = false;
                module_env.throw_value = .{ .void = {} };
            }
            _ = removeCjsCacheEntry(root, cache_key, true);
            return error.Thrown;
        }
    }
    record.status = .loaded;
    try record.module.properties.put("loaded", .{ .boolean = true });
    return cjsExports(record);
}

fn getNodeBuiltin(env: *Environment, name: []const u8) !?ast.Value {
    const root = env.root();
    if (std.mem.eql(u8, name, "path")) {
        const obj = env.getBuiltinObject("path") orelse return null;
        return .{ .object = @ptrCast(@alignCast(obj)) };
    }
    if (std.mem.eql(u8, name, "process")) {
        return env.get("process");
    }
    if (std.mem.eql(u8, name, "fs") or std.mem.eql(u8, name, "os")) {
        const obj = env.getBuiltinObject(name) orelse return null;
        return .{ .object = @ptrCast(@alignCast(obj)) };
    }
    if (std.mem.eql(u8, name, "events")) {
        if (root.node_module_cache.get(name)) |cached| return cached;
        const obj = try ast.ObjectValue.initWithProto(root.allocator, root.objectPrototype());
        try root.objects.append(root.allocator, obj);
        try obj.properties.put("EventEmitter", .{ .object = @ptrCast(&eventEmitterMod.EVENT_EMITTER_OBJECT) });
        const value = ast.Value{ .js_object = obj };
        try root.node_module_cache.put(name, value);
        return value;
    }
    if (std.mem.eql(u8, name, "stream")) {
        if (root.node_module_cache.get(name)) |cached| return cached;
        const value = try streamMod.makeModule(env);
        try root.node_module_cache.put(name, value);
        return value;
    }
    if (std.mem.eql(u8, name, "http") or std.mem.eql(u8, name, "https")) {
        if (root.node_module_cache.get(name)) |cached| return cached;
        const value = if (std.mem.eql(u8, name, "https"))
            try httpMod.makeHttpsModule(env)
        else
            try httpMod.makeHttpModule(env);
        try root.node_module_cache.put(name, value);
        return value;
    }
    if (root.node_module_cache.get(name)) |cached| return cached;
    const obj = try ast.ObjectValue.initWithProto(env.allocator, env.objectPrototype());
    try root.objects.append(root.allocator, obj);
    if (std.mem.eql(u8, name, "buffer")) {
        if (env.get("Buffer")) |buffer_ctor| try obj.properties.put("Buffer", buffer_ctor);
        try obj.properties.put("kMaxLength", .{ .integer = 4294967296 });
    }
    const value = ast.Value{ .js_object = obj };
    try root.node_module_cache.put(name, value);
    return value;
}

fn requireError(env: *Environment, code: []const u8, message: []const u8, with_stack: bool) builtinsTypes.BuiltinResult {
    _ = throwError(env, "Error", .{ .string = message });
    if (env.throw_value == .js_object) {
        const obj = env.throw_value.js_object;
        obj.properties.put("code", .{ .string = code }) catch {};
        if (with_stack) {
            const caller = callerModuleEnvironment(env);
            if (caller.module_path) |filename| {
                const arr = ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
                env.root().arrays.append(env.root().allocator, arr) catch {};
                arr.elements.append(env.allocator, .{ .string = filename }) catch {};
                obj.properties.put("requireStack", .{ .array = arr }) catch {};
            }
        }
    }
    return .{ .value = .{ .void = {} } };
}

pub fn requireFn(args: []const ast.Value, env: *Environment) builtinsTypes.BuiltinResult {
    if (args.len < 1 or args[0] != .string) {
        _ = throwError(env, "TypeError", .{ .string = "The \"id\" argument must be of type string" });
        if (env.throw_value == .js_object) env.throw_value.js_object.properties.put("code", .{ .string = "ERR_INVALID_ARG_TYPE" }) catch {};
        return .{ .value = .{ .void = {} } };
    }
    const specifier = args[0].string;
    const resolved = resolveCjsSpecifier(env, specifier) catch |err| {
        if (err == error.RequireEsm) {
            const message = std.fmt.allocPrint(env.allocator, "require() of ES Module {s} from {s} not supported", .{ specifier, callerModuleEnvironment(env).module_path orelse "<entry>" }) catch "require() of ES Module is not supported";
            if (message.ptr != specifier.ptr) env.owned_strings.append(env.allocator, message) catch {};
            return requireError(env, "ERR_REQUIRE_ESM", message, false);
        }
        if (err == error.UnknownFileExtension) return requireError(env, "ERR_UNKNOWN_FILE_EXTENSION", "Unknown file extension", false);
        const message = std.fmt.allocPrint(env.allocator, "Cannot find module '{s}'", .{specifier}) catch "Cannot find module";
        env.owned_strings.append(env.allocator, message) catch {};
        return requireError(env, "MODULE_NOT_FOUND", message, true);
    };
    switch (resolved) {
        .builtin => |name| {
            if (getNodeBuiltin(env, name) catch null) |value| return .{ .value = value };
            return requireError(env, "MODULE_NOT_FOUND", "Cannot find module", true);
        },
        .file => |filename| {
            defer env.allocator.free(filename);
            const value = loadCjsFile(env, filename) catch |err| switch (err) {
                error.Thrown => return .{ .value = .{ .void = {} } },
                error.RequireEsm => return requireError(env, "ERR_REQUIRE_ESM", "require() of ES Module is not supported", false),
                error.UnknownFileExtension => return requireError(env, "ERR_UNKNOWN_FILE_EXTENSION", "Unknown file extension", false),
                error.SyntaxError => {
                    _ = throwError(env, "SyntaxError", .{ .string = "Unexpected token in CommonJS module" });
                    return .{ .value = .{ .void = {} } };
                },
                else => return requireError(env, "MODULE_NOT_FOUND", "Cannot find module", true),
            };
            return .{ .value = value };
        },
    }
}

pub fn requireResolveFn(args: []const ast.Value, env: *Environment) builtinsTypes.BuiltinResult {
    if (args.len < 1 or args[0] != .string) {
        _ = throwError(env, "TypeError", .{ .string = "The \"id\" argument must be of type string" });
        if (env.throw_value == .js_object) env.throw_value.js_object.properties.put("code", .{ .string = "ERR_INVALID_ARG_TYPE" }) catch {};
        return .{ .value = .{ .void = {} } };
    }
    const specifier = args[0].string;
    const resolved = resolveCjsSpecifier(env, specifier) catch |err| {
        if (err == error.RequireEsm) return requireError(env, "ERR_REQUIRE_ESM", "require() of ES Module is not supported", false);
        if (err == error.UnknownFileExtension) return requireError(env, "ERR_UNKNOWN_FILE_EXTENSION", "Unknown file extension", false);
        const message = std.fmt.allocPrint(env.allocator, "Cannot find module '{s}'", .{specifier}) catch "Cannot find module";
        env.owned_strings.append(env.allocator, message) catch {};
        return requireError(env, "MODULE_NOT_FOUND", message, true);
    };
    return switch (resolved) {
        .builtin => |name| .{ .value = .{ .string = name } },
        .file => |filename| blk: {
            const owned = env.allocator.dupe(u8, filename) catch break :blk .{ .value = .{ .void = {} } };
            env.allocator.free(filename);
            env.owned_strings.append(env.allocator, owned) catch {};
            break :blk .{ .value = .{ .string = owned } };
        },
    };
}

pub fn installRequire(env: *Environment) !void {
    const root = env.root();
    if (root.cjs_cache_view != null) return;
    const view = try ast.ObjectValue.initWithProto(env.allocator, env.objectPrototype());
    try root.objects.append(root.allocator, view);
    root.cjs_cache_view = view;
    const require_stub = try createBuiltinFunctionStub(root, "require");
    try require_stub.js_object.properties.put("resolve", try createBuiltinFunctionStub(root, "require.resolve"));
    try require_stub.js_object.properties.put("cache", .{ .js_object = view });
    try require_stub.js_object.properties.put("main", .{ .void = {} });
    try root.values.put("require", require_stub);
    try root.constants.put("require", {});
    if (root.global_this) |global| try global.properties.put("require", require_stub);
}

pub fn evaluate(node: *ast.Node, env: *Environment) !ast.Value {
    const setLoopVar = struct {
        fn set(scope: *Environment, kind: ast.ForOfKind, name: []const u8, val: ast.Value) !void {
            switch (kind) {
                .Const => {
                    try scope.values.put(name, val);
                    if (!scope.constants.contains(name)) {
                        try scope.constants.put(name, {});
                    }
                },
                .Let => {
                    try scope.values.put(name, val);
                },
                .Var => {
                    try scope.setVar(name, val);
                },
            }
        }
    }.set;

    switch (node.*) {
        .IntegerLiteral => |i| return .{ .integer = i.value },
        .FloatLiteral => |f| return .{ .float = f.value },
        .BigIntLiteral => |b| {
            const big = ast.BigIntValue.fromString(env.allocator, b.value) catch return .{ .void = {} };
            env.bigints.append(env.allocator, big) catch {};
            return .{ .big_int = big };
        },
        .StringLiteral => |s| return .{ .string = s.value },
        .BooleanLiteral => |b| return .{ .boolean = b.value },
        .NullLiteral => return .{ .null = {} },
        .VoidLiteral => return .{ .void = {} },
        .ArrayLiteral => |a| {
            const array_obj = try ast.ArrayObject.init(env.allocator);
            errdefer array_obj.deinit();

            for (a.elements) |elem| {
                if (elem.* == .SpreadExpression) {
                    const spread_val = try evaluate(elem.SpreadExpression.value, env);
                    switch (spread_val) {
                        .array => |src_arr| {
                            for (src_arr.elements.items) |item| {
                                // Spread reads holes as undefined (ArrayIterator), so the
                                // new array gets dense undefined values, not new holes.
                                const value: ast.Value = if (item == .hole) .{ .void = {} } else item;
                                try array_obj.elements.append(env.allocator, value);
                            }
                        },
                        .js_object => |obj| {
                            if (typedArrayMod.isTypedArray(spread_val)) {
                                const len = typedArrayMod.getLength(spread_val);
                                var idx: usize = 0;
                                while (idx < len) : (idx += 1) try array_obj.elements.append(env.allocator, typedArrayMod.getElement(spread_val, idx, env));
                                continue;
                            }
                            var handled = false;
                            const type_tag = obj.slotGet("@@type");
                            if (type_tag != null and type_tag.? == .string) {
                                if (std.mem.eql(u8, type_tag.?.string, "Set")) {
                                    handled = true;
                                    if (obj.slotGet("@@setValues")) |vals| {
                                        if (vals == .array) {
                                            for (vals.array.elements.items) |item| {
                                                try array_obj.elements.append(env.allocator, item);
                                            }
                                        }
                                    }
                                } else if (std.mem.eql(u8, type_tag.?.string, "Map")) {
                                    handled = true;
                                    if (obj.slotGet("@@mapEntries")) |ents| {
                                        if (ents == .array) {
                                            for (ents.array.elements.items) |item| {
                                                try array_obj.elements.append(env.allocator, item);
                                            }
                                        }
                                    }
                                }
                            }
                            if (!handled) try appendIterableValues(env, &array_obj.elements, spread_val);
                        },
                        .string => |s| {
                            // String iteration yields code points.
                            var spos: usize = 0;
                            while (spos < s.len) {
                                const d = builtinsTypes.decodeUtf8At(s, spos);
                                try array_obj.elements.append(env.allocator, .{ .string = s[spos .. spos + d.len] });
                                spos += d.len;
                            }
                        },
                        .generator => |gen| {
                            while (true) {
                                const next_val = try evaluateGeneratorNext(gen, env);
                                if (next_val != .js_object) break;
                                const done = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                                if (done == .boolean and done.boolean) break;
                                const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                                try array_obj.elements.append(env.allocator, val);
                            }
                        },
                        .iterator => |it| {
                            while (true) {
                                const next_val = it.next(env.allocator, &env.arrays, &env.objects);
                                if (next_val != .js_object) break;
                                const done = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                                if (done == .boolean and done.boolean) break;
                                const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                                try array_obj.elements.append(env.allocator, val);
                            }
                        },
                        else => {},
                    }
                } else if (elem.* == .Elision) {
                    try array_obj.elements.append(env.allocator, .{ .hole = {} });
                } else {
                    const val = try evaluate(elem, env);
                    try array_obj.elements.append(env.allocator, val);
                }
            }

            try env.arrays.append(env.allocator, array_obj);

            return .{ .array = array_obj };
        },
        .ObjectLiteral => |o| {
            if (o.is_template) {
                if (node.ObjectLiteral.cached_template) |cached| return cached;
            }
            const obj = try ast.ObjectValue.init(env.allocator);
            errdefer obj.deinit();
            obj.prototype = env.objectPrototype();

            for (o.properties) |prop| {
                if (prop.value.* == .SpreadExpression) {
                    const spread_val = try evaluate(prop.value.SpreadExpression.value, env);
                    if (spread_val == .js_object) {
                        try copyOwnEnumerableProperties(env, obj, spread_val.js_object);
                    } else if (spread_val == .array) {
                        for (spread_val.array.elements.items, 0..) |item, idx| {
                            if (item == .hole) continue;
                            var buf: [32]u8 = undefined;
                            const key = std.fmt.bufPrint(&buf, "{d}", .{idx}) catch continue;
                            const owned = try env.allocator.dupe(u8, key);
                            env.owned_strings.append(env.allocator, owned) catch {};
                            try obj.properties.put(owned, item);
                        }
                    }
                } else {
                    const val = try evaluate(prop.value, env);
                    const key = if (prop.key_expr) |ke| blk: {
                        const key_val = try evaluate(ke, env);
                        break :blk switch (key_val) {
                            .string => |s| s,
                            .integer => |i| blk2: {
                                var buf: [32]u8 = undefined;
                                const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                                const owned = try env.allocator.dupe(u8, s);
                                env.owned_strings.append(env.allocator, owned) catch {};
                                break :blk2 owned;
                            },
                            .float => |f| blk2: {
                                var buf: [64]u8 = undefined;
                                const s = std.fmt.bufPrint(&buf, "{d}", .{f}) catch return error.OutOfMemory;
                                const owned = try env.allocator.dupe(u8, s);
                                env.owned_strings.append(env.allocator, owned) catch {};
                                break :blk2 owned;
                            },
                            .boolean => |b| if (b) "true" else "false",
                            .null => "null",
                            .void => "undefined",
                            .symbol => |sym| blk2: {
                                const prop_name = try ast.symbolPropertyName(env.allocator, sym.property_key);
                                env.owned_strings.append(env.allocator, prop_name) catch {};
                                break :blk2 prop_name;
                            },
                            else => "[object Object]",
                        };
                    } else prop.key;
                    if (prop.kind == .init) {
                        switch (prop.value.*) {
                            .FunctionDeclaration, .ArrowFunction, .GeneratorDeclaration, .ClassExpression => try inferFunctionName(env, val, key),
                            else => {},
                        }
                        try obj.properties.put(key, val);
                    } else {
                        var accessor: *ast.ObjectValue = undefined;
                        if (obj.properties.get(key)) |existing| {
                            if (isAccessorValue(existing)) {
                                accessor = existing.js_object;
                            } else {
                                accessor = try ast.ObjectValue.init(env.allocator);
                                try env.objects.append(env.allocator, accessor);
                                try accessor.slotSet("@@native", .{ .string = "Accessor" });
                            }
                        } else {
                            accessor = try ast.ObjectValue.init(env.allocator);
                            try env.objects.append(env.allocator, accessor);
                            try accessor.slotSet("@@native", .{ .string = "Accessor" });
                        }
                        try accessor.properties.put(if (prop.kind == .get) "get" else "set", val);
                        try obj.properties.put(key, .{ .js_object = accessor });
                    }
                }
            }

            try env.objects.append(env.allocator, obj);
            if (o.is_template) {
                // Template objects are frozen and cached per site.
                obj.frozen = true;
                obj.sealed = true;
                obj.extensible = false;
                obj.setDescriptor("raw", .{ .writable = false, .enumerable = false, .configurable = false }) catch {};
                obj.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = false }) catch {};
                node.ObjectLiteral.cached_template = .{ .js_object = obj };
            }
            return .{ .js_object = obj };
        },
        .ArrayIndex => |a| {
            const array_val = try evaluate(a.array, env);
            if (array_val == .void or array_val == .null) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot read properties of null or undefined" });
                return error.Thrown;
            }
            if (proxyMod.isProxy(array_val)) {
                const index_val = try evaluate(a.index, env);
                const key = try ocKeyString(index_val, env);
                return try proxyGet(env, array_val, key, array_val);
            }
            if (array_val == .iterator) {
                return .{ .void = {} };
            }
            if (array_val == .generator) {
                const index_val = try evaluate(a.index, env);
                if (index_val == .symbol) {
                    const prop_name = try ast.symbolPropertyName(env.allocator, index_val.symbol.property_key);
                    env.owned_strings.append(env.allocator, prop_name) catch {};
                    if (std.mem.eql(u8, prop_name, "@@iterator")) {
                        return array_val;
                    }
                }
                return .{ .void = {} };
            }
            if (typedArrayMod.isTypedArray(array_val)) {
                const index_val = try evaluate(a.index, env);
                return typedArrayMod.getIndex(array_val, index_val, env);
            }
            if (array_val == .function or array_val == .closure) {
                const index_val = try evaluate(a.index, env);
                return try readIndexed(env, array_val, index_val);
            }
            if (array_val == .js_object) {
                const index_val = try evaluate(a.index, env);
                const key = switch (index_val) {
                    .string => |s| s,
                    .integer => |i| blk: {
                        var buf: [32]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                        const owned = try env.allocator.dupe(u8, s);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    .float => |f| blk: {
                        var buf: [64]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "{d}", .{f}) catch return error.OutOfMemory;
                        const owned = try env.allocator.dupe(u8, s);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    .symbol => |sym| blk: {
                        const prop_name = try ast.symbolPropertyName(env.allocator, sym.property_key);
                        env.owned_strings.append(env.allocator, prop_name) catch {};
                        break :blk prop_name;
                    },
                    else => return error.InvalidIndex,
                };
                if (array_val.js_object.slotGet("@@type")) |tag| {
                    if (tag == .string and std.mem.eql(u8, tag.string, "Buffer")) {
                        const n: ?usize = switch (index_val) {
                            .integer => |i| if (i >= 0) @intCast(i) else null,
                            .float => |f| if (f >= 0 and f == @trunc(f)) @intFromFloat(f) else null,
                            .string => |s| std.fmt.parseInt(usize, s, 10) catch null,
                            else => null,
                        };
                        const bytes = array_val.js_object.slotGet("@@bytes") orelse ast.Value{ .void = {} };
                        if (n != null and bytes == .array and n.? < bytes.array.elements.items.len) {
                            return bytes.array.elements.items[n.?];
                        }
                        return .{ .void = {} };
                    }
                }
                var cur: ?*ast.ObjectValue = array_val.js_object;
                while (cur) |o| {
                    if (o.properties.get(key)) |v| {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = array_val.js_object });
                        }
                        if (isAccessorValue(v)) return .{ .void = {} };
                        return v;
                    }
                    // The well-known Symbol.toStringTag tag lives in the
                    // slots map (internal storage); a plain string key
                    // must never reach it.
                    if (index_val == .symbol and index_val.symbol.id == @intFromEnum(ast.WellKnownSymbol.toStringTag)) {
                        if (o.slotGet(key)) |v| return v;
                    }
                    cur = o.prototype;
                }
                return .{ .void = {} };
            }
            if (array_val == .object) {
                const index_val = try evaluate(a.index, env);
                const key: []const u8 = switch (index_val) {
                    .string => |s| s,
                    .integer => |i| blk: {
                        var buf: [32]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                        const owned = try env.allocator.dupe(u8, s);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    .symbol => |sym| blk: {
                        const owned = try ast.symbolPropertyName(env.allocator, sym.property_key);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    else => return .{ .void = {} },
                };
                const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(array_val.object));
                if (std.mem.eql(u8, impl.name, "RegExp")) {
                    if (env.getRegExpLegacyProperty(key)) |v| return v;
                }
                if (index_val == .symbol and std.mem.eql(u8, key, "@@species") and (std.mem.eql(u8, impl.name, "Array") or std.mem.eql(u8, impl.name, "RegExp"))) return array_val;
                if (std.mem.eql(u8, key, "length")) {
                    if (builtinsTypes.builtinConstructorLength(impl.name)) |declared| return .{ .integer = declared };
                }
                if (impl.getProperty(key)) |v| {
                    // @@toStringTag table entries are symbol-keyed
                    // properties; the same string key must not reach them.
                    if (std.mem.eql(u8, key, "@@toStringTag") and index_val != .symbol) return .{ .void = {} };
                    return v;
                }
                if (impl.getStaticMethod(key) != null) return try createBuiltinMethodStub(env, impl.name, key);
                return .{ .void = {} };
            }
            if (array_val == .regexp) {
                const index_val = try evaluate(a.index, env);
                if (index_val == .symbol) {
                    const prop_name = try ast.symbolPropertyName(env.allocator, index_val.symbol.property_key);
                    env.owned_strings.append(env.allocator, prop_name) catch {};
                    return try regexpMod.getPropertyEnv(env, array_val.regexp, prop_name);
                }
                const key: []const u8 = switch (index_val) {
                    .string => |s| s,
                    .integer => |i| blk: {
                        var buf: [32]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                        const owned = try env.allocator.dupe(u8, s);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    .float => |f| blk: {
                        var buf: [64]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "{d}", .{f}) catch return error.OutOfMemory;
                        const owned = try env.allocator.dupe(u8, s);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    else => return .{ .void = {} },
                };
                return try regexpMod.getPropertyEnv(env, array_val.regexp, key);
            }
            if (array_val == .string) {
                const index_val = try evaluate(a.index, env);
                if (index_val == .symbol) {
                    const prop_name = try ast.symbolPropertyName(env.allocator, index_val.symbol.property_key);
                    env.owned_strings.append(env.allocator, prop_name) catch {};
                    if (env.getBuiltinPrototype("String")) |proto| {
                        return proto.properties.get(prop_name) orelse .{ .void = {} };
                    }
                    return .{ .void = {} };
                }
                const n: ?usize = switch (index_val) {
                    .integer => |i| if (i >= 0) @intCast(i) else null,
                    .float => |f| if (f >= 0 and f == @trunc(f)) @intFromFloat(f) else null,
                    else => null,
                };
                if (n) |i| {
                    if (i < array_val.string.len) {
                        const ch = try env.allocator.dupe(u8, array_val.string[i .. i + 1]);
                        env.owned_strings.append(env.allocator, ch) catch {};
                        return .{ .string = ch };
                    }
                }
                return .{ .void = {} };
            }
            if (array_val == .integer or array_val == .float or array_val == .boolean or array_val == .big_int) {
                const index_val = try evaluate(a.index, env);
                if (index_val == .symbol) {
                    const proto_name: []const u8 = switch (array_val) {
                        .integer, .float => "Number",
                        .boolean => "Boolean",
                        .big_int => "BigInt",
                        else => unreachable,
                    };
                    const prop_name = try ast.symbolPropertyName(env.allocator, index_val.symbol.property_key);
                    env.owned_strings.append(env.allocator, prop_name) catch {};
                    if (env.getBuiltinPrototype(proto_name)) |proto| {
                        return proto.properties.get(prop_name) orelse .{ .void = {} };
                    }
                }
                return .{ .void = {} };
            }
            if (array_val != .array) {
                return error.NotAnArray;
            }
            const index_val = try evaluate(a.index, env);
            const key_str: ?[]const u8 = switch (index_val) {
                .symbol => |sym| blk: {
                    const prop_name = try ast.symbolPropertyName(env.allocator, sym.property_key);
                    env.owned_strings.append(env.allocator, prop_name) catch {};
                    break :blk prop_name;
                },
                else => null,
            };

            if (key_str) |k| {
                if (array_val.array.extras) |extras| {
                    if (extras.properties.get(k)) |v| {
                        return v;
                    }
                }
                if (std.mem.eql(u8, k, "@@iterator")) {
                    const iter = try ast.ArrayIterator.initValues(env.allocator, array_val.array);
                    try env.iterators.append(env.allocator, iter);
                    return .{ .iterator = iter };
                }
                return .{ .void = {} };
            }

            if (keyToArrayIndex(index_val)) |index| {
                if (array_val.array.get(index)) |value| {
                    return if (value == .hole) .{ .void = {} } else value;
                }
                return .{ .void = {} };
            }
            if (index_val == .string) {
                if (array_val.array.extras) |extras| {
                    if (extras.properties.get(index_val.string)) |v| return v;
                }
                if (std.mem.eql(u8, index_val.string, "length")) {
                    return .{ .integer = @intCast(array_val.array.elements.items.len) };
                }
            }
            return .{ .void = {} };
        },
        .PropertySet => |p| {
            const object_val = try evaluate(p.object, env);
            const val = try evaluate(p.value, env);
            if (object_val == .void or object_val == .null) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot set property of undefined or null" });
                return error.Thrown;
            }
            if (object_val == .object) {
                if (eventEmitterMod.setStaticProperty(env, object_val, p.key, val)) return val;
                const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(object_val.object));
                const readonly = impl.getProperty(p.key) != null or
                    std.mem.eql(u8, p.key, "length") or
                    std.mem.eql(u8, p.key, "name") or
                    std.mem.eql(u8, p.key, "prototype");
                if (readonly) {
                    if (env.isStrict()) {
                        _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                        return error.Thrown;
                    }
                    return val;
                }
                return val;
            }
            if (object_val != .js_object) {
                return error.InvalidAssignmentTarget;
            }
            if (object_val.js_object.slotGet("@@class") != null and
                (std.mem.eql(u8, p.key, "name") or std.mem.eql(u8, p.key, "length")))
            {
                if (env.isStrict()) {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                    return error.Thrown;
                }
                return val;
            }
            if (isPrivateName(p.key)) {
                if (try assignAccessorProperty(env, object_val.js_object, p.key, val)) return val;
                if (brandHas(env, object_val.js_object, p.key) or brandHas(env, object_val.js_object.prototype orelse object_val.js_object, p.key)) {
                    try brandSet(env, object_val.js_object, p.key, val);
                    return val;
                }
                _ = throwNoPrivateBrand(env, p.key);
                return error.Thrown;
            }
            if (try assignAccessorProperty(env, object_val.js_object, p.key, val)) return val;
            if (!canPutProperty(object_val.js_object, p.key)) {
                if (env.isStrict()) {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                    return error.Thrown;
                }
                return val;
            }
            if (!try setAccessorProperty(env, object_val.js_object, p.key, val)) {
                try object_val.js_object.properties.put(p.key, val);
            }
            if (env.globalObject()) |g| {
                if (g == object_val.js_object) env.setGlobalProperty(p.key, val);
            }
            return val;
        },
        .DestructureDefault => |d| {
            const value = try evaluate(d.value, env);
            if (value == .void) {
                const chosen = try evaluate(d.default, env);
                if (d.name.len > 0 and isAnonymousFunctionNode(d.default)) {
                    try inferFunctionName(env, chosen, d.name);
                }
                return chosen;
            }
            return value;
        },
        .DestructureRest => |r| {
            const source = try evaluate(r.source, env);
            if (source == .void or source == .null) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot destructure null or undefined" });
                return error.Thrown;
            }
            const rest_obj = try ast.ObjectValue.init(env.allocator);
            try env.objects.append(env.allocator, rest_obj);
            if (source == .js_object) {
                var numeric = std.ArrayList(NumericRestKey).initCapacity(env.allocator, source.js_object.properties.map.count()) catch return error.OutOfMemory;
                defer numeric.deinit(env.allocator);
                var plain = std.ArrayList([]const u8).initCapacity(env.allocator, source.js_object.properties.map.count()) catch return error.OutOfMemory;
                defer plain.deinit(env.allocator);
                var symbols = std.ArrayList([]const u8).initCapacity(env.allocator, source.js_object.properties.map.count()) catch return error.OutOfMemory;
                defer symbols.deinit(env.allocator);
                var it = source.js_object.properties.iterator();
                while (it.next()) |entry| {
                    const key = entry.key_ptr.*;
                    const internal = key.len >= 2 and key[0] == '@' and key[1] == '@';
                    const symbol_key = internal and isSymbolPropertyKey(env, key);
                    if (internal and !symbol_key) continue;
                    if (!source.js_object.descriptorOf(key).enumerable) continue;
                    var skip = false;
                    for (r.exclude) |ex| {
                        if (std.mem.eql(u8, ex, key)) {
                            skip = true;
                            break;
                        }
                    }
                    if (skip) continue;
                    for (r.computed_exclude) |key_expr| {
                        const computed_value = evaluate(key_expr, env) catch continue;
                        const computed_key = ocKeyString(computed_value, env) catch continue;
                        if (std.mem.eql(u8, computed_key, key)) {
                            skip = true;
                            break;
                        }
                    }
                    if (skip) continue;
                    if (symbol_key) {
                        try symbols.append(env.allocator, key);
                    } else if (arrayIndexKey(key)) |index| {
                        try numeric.append(env.allocator, .{ .index = index, .key = key });
                    } else {
                        try plain.append(env.allocator, key);
                    }
                }
                std.mem.sort(NumericRestKey, numeric.items, {}, lessNumericRestKey);
                for (numeric.items) |nk| try putRestProperty(env, rest_obj, source.js_object, nk.key);
                for (plain.items) |key| try putRestProperty(env, rest_obj, source.js_object, key);
                for (symbols.items) |key| try putRestProperty(env, rest_obj, source.js_object, key);
            } else if (source == .string) {
                for (source.string, 0..) |ch, index| {
                    const key = std.fmt.allocPrint(env.allocator, "{d}", .{index}) catch return error.OutOfMemory;
                    env.owned_strings.append(env.allocator, key) catch {};
                    var skip = false;
                    for (r.exclude) |ex| {
                        if (std.mem.eql(u8, ex, key)) {
                            skip = true;
                            break;
                        }
                    }
                    for (r.computed_exclude) |key_expr| {
                        const computed_value = evaluate(key_expr, env) catch continue;
                        const computed_key = ocKeyString(computed_value, env) catch continue;
                        if (std.mem.eql(u8, computed_key, key)) {
                            skip = true;
                            break;
                        }
                    }
                    if (skip) continue;
                    const ch_str = std.fmt.allocPrint(env.allocator, "{c}", .{ch}) catch return error.OutOfMemory;
                    env.owned_strings.append(env.allocator, ch_str) catch {};
                    rest_obj.properties.put(key, .{ .string = ch_str }) catch return error.OutOfMemory;
                }
            }
            return .{ .js_object = rest_obj };
        },
        .Identifier => |i| {
            const had_throw = env.throw_hit;
            const resolved = env.get(i.name);
            if (!had_throw and env.throw_hit) return error.Thrown;
            if (resolved) |value| {
                if (value == .hole) {
                    _ = throwTdzValue(env, i.name);
                    return error.Thrown;
                }
                return value;
            } else if (env.getFunction(i.name)) |funcNode| {
                return .{ .function = @ptrCast(funcNode) };
            } else if (env.getBuiltinObject(i.name)) |obj| {
                return .{ .object = @ptrCast(obj) };
            } else if (env.getBuiltin(i.name) != null) {
                return try createBuiltinFunctionStub(env, i.name);
            } else if (env.globalObject()) |g| {
                if (g.properties.get(i.name)) |v| return v;
                return throwReferenceError(env, i.name);
            } else {
                return throwReferenceError(env, i.name);
            }
        },
        .BinaryExpression => |b| {
            if (b.operator == .Assign) {
                if (b.left.* == .ArrayLiteral or b.left.* == .ObjectLiteral) {
                    const value = try evaluate(b.right, env);
                    try assignDestructuringPattern(env, b.left, value);
                    return value;
                }
                if (b.left.* == .MemberAccess and b.left.MemberAccess.object.* == .Identifier and
                    std.mem.eql(u8, b.left.MemberAccess.object.Identifier.name, "super"))
                {
                    const val = try evaluate(b.right, env);
                    try setSuperProperty(env, b.left.MemberAccess.property, val);
                    return val;
                }
                if (b.left.* == .MemberAccess) {
                    const obj_val = try evaluate(b.left.MemberAccess.object, env);
                    if (proxyMod.isProxy(obj_val)) {
                        const val = try evaluate(b.right, env);
                        try proxySet(env, obj_val, b.left.MemberAccess.property, val, obj_val);
                        return val;
                    }
                    if (obj_val == .regexp) {
                        const val = try evaluate(b.right, env);
                        const ok = try regexpMod.setPropertyEnv(env, obj_val.regexp, b.left.MemberAccess.property, val);
                        if (!ok and env.isStrict()) {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot set property on RegExp object" });
                            return error.Thrown;
                        }
                        return val;
                    }
                    if (obj_val == .function or obj_val == .closure) {
                        const val = try evaluate(b.right, env);
                        const fn_node: *ast.Node = switch (obj_val) {
                            .function => @ptrCast(@alignCast(obj_val.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        if (std.mem.eql(u8, b.left.MemberAccess.property, "prototype") and
                            fn_node.* == .FunctionDeclaration and val == .js_object)
                        {
                            try env.setFunctionPrototype(fn_node, val.js_object);
                        } else {
                            try env.setFunctionProperty(fn_node, b.left.MemberAccess.property, val);
                        }
                        return val;
                    }
                    if (obj_val == .void or obj_val == .null) {
                        _ = try evaluate(b.right, env);
                        _ = throwError(env, "TypeError", .{ .string = "Cannot set property of undefined or null" });
                        return error.Thrown;
                    }
                    if (obj_val == .object) {
                        const val = try evaluate(b.right, env);
                        if (eventEmitterMod.setStaticProperty(env, obj_val, b.left.MemberAccess.property, val)) return val;
                        const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj_val.object));
                        const readonly = impl.getProperty(b.left.MemberAccess.property) != null or
                            std.mem.eql(u8, b.left.MemberAccess.property, "length") or
                            std.mem.eql(u8, b.left.MemberAccess.property, "name") or
                            std.mem.eql(u8, b.left.MemberAccess.property, "prototype");
                        if (readonly and env.isStrict()) {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                            return error.Thrown;
                        }
                        return val;
                    }
                    if (obj_val == .function or obj_val == .closure) {
                        const val = try evaluate(b.right, env);
                        const prop_name = b.left.MemberAccess.property;
                        const fn_node: *ast.Node = switch (obj_val) {
                            .function => @ptrCast(@alignCast(obj_val.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        if (!std.mem.eql(u8, prop_name, "name") and !std.mem.eql(u8, prop_name, "length")) {
                            if (std.mem.eql(u8, prop_name, "prototype") and fn_node.* == .FunctionDeclaration and val == .js_object) {
                                try env.setFunctionPrototype(fn_node, val.js_object);
                            } else {
                                try env.setFunctionProperty(fn_node, prop_name, val);
                            }
                        }
                        return val;
                    }
                    if (obj_val == .array) {
                        const val = try evaluate(b.right, env);
                        const prop_name = b.left.MemberAccess.property;
                        if (std.mem.eql(u8, prop_name, "length")) {
                            try arraySetLength(env, obj_val.array, val);
                            return val;
                        }
                        if (obj_val.array.extras == null) {
                            const extras = try ast.ObjectValue.init(env.allocator);
                            obj_val.array.extras = extras;
                        }
                        try obj_val.array.extras.?.properties.put(prop_name, val);
                        return val;
                    }
                    if (obj_val != .js_object) return error.InvalidAssignment;
                    const val = try evaluate(b.right, env);
                    const prop_name = b.left.MemberAccess.property;
                    if (!obj_val.js_object.extensible and obj_val.js_object.properties.get(prop_name) == null) {
                        if (env.isStrict()) {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot add property to non-extensible object" });
                            return error.Thrown;
                        }
                        return val;
                    }
                    if (try assignAccessorProperty(env, obj_val.js_object, prop_name, val)) return val;
                    if (!canPutProperty(obj_val.js_object, prop_name)) {
                        if (env.isStrict()) {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                            return error.Thrown;
                        }
                        return val;
                    }
                    if (!try setAccessorProperty(env, obj_val.js_object, prop_name, val)) {
                        try obj_val.js_object.properties.put(prop_name, val);
                    }
                    if (env.globalObject()) |g| {
                        if (g == obj_val.js_object) env.setGlobalProperty(b.left.MemberAccess.property, val);
                    }
                    return val;
                }
                if (b.left.* == .ArrayIndex) {
                    const ai = b.left.ArrayIndex;
                    if (ai.array.* == .Identifier and std.mem.eql(u8, ai.array.Identifier.name, "super")) {
                        const key_val = try evaluate(ai.index, env);
                        const val = try evaluate(b.right, env);
                        try setSuperProperty(env, try ocKeyString(key_val, env), val);
                        return val;
                    }
                    const obj_val = try evaluate(ai.array, env);
                    const key_val = try evaluate(ai.index, env);
                    const val = try evaluate(b.right, env);
                    if (obj_val == .void or obj_val == .null) {
                        _ = throwError(env, "TypeError", .{ .string = "Cannot set property of undefined or null" });
                        return error.Thrown;
                    }
                    if (proxyMod.isProxy(obj_val)) {
                        const key = try ocKeyString(key_val, env);
                        try proxySet(env, obj_val, key, val, obj_val);
                        return val;
                    }
                    if (typedArrayMod.isTypedArray(obj_val)) {
                        try typedArrayMod.setIndex(obj_val, key_val, val, env);
                        return val;
                    }
                    if (obj_val == .regexp) {
                        const key = try ocKeyString(key_val, env);
                        const ok = try regexpMod.setPropertyEnv(env, obj_val.regexp, key, val);
                        if (!ok and env.isStrict()) {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot set property on RegExp object" });
                            return error.Thrown;
                        }
                        return val;
                    }
                    if (obj_val == .object) {
                        const key = try ocKeyString(key_val, env);
                        if (eventEmitterMod.setStaticProperty(env, obj_val, key, val)) return val;
                        const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj_val.object));
                        const readonly = impl.getProperty(key) != null or
                            std.mem.eql(u8, key, "length") or
                            std.mem.eql(u8, key, "name") or
                            std.mem.eql(u8, key, "prototype") or
                            (std.mem.eql(u8, key, "@@species") and (std.mem.eql(u8, impl.name, "RegExp") or std.mem.eql(u8, impl.name, "Array")));
                        if (readonly and env.isStrict()) {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                            return error.Thrown;
                        }
                        return val;
                    }
                    if (obj_val == .function or obj_val == .closure) {
                        const key: []const u8 = try ocKeyString(key_val, env);
                        const fn_node: *ast.Node = switch (obj_val) {
                            .function => @ptrCast(@alignCast(obj_val.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        if (!std.mem.eql(u8, key, "name") and !std.mem.eql(u8, key, "length")) {
                            if (std.mem.eql(u8, key, "prototype") and fn_node.* == .FunctionDeclaration and val == .js_object) {
                                try env.setFunctionPrototype(fn_node, val.js_object);
                            } else {
                                try env.setFunctionProperty(fn_node, key, val);
                            }
                        }
                        return val;
                    }
                    if (obj_val == .js_object) {
                        if (obj_val.js_object.slotGet("@@type")) |tag| {
                            if (tag == .string and std.mem.eql(u8, tag.string, "Buffer")) {
                                if (keyToArrayIndex(key_val)) |index| {
                                    const bytes = obj_val.js_object.slotGet("@@bytes") orelse ast.Value{ .void = {} };
                                    if (bytes == .array and index < bytes.array.elements.items.len) {
                                        const byte: u8 = switch (val) {
                                            .integer => |i| if (i < 0) 0 else if (i > 255) 255 else @intCast(i),
                                            .float => |f| if (f < 0) 0 else if (f > 255) 255 else @intFromFloat(f),
                                            .boolean => |flag| if (flag) 1 else 0,
                                            else => 0,
                                        };
                                        bytes.array.elements.items[index] = .{ .integer = byte };
                                    }
                                }
                                return val;
                            }
                        }
                        const key: []const u8 = try ocKeyString(key_val, env);
                        if (try assignAccessorProperty(env, obj_val.js_object, key, val)) return val;
                        if (!canPutProperty(obj_val.js_object, key)) {
                            if (env.isStrict()) {
                                _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
                                return error.Thrown;
                            }
                            return val;
                        }
                        if (!try setAccessorProperty(env, obj_val.js_object, key, val)) {
                            try obj_val.js_object.properties.put(key, val);
                        }
                        if (env.globalObject()) |g| {
                            if (g == obj_val.js_object) env.setGlobalProperty(key, val);
                        }
                        return val;
                    }
                    if (obj_val == .array) {
                        switch (key_val) {
                            .integer => |i| {
                                if (i < 0) return val;
                                try obj_val.array.set(@intCast(i), val);
                                return val;
                            },
                            .float => |f| {
                                if (f < 0.0 or std.math.isNan(f)) return val;
                                try obj_val.array.set(@intFromFloat(f), val);
                                return val;
                            },
                            .big_int => |big| {
                                // Per ES2020: BigInt index out of range / negative -> assignment is a no-op (extends).
                                const i = big.toI64() orelse return val;
                                if (i < 0) return val;
                                try obj_val.array.set(@intCast(i), val);
                                return val;
                            },
                            else => {
                                // String/symbol keys: numeric strings are
                                // elements, everything else lands in extras.
                                try writeIndexed(env, obj_val, key_val, val);
                                return val;
                            },
                        }
                    }
                    return error.InvalidAssignment;
                }
                if (b.left.* != .Identifier) {
                    return error.InvalidAssignment;
                }
                const name = b.left.Identifier.name;
                const value = try evaluate(b.right, env);
                if (!b.parenthesized_lhs) {
                    switch (b.right.*) {
                        .FunctionDeclaration, .ArrowFunction, .GeneratorDeclaration, .ClassExpression => try inferFunctionName(env, value, name),
                        else => {},
                    }
                }
                try assignDestructureBinding(env, name, value);
                return value;
            }

            if (b.operator == .PlusAssign or b.operator == .MinusAssign or
                b.operator == .MultiplyAssign or b.operator == .DivideAssign or
                b.operator == .ModuloAssign or b.operator == .UnsignedRightShiftAssign or
                b.operator == .LeftShiftAssign or b.operator == .RightShiftAssign)
            {
                const target = b.left.*;
                const name = if (target == .Identifier) target.Identifier.name else "";
                var obj_val: ast.Value = .{ .void = {} };
                var key_val: ast.Value = .{ .void = {} };
                var resolved_with: ?*ast.ObjectValue = null;
                const current_val: ast.Value = switch (target) {
                    .Identifier => blk: {
                        const had_throw = env.throw_hit;
                        const v = env.get(name);
                        if (!had_throw and env.throw_hit) return error.Thrown;
                        resolved_with = env.last_with_obj;
                        break :blk v orelse return error.UndefinedVariable;
                    },
                    .MemberAccess => |m| blk: {
                        obj_val = try evaluate(m.object, env);
                        if (proxyMod.isProxy(obj_val)) {
                            break :blk try proxyGet(env, obj_val, m.property, obj_val);
                        }
                        if (obj_val == .array) {
                            if (std.mem.eql(u8, m.property, "length")) {
                                break :blk ast.Value{ .integer = @intCast(obj_val.array.elements.items.len) };
                            }
                            if (obj_val.array.extras) |extras| {
                                if (extras.properties.get(m.property)) |v| break :blk v;
                            }
                            break :blk ast.Value{ .void = {} };
                        }
                        if (obj_val != .js_object) return error.InvalidAssignment;
                        break :blk obj_val.js_object.properties.get(m.property) orelse ast.Value{ .void = {} };
                    },
                    .ArrayIndex => |ai| blk: {
                        obj_val = try evaluate(ai.array, env);
                        key_val = try evaluate(ai.index, env);
                        break :blk try readIndexed(env, obj_val, key_val);
                    },
                    else => return error.InvalidAssignment,
                };
                const right_val = try evaluate(b.right, env);
                const result: ast.Value = if (b.operator == .PlusAssign and
                    (current_val == .string or right_val == .string))
                blk: {
                    var buf = std.ArrayList(u8).initCapacity(env.allocator, 64) catch return error.OutOfMemory;
                    defer buf.deinit(env.allocator);
                    try appendValueString(env, &buf, current_val);
                    try appendValueString(env, &buf, right_val);
                    const s = buf.toOwnedSlice(env.allocator) catch return error.OutOfMemory;
                    env.owned_strings.append(env.allocator, s) catch {};
                    break :blk .{ .string = s };
                } else switch (b.operator) {
                    .PlusAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .integer = lv + rv },
                            .float => |rv| ast.Value{ .float = @as(f64, @floatFromInt(lv)) + rv },
                            else => return error.TypeMismatch,
                        },
                        .float => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .float = lv + @as(f64, @floatFromInt(rv)) },
                            .float => |rv| ast.Value{ .float = lv + rv },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    .MinusAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .integer = lv - rv },
                            .float => |rv| ast.Value{ .float = @as(f64, @floatFromInt(lv)) - rv },
                            else => return error.TypeMismatch,
                        },
                        .float => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .float = lv - @as(f64, @floatFromInt(rv)) },
                            .float => |rv| ast.Value{ .float = lv - rv },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    .MultiplyAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .integer = lv * rv },
                            .float => |rv| ast.Value{ .float = @as(f64, @floatFromInt(lv)) * rv },
                            else => return error.TypeMismatch,
                        },
                        .float => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .float = lv * @as(f64, @floatFromInt(rv)) },
                            .float => |rv| ast.Value{ .float = lv * rv },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    .DivideAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .float = @as(f64, @floatFromInt(lv)) / @as(f64, @floatFromInt(rv)) },
                            .float => |rv| ast.Value{ .float = @as(f64, @floatFromInt(lv)) / rv },
                            else => return error.TypeMismatch,
                        },
                        .float => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .float = lv / @as(f64, @floatFromInt(rv)) },
                            .float => |rv| ast.Value{ .float = lv / rv },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    .ModuloAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .integer = @mod(lv, rv) },
                            .float => |rv| ast.Value{ .float = @mod(@as(f64, @floatFromInt(lv)), rv) },
                            else => return error.TypeMismatch,
                        },
                        .float => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .float = @mod(lv, @as(f64, @floatFromInt(rv))) },
                            .float => |rv| ast.Value{ .float = @mod(lv, rv) },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    .PowerAssign => .{ .float = std.math.pow(f64, try valueToF64(current_val), try valueToF64(right_val)) },
                    .UnsignedRightShiftAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{
                                .integer = @as(i64, @as(u32, @bitCast(@as(i32, @truncate(lv)))) >> @as(u5, @intCast(rv & 0x1f))),
                            },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    .LeftShiftAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .integer = lv << @intCast(rv) },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    .RightShiftAssign => switch (current_val) {
                        .integer => |lv| switch (right_val) {
                            .integer => |rv| ast.Value{ .integer = lv >> @intCast(rv) },
                            else => return error.TypeMismatch,
                        },
                        else => return error.TypeMismatch,
                    },
                    else => unreachable,
                };
                switch (target) {
                    .Identifier => {
                        if (resolved_with) |w| {
                            try env.setResolvedWithBinding(w, name, result);
                        } else {
                            try assignDestructureBinding(env, name, result);
                        }
                    },
                    .MemberAccess => |m| {
                        if (proxyMod.isProxy(obj_val)) {
                            try proxySet(env, obj_val, m.property, result, obj_val);
                        } else if (obj_val == .function or obj_val == .closure) {
                            const fn_node: *ast.Node = switch (obj_val) {
                                .function => @ptrCast(@alignCast(obj_val.function)),
                                .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                                else => unreachable,
                            };
                            if (std.mem.eql(u8, m.property, "prototype") and fn_node.* == .FunctionDeclaration and result == .js_object) {
                                try env.setFunctionPrototype(fn_node, result.js_object);
                            } else {
                                try env.setFunctionProperty(fn_node, m.property, result);
                            }
                        } else if (obj_val == .array) {
                            if (std.mem.eql(u8, m.property, "length")) {
                                try arraySetLength(env, obj_val.array, result);
                            } else {
                                if (obj_val.array.extras == null) {
                                    const extras = try ast.ObjectValue.init(env.allocator);
                                    obj_val.array.extras = extras;
                                }
                                try obj_val.array.extras.?.properties.put(m.property, result);
                            }
                        } else {
                            try obj_val.js_object.properties.put(m.property, result);
                        }
                    },
                    .ArrayIndex => try writeIndexed(env, obj_val, key_val, result),
                    else => unreachable,
                }
                return result;
            }

            if (b.operator == .Not) {
                const val = try evaluate(b.right, env);
                const result = switch (val) {
                    .boolean => |bv| !bv,
                    .integer => |iv| iv == 0,
                    .float => |fv| fv == 0.0,
                    .string => |sv| sv.len == 0,
                    .void => true,
                    else => false,
                };
                return .{ .boolean = result };
            }

            if (b.operator == .BitNot) {
                const val = try evaluate(b.right, env);
                return switch (val) {
                    .integer => |iv| .{ .integer = ~iv },
                    .float => |fv| .{ .integer = ~toInt32(fv) },
                    else => return error.TypeMismatch,
                };
            }

            if (b.operator == .Nullish) {
                const left = try evaluate(b.left, env);
                return switch (left) {
                    .void, .null => try evaluate(b.right, env),
                    else => left,
                };
            }

            // Logical assignment: &&=, ||=, ??= with short-circuit semantics.
            if (b.operator == .AndAssign or b.operator == .OrAssign or b.operator == .NullishAssign) {
                const current = try evaluate(b.left, env);
                const should_assign = switch (b.operator) {
                    .AndAssign => switch (current) {
                        .boolean => |v| v,
                        .integer => |v| v != 0,
                        .float => |v| v != 0.0 and !std.math.isNan(v),
                        .string => |v| v.len > 0,
                        else => current != .void and current != .null,
                    },
                    .OrAssign => switch (current) {
                        .boolean => |v| !v,
                        .integer => |v| v == 0,
                        .float => |v| v == 0.0 or std.math.isNan(v),
                        .string => |v| v.len == 0,
                        else => current == .void or current == .null,
                    },
                    .NullishAssign => current == .void or current == .null,
                    else => unreachable,
                };
                if (should_assign) {
                    const val = try evaluate(b.right, env);
                    // Set the value on the LHS target (Identifier, MemberAccess, or ArrayIndex)
                    switch (b.left.*) {
                        .Identifier => |ident| {
                            try assignDestructureBinding(env, ident.name, val);
                        },
                        .MemberAccess => |m| {
                            const obj_val = try evaluate(m.object, env);
                            if (proxyMod.isProxy(obj_val)) {
                                try proxySet(env, obj_val, m.property, val, obj_val);
                            } else if (obj_val == .function or obj_val == .closure) {
                                const fn_node: *ast.Node = switch (obj_val) {
                                    .function => @ptrCast(@alignCast(obj_val.function)),
                                    .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                                    else => unreachable,
                                };
                                if (std.mem.eql(u8, m.property, "prototype") and fn_node.* == .FunctionDeclaration and val == .js_object) {
                                    try env.setFunctionPrototype(fn_node, val.js_object);
                                } else {
                                    try env.setFunctionProperty(fn_node, m.property, val);
                                }
                            } else if (obj_val == .array) {
                                if (std.mem.eql(u8, m.property, "length")) {
                                    try arraySetLength(env, obj_val.array, val);
                                } else {
                                    if (obj_val.array.extras == null) {
                                        const extras = try ast.ObjectValue.init(env.allocator);
                                        obj_val.array.extras = extras;
                                    }
                                    try obj_val.array.extras.?.properties.put(m.property, val);
                                }
                            } else if (obj_val == .js_object) {
                                try obj_val.js_object.properties.put(m.property, val);
                            } else return error.InvalidAssignment;
                        },
                        .ArrayIndex => |ai| {
                            const obj_val = try evaluate(ai.array, env);
                            const idx_val = try evaluate(ai.index, env);
                            if (proxyMod.isProxy(obj_val)) {
                                const key = try ocKeyString(idx_val, env);
                                try proxySet(env, obj_val, key, val, obj_val);
                            } else if (obj_val == .array) {
                                const index = switch (idx_val) {
                                    .integer => |i| if (i >= 0) @as(usize, @intCast(i)) else return error.InvalidAssignmentTarget,
                                    else => return error.InvalidAssignmentTarget,
                                };
                                try obj_val.array.set(index, val);
                            } else if (obj_val == .js_object) {
                                const key: []const u8 = switch (idx_val) {
                                    .string => |s| s,
                                    .integer => |i| blk: {
                                        var buf: [32]u8 = undefined;
                                        const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                                        const owned = try env.allocator.dupe(u8, s);
                                        env.owned_strings.append(env.allocator, owned) catch {};
                                        break :blk owned;
                                    },
                                    else => return error.InvalidIndex,
                                };
                                try obj_val.js_object.properties.put(key, val);
                            } else return error.InvalidAssignment;
                        },
                        else => return error.InvalidAssignmentTarget,
                    }
                    return val;
                }
                return current;
            }

            if (b.operator == .Pipe) {
                const left_val = try evaluate(b.left, env);
                switch (b.right.*) {
                    .Identifier => |ident| {
                        if (env.getBuiltin(ident.name)) |builtin_fn| {
                            var args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 0);
                            defer args.deinit(env.allocator);
                            try args.append(env.allocator, left_val);
                            const result = builtin_fn(args.items, env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result) {
                                .value => |val| val,
                                .void => .{ .float = 0.0 },
                            };
                        }
                        const func_node = env.getFunction(ident.name) orelse return error.UndefinedFunction;
                        var pipe_ident_args = [_]ast.Value{left_val};
                        return try invokeFunctionNode(func_node, &pipe_ident_args, env, .{ .void = {} });
                    },
                    .FunctionCall => |fc| {
                        var func_env = try Environment.init(env.allocator, env);
                        defer func_env.deinit();
                        const func_node = env.getFunction(fc.name) orelse {
                            if (env.getBuiltin(fc.name)) |builtin_fn| {
                                var args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 0);
                                defer args.deinit(env.allocator);
                                try args.append(env.allocator, left_val);
                                for (fc.arguments) |arg| {
                                    const val = try evaluate(arg, env);
                                    try args.append(env.allocator, val);
                                }
                                const result = builtin_fn(args.items, env);
                                if (env.throw_hit) return error.Thrown;
                                return switch (result) {
                                    .value => |val| val,
                                    .void => .{ .float = 0.0 },
                                };
                            }
                            return error.UndefinedFunction;
                        };

                        var pipe_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + fc.arguments.len);
                        defer pipe_args.deinit(env.allocator);
                        try pipe_args.append(env.allocator, left_val);
                        for (fc.arguments) |arg| {
                            try pipe_args.append(env.allocator, try evaluate(arg, env));
                        }
                        return try invokeFunctionNode(func_node, pipe_args.items, env, .{ .void = {} });
                    },
                    else => return error.InvalidPipeline,
                }
            }

            if (b.operator == .Equal or b.operator == .NotEqual or
                b.operator == .StrictEqual or b.operator == .StrictNotEqual)
            {
                const left = try evaluate(b.left, env);
                const right = try evaluate(b.right, env);
                const result = switch (b.operator) {
                    .StrictEqual => valuesEqual(left, right),
                    .StrictNotEqual => !valuesEqual(left, right),
                    .Equal => looseValuesEqual(env.allocator, &env.bigints, left, right),
                    .NotEqual => !looseValuesEqual(env.allocator, &env.bigints, left, right),
                    else => unreachable,
                };
                return .{ .boolean = result };
            }

            if (b.operator == .And or b.operator == .Or) {
                const left = try evaluate(b.left, env);
                const left_truthy = switch (left) {
                    .boolean => |bv| bv,
                    .integer => |iv| iv != 0,
                    .float => |fv| fv != 0.0,
                    .big_int => |big| !big.value.eqlZero(),
                    .string => |sv| sv.len > 0,
                    .void, .null => false,
                    else => true,
                };

                if (b.operator == .And) {
                    if (!left_truthy) return left;
                    return try evaluate(b.right, env);
                } else {
                    if (left_truthy) return left;
                    return try evaluate(b.right, env);
                }
            }

            if (b.operator == .In and b.left.* == .PrivateNameRef) {
                const pname = b.left.PrivateNameRef.name;
                const r = try evaluate(b.right, env);
                if (r != .js_object) {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot use 'in' operator to search for private field on non-object" });
                    return error.Thrown;
                }
                return .{ .boolean = brandHas(env, r.js_object, pname) };
            }
            var left = try evaluate(b.left, env);
            var right = try evaluate(b.right, env);

            if (b.operator == .Plus) {
                left = try toPrimitiveForAddition(left, env);
                right = try toPrimitiveForAddition(right, env);
            }

            if (b.operator == .Plus and (left == .symbol or right == .symbol)) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
                return error.Thrown;
            }

            if (b.operator == .Plus and (left == .string or right == .string)) {
                var buf = std.ArrayList(u8).initCapacity(env.allocator, 64) catch return error.OutOfMemory;
                defer buf.deinit(env.allocator);
                switch (left) {
                    .string => |s| buf.appendSlice(env.allocator, s) catch return error.OutOfMemory,
                    .big_int => |bi| {
                        const digits = bi.toString(env.allocator) catch return error.OutOfMemory;
                        defer env.allocator.free(digits);
                        buf.appendSlice(env.allocator, digits) catch return error.OutOfMemory;
                    },
                    .integer => |i| {
                        var tmp: [32]u8 = undefined;
                        const written = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch return error.OutOfMemory;
                        buf.appendSlice(env.allocator, written) catch return error.OutOfMemory;
                    },
                    .float => |f| {
                        const s = if (std.math.isNan(f)) "NaN" else blk: {
                            var tmp: [64]u8 = undefined;
                            break :blk std.fmt.bufPrint(&tmp, "{d}", .{f}) catch return error.OutOfMemory;
                        };
                        buf.appendSlice(env.allocator, s) catch return error.OutOfMemory;
                    },
                    .boolean => |bl| {
                        const s = if (bl) "true" else "false";
                        buf.appendSlice(env.allocator, s) catch return error.OutOfMemory;
                    },
                    .void => buf.appendSlice(env.allocator, "undefined") catch return error.OutOfMemory,
                    .null => buf.appendSlice(env.allocator, "null") catch return error.OutOfMemory,
                    .hole => buf.appendSlice(env.allocator, "undefined") catch return error.OutOfMemory,
                    .regexp => |re| appendRegExpString(env.allocator, &buf, re) catch return error.OutOfMemory,
                    else => buf.appendSlice(env.allocator, "[object]") catch return error.OutOfMemory,
                }
                switch (right) {
                    .string => |s| buf.appendSlice(env.allocator, s) catch return error.OutOfMemory,
                    .big_int => |bi| {
                        const digits = bi.toString(env.allocator) catch return error.OutOfMemory;
                        defer env.allocator.free(digits);
                        buf.appendSlice(env.allocator, digits) catch return error.OutOfMemory;
                    },
                    .integer => |i| {
                        var tmp: [32]u8 = undefined;
                        const written = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch return error.OutOfMemory;
                        buf.appendSlice(env.allocator, written) catch return error.OutOfMemory;
                    },
                    .float => |f| {
                        const s = if (std.math.isNan(f)) "NaN" else blk: {
                            var tmp: [64]u8 = undefined;
                            break :blk std.fmt.bufPrint(&tmp, "{d}", .{f}) catch return error.OutOfMemory;
                        };
                        buf.appendSlice(env.allocator, s) catch return error.OutOfMemory;
                    },
                    .boolean => |bl| {
                        const s = if (bl) "true" else "false";
                        buf.appendSlice(env.allocator, s) catch return error.OutOfMemory;
                    },
                    .void => buf.appendSlice(env.allocator, "undefined") catch return error.OutOfMemory,
                    .null => buf.appendSlice(env.allocator, "null") catch return error.OutOfMemory,
                    .hole => buf.appendSlice(env.allocator, "undefined") catch return error.OutOfMemory,
                    .regexp => |re| appendRegExpString(env.allocator, &buf, re) catch return error.OutOfMemory,
                    else => buf.appendSlice(env.allocator, "[object]") catch return error.OutOfMemory,
                }
                const owned = buf.toOwnedSlice(env.allocator) catch return error.OutOfMemory;
                env.owned_strings.append(env.allocator, owned) catch {};
                return .{ .string = owned };
            }

            if (b.operator == .In) {
                // ECMAScript 12.9.3: check if `left` is a property of `right`.
                // The left operand is coerced to a string; the right must be an object.
                const key = switch (left) {
                    .string => |s| s,
                    .integer => |i| blk: {
                        var buf: [32]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                        const owned = try env.allocator.dupe(u8, s);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    .float => |f| blk: {
                        var buf: [64]u8 = undefined;
                        const s = std.fmt.bufPrint(&buf, "{d}", .{f}) catch return error.OutOfMemory;
                        const owned = try env.allocator.dupe(u8, s);
                        env.owned_strings.append(env.allocator, owned) catch {};
                        break :blk owned;
                    },
                    .boolean => |bv| if (bv) "true" else "false",
                    .symbol => |sym| blk: {
                        const prop_name = try ast.symbolPropertyName(env.allocator, sym.property_key);
                        env.owned_strings.append(env.allocator, prop_name) catch {};
                        break :blk prop_name;
                    },
                    else => return .{ .boolean = false },
                };
                if (proxyMod.isProxy(right)) {
                    return .{ .boolean = try proxyHas(env, right, key) };
                }
                if (typedArrayMod.isManaged(right)) {
                    return .{ .boolean = typedArrayMod.hasProperty(right, key) };
                }
                return switch (right) {
                    .js_object => |obj| blk: {
                        var cur: ?*ast.ObjectValue = obj;
                        while (cur) |o| {
                            if (o.properties.contains(key)) break :blk .{ .boolean = true };
                            if (left == .symbol and left.symbol.id == @intFromEnum(ast.WellKnownSymbol.toStringTag) and o.slotHas(key)) break :blk .{ .boolean = true };
                            // String "#x" in obj is a plain property check,
                            // never a PrivateIn brand test.
                            cur = o.prototype;
                        }
                        break :blk .{ .boolean = false };
                    },
                    .array => |arr| blk: {
                        if (std.mem.eql(u8, key, "length")) break :blk .{ .boolean = true };
                        if (arr.extras) |extras| {
                            if (extras.properties.contains(key)) break :blk .{ .boolean = true };
                        }
                        if (arrayKeyIndex(key)) |index| {
                            if (index < arr.elements.items.len and arr.elements.items[index] != .hole) break :blk .{ .boolean = true };
                        }
                        // Inherited properties (Array.prototype chain).
                        var cur: ?*ast.ObjectValue = if (arr.prototype_set) arr.prototype else env.arrayPrototype();
                        while (cur) |o| {
                            if (o.properties.contains(key)) break :blk .{ .boolean = true };
                            cur = o.prototype;
                        }
                        break :blk .{ .boolean = false };
                    },
                    .string => |s| blk: {
                        const index = std.fmt.parseInt(usize, key, 10) catch break :blk ast.Value{ .boolean = false };
                        break :blk .{ .boolean = index < s.len };
                    },
                    .regexp => |re| blk: {
                        // Own `lastIndex` and extras, plus the accessor
                        // properties and methods on RegExp.prototype.
                        if (regexpMod.hasOwn(re, key)) break :blk .{ .boolean = true };
                        if (regexpMod.getProperty(re, key) != .void) break :blk .{ .boolean = true };
                        if (regexpMod.effectivePrototype(env, re)) |proto| {
                            var cur: ?*ast.ObjectValue = proto;
                            while (cur) |o| {
                                if (o.properties.contains(key) or o.slotHas(key)) break :blk .{ .boolean = true };
                                cur = o.prototype;
                            }
                        }
                        break :blk .{ .boolean = false };
                    },
                    else => .{ .boolean = false },
                };
            }

            if (b.operator == .InstanceOf) {
                // ECMAScript 12.9.4: left instanceof right.
                // If left is a primitive value, return false immediately.
                switch (left) {
                    .array, .js_object, .function, .closure, .generator, .iterator, .regexp => {},
                    else => return .{ .boolean = false },
                }
                // User-defined constructors: compare against the stable
                // `.prototype` object created for the function AST node.
                if (right == .function or right == .closure) {
                    const fn_node: *ast.Node = switch (right) {
                        .function => |f| @ptrCast(@alignCast(f)),
                        .closure => |c| @ptrCast(@alignCast(c.func_node)),
                        else => unreachable,
                    };
                    if (fn_node.* == .FunctionDeclaration and left == .js_object) {
                        const target = env.getFunctionPrototype(fn_node) catch return error.OutOfMemory;
                        var cur = left.js_object.prototype;
                        while (cur) |o| {
                            if (o == target) return .{ .boolean = true };
                            cur = o.prototype;
                        }
                    }
                    return .{ .boolean = false };
                }
                // Class constructors: walk the instance prototype chain.
                if (right == .js_object and right.js_object.properties.get("prototype") != null) {
                    const target = classPrototypeOf(right) orelse return .{ .boolean = false };
                    var cur: ?*ast.ObjectValue = switch (left) {
                        .js_object => |obj| obj.prototype,
                        .array => |arr| if (arr.prototype_set) arr.prototype else env.arrayPrototype(),
                        else => null,
                    };
                    while (cur) |o| {
                        if (o == target) return .{ .boolean = true };
                        cur = o.prototype;
                    }
                    return .{ .boolean = false };
                }
                // Get the constructor name from the right operand.
                const constructor_name: ?[]const u8 = switch (right) {
                    .object => |obj_ptr| blk: {
                        const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj_ptr));
                        break :blk impl.name;
                    },
                    else => null,
                };
                const name = constructor_name orelse return .{ .boolean = false };
                // Check the left operand's type identity.
                return .{
                    .boolean = switch (left) {
                        .array => std.mem.eql(u8, name, "Array") or std.mem.eql(u8, name, "Object"),
                        .regexp => std.mem.eql(u8, name, "RegExp"),
                        .js_object => |obj| blk: {
                            if (typedArrayMod.isArrayBuffer(left)) {
                                if (typedArrayMod.getTag(left)) |tag| {
                                    if (std.mem.eql(u8, tag, name)) break :blk true;
                                }
                            }
                            if (typedArrayMod.isDataView(left) and std.mem.eql(u8, name, "DataView")) break :blk true;
                            if (typedArrayMod.getKind(left)) |kind| {
                                if (std.mem.eql(u8, typedArrayMod.kindName(kind), name)) break :blk true;
                            }
                            const tag = obj.slotGet("@@type");
                            if (tag) |t| {
                                if (t == .string and std.mem.eql(u8, t.string, name)) break :blk true;
                                // Error subtypes: check @@subtype (e.g. "SyntaxError")
                                const subtype = obj.slotGet("@@subtype");
                                if (subtype) |st| {
                                    if (st == .string and std.mem.eql(u8, st.string, name)) break :blk true;
                                }
                            }
                            // Instances of subclasses of a builtin
                            // constructor (e.g. `class X extends Iterator`)
                            // carry no @@type tag of their own, but the
                            // builtin prototype is in their chain.
                            var cur: ?*ast.ObjectValue = obj.prototype;
                            while (cur) |o| {
                                if (o.slotGet("@@proto_name")) |pn| {
                                    if (pn == .string and std.mem.eql(u8, pn.string, name)) break :blk true;
                                }
                                cur = o.prototype;
                            }
                            // Plain objects match "Object" constructor.
                            break :blk std.mem.eql(u8, name, "Object");
                        },
                        .iterator, .array_iterator, .generator => std.mem.eql(u8, name, "Iterator"),
                        else => false,
                    },
                };
            }

            if (b.operator == .Minus and left == .integer and left.integer == 0 and right == .big_int) {
                const result = ast.BigIntValue.init(env.allocator) catch return error.OutOfMemory;
                env.bigints.append(env.allocator, result) catch {};
                result.value.copy(right.big_int.value.toConst()) catch return error.OutOfMemory;
                result.value.negate();
                return .{ .big_int = result };
            }

            // Mixing BigInt with any non-BigInt operand is a TypeError for
            // arithmetic and bitwise operators. `0 - x` remains the internal
            // encoding of unary minus, so allow that one shape for BigInt.
            if ((left == .big_int) != (right == .big_int)) {
                const unary_minus = b.operator == .Minus and left == .integer and left.integer == 0 and right == .big_int;
                if (!unary_minus) {
                    switch (b.operator) {
                        .Equal, .NotEqual, .StrictEqual, .StrictNotEqual, .LessThan, .LessThanOrEqual, .GreaterThan, .GreaterThanOrEqual => {},
                        else => {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot mix BigInt and other types, use explicit conversions" });
                            return error.Thrown;
                        },
                    }
                }
            }

            if (left == .big_int and right == .big_int) {
                const lb = left.big_int;
                const rb = right.big_int;
                // Allocate a result BigInt and dispatch by operator.
                const result = ast.BigIntValue.init(env.allocator) catch return error.OutOfMemory;
                env.bigints.append(env.allocator, result) catch {};
                switch (b.operator) {
                    .Plus => {
                        result.value.copy(lb.value.toConst()) catch return error.OutOfMemory;
                        result.value.add(&lb.value, &rb.value) catch return error.OutOfMemory;
                    },
                    .Minus => {
                        result.value.copy(lb.value.toConst()) catch return error.OutOfMemory;
                        result.value.sub(&lb.value, &rb.value) catch return error.OutOfMemory;
                    },
                    .Multiply => {
                        result.value.copy(lb.value.toConst()) catch return error.OutOfMemory;
                        result.value.mul(&lb.value, &rb.value) catch return error.OutOfMemory;
                    },
                    .Divide => {
                        var quot = ast.BigIntValue.init(env.allocator) catch return error.OutOfMemory;
                        env.bigints.append(env.allocator, quot) catch {};
                        quot.value.divFloor(&result.value, &lb.value, &rb.value) catch return error.OutOfMemory;
                        return .{ .big_int = result };
                    },
                    .Modulo => {
                        var quot = ast.BigIntValue.init(env.allocator) catch return error.OutOfMemory;
                        env.bigints.append(env.allocator, quot) catch {};
                        quot.value.divFloor(&result.value, &lb.value, &rb.value) catch return error.OutOfMemory;
                        return .{ .big_int = result };
                    },
                    .LessThan => return .{ .boolean = lb.compare(rb) == .lt },
                    .LessThanOrEqual => {
                        const ord = lb.compare(rb);
                        return .{ .boolean = ord == .lt or ord == .eq };
                    },
                    .GreaterThan => return .{ .boolean = lb.compare(rb) == .gt },
                    .GreaterThanOrEqual => {
                        const ord = lb.compare(rb);
                        return .{ .boolean = ord == .gt or ord == .eq };
                    },
                    .Equal, .StrictEqual => return .{ .boolean = lb.compare(rb) == .eq },
                    .NotEqual, .StrictNotEqual => return .{ .boolean = lb.compare(rb) != .eq },
                    .BitAnd, .BitOr, .BitXor, .LeftShift, .RightShift, .UnsignedRightShift => return error.UnsupportedOperator,
                    else => return error.UnsupportedOperator,
                }
                return .{ .big_int = result };
            }

            if (b.operator == .Exponent) {
                if (left != .big_int and right != .big_int) {
                    // Number ** Number (integer literals are Numbers too).
                    return .{ .float = std.math.pow(f64, try valueToF64(left), try valueToF64(right)) };
                }
                // ** is only supported for BigInt ** non-negative integer (matches ES2020).
                const exp_int: i64 = switch (right) {
                    .integer => |i| if (i < 0) return error.OutOfMemory else i,
                    .big_int => |bi| bi.toI64() orelse return error.OutOfMemory,
                    else => return error.UnsupportedOperator,
                };
                const base = switch (left) {
                    .big_int => |bi| bi.value,
                    .integer => |i| blk: {
                        const tmp = ast.BigIntValue.fromString(env.allocator, "0") catch return error.OutOfMemory;
                        env.bigints.append(env.allocator, tmp) catch {};
                        tmp.value.set(i) catch return error.OutOfMemory;
                        break :blk tmp.value;
                    },
                    .float => |f| {
                        // Number ** Number — promote to f64.
                        const e: f64 = switch (right) {
                            .integer => |i| @floatFromInt(i),
                            .float => |ff| ff,
                            else => unreachable,
                        };
                        return .{ .float = std.math.pow(f64, f, e) };
                    },
                    else => return error.UnsupportedOperator,
                };
                const result = ast.BigIntValue.init(env.allocator) catch return error.OutOfMemory;
                env.bigints.append(env.allocator, result) catch {};
                result.value.set(1) catch return error.OutOfMemory;
                var i: i64 = 0;
                while (i < exp_int) : (i += 1) {
                    result.value.mul(&result.value, &base) catch return error.OutOfMemory;
                }
                return .{ .big_int = result };
            }

            if (left == .integer and right == .integer) {
                const left_int = left.integer;
                const right_int = right.integer;

                // Handle overflow for arithmetic ops — fall back to float
                if (b.operator == .Plus) {
                    const ov = @addWithOverflow(left_int, right_int);
                    if (ov[1] != 0) {
                        return .{ .float = @as(f64, @floatFromInt(left_int)) + @as(f64, @floatFromInt(right_int)) };
                    }
                    return .{ .integer = ov[0] };
                }
                if (b.operator == .Minus) {
                    const ov = @subWithOverflow(left_int, right_int);
                    if (ov[1] != 0) {
                        return .{ .float = @as(f64, @floatFromInt(left_int)) - @as(f64, @floatFromInt(right_int)) };
                    }
                    return .{ .integer = ov[0] };
                }
                if (b.operator == .Multiply) {
                    const ov = @mulWithOverflow(left_int, right_int);
                    if (ov[1] != 0) {
                        return .{ .float = @as(f64, @floatFromInt(left_int)) * @as(f64, @floatFromInt(right_int)) };
                    }
                    return .{ .integer = ov[0] };
                }

                return switch (b.operator) {
                    .Divide => .{ .float = @as(f64, @floatFromInt(left_int)) / @as(f64, @floatFromInt(right_int)) },
                    .Modulo => .{ .integer = @mod(left_int, right_int) },
                    .LessThan => .{ .boolean = left_int < right_int },
                    .LessThanOrEqual => .{ .boolean = left_int <= right_int },
                    .GreaterThan => .{ .boolean = left_int > right_int },
                    .GreaterThanOrEqual => .{ .boolean = left_int >= right_int },
                    .Equal => .{ .boolean = left_int == right_int },
                    .NotEqual => .{ .boolean = left_int != right_int },
                    .StrictEqual => .{ .boolean = left_int == right_int },
                    .StrictNotEqual => .{ .boolean = left_int != right_int },
                    .BitAnd => .{ .integer = left_int & right_int },
                    .BitOr => .{ .integer = left_int | right_int },
                    .BitXor => .{ .integer = left_int ^ right_int },
                    .LeftShift => .{ .integer = left_int << @intCast(right_int) },
                    .RightShift => .{ .integer = left_int >> @intCast(right_int) },
                    .UnsignedRightShift => .{
                        .integer = @as(i64, @as(u32, @bitCast(@as(i32, @truncate(left_int)))) >> @as(u5, @intCast(right_int & 0x1f))),
                    },
                    else => return error.UnsupportedOperator,
                };
            }

            const toNum = struct {
                fn convert(val: ast.Value, allocator: std.mem.Allocator) f64 {
                    return switch (val) {
                        .integer => |i| @floatFromInt(i),
                        .float => |f| f,
                        .void => std.math.nan(f64),
                        .null => 0.0,
                        .boolean => |bv| if (bv) 1.0 else 0.0,
                        .string => |s| coercion.stringToNumber(s),
                        .array => blk: {
                            const primitive = coercion.toPrimitiveString(allocator, val) orelse break :blk std.math.nan(f64);
                            defer allocator.free(primitive);
                            break :blk coercion.stringToNumber(primitive);
                        },
                        .js_object => coercion.dateTimestamp(val) orelse std.math.nan(f64),
                        else => std.math.nan(f64),
                    };
                }
            }.convert;
            const left_num = toNum(left, env.allocator);
            const right_num = toNum(right, env.allocator);

            // ES spec: any relational comparison with NaN returns false
            if (std.math.isNan(left_num) or std.math.isNan(right_num)) {
                switch (b.operator) {
                    .LessThan, .LessThanOrEqual, .GreaterThan, .GreaterThanOrEqual => {
                        return .{ .boolean = false };
                    },
                    else => {},
                }
            }

            return switch (b.operator) {
                .Plus => .{ .float = left_num + right_num },
                .Minus => .{ .float = left_num - right_num },
                .Multiply => .{ .float = left_num * right_num },
                .Divide => .{ .float = left_num / right_num },
                .Modulo => .{ .float = @mod(left_num, right_num) },
                .LessThan => .{ .boolean = left_num < right_num },
                .LessThanOrEqual => .{ .boolean = left_num <= right_num },
                .GreaterThan => .{ .boolean = left_num > right_num },
                .GreaterThanOrEqual => .{ .boolean = left_num >= right_num },
                .Equal => .{ .boolean = left_num == right_num },
                .NotEqual => .{ .boolean = left_num != right_num },
                .StrictEqual => .{ .boolean = left_num == right_num },
                .StrictNotEqual => .{ .boolean = left_num != right_num },
                .BitAnd => .{ .integer = toInt32(left_num) & toInt32(right_num) },
                .BitOr => .{ .integer = toInt32(left_num) | toInt32(right_num) },
                .BitXor => .{ .integer = toInt32(left_num) ^ toInt32(right_num) },
                .LeftShift => .{ .integer = toInt32(left_num) << @as(u5, @intCast(@as(u64, @bitCast(toInt32(right_num))) & 0x1f)) },
                .RightShift => .{ .integer = toInt32(left_num) >> @as(u5, @intCast(@as(u64, @bitCast(toInt32(right_num))) & 0x1f)) },
                .UnsignedRightShift => .{
                    .integer = @as(i64, toUint32(left_num) >> @as(u5, @intCast(@as(u64, @bitCast(toInt32(right_num))) & 0x1f))),
                },
                else => return error.UnsupportedOperator,
            };
        },
        .Assignment => |a| {
            const value = try evaluate(a.value, env);
            // Resolve the reference after the RHS (PutValue time): a
            // binding deleted by the RHS (or by an @@unscopables getter
            // during HasBinding itself) no longer routes to the with
            // object, matching SetMutableBinding stillExists semantics.
            const had_throw_ab = env.throw_hit;
            const with_base: ?*ast.ObjectValue = env.withBase(a.name);
            if (!had_throw_ab and env.throw_hit) return error.Thrown;
            const target_env: ?*Environment = if (with_base == null) env.findEnv(a.name) else null;
            switch (a.value.*) {
                .FunctionDeclaration, .ArrowFunction, .GeneratorDeclaration, .ClassExpression => try inferFunctionName(env, value, a.name),
                else => {},
            }
            if (with_base) |w| {
                const w_is_proxy = proxyMod.isProxy(.{ .js_object = w });
                if (!w_is_proxy and !w.properties.contains(a.name) and env.isStrict()) {
                    _ = throwError(env, "ReferenceError", .{ .string = "Assignment to undeclared variable" });
                    return error.Thrown;
                }
                // SetMutableBinding re-checks HasProperty before [[Set]].
                const had_throw_w = env.throw_hit;
                const still_exists = withHasHook(env, w, a.name);
                if (!had_throw_w and env.throw_hit) return error.Thrown;
                if (!still_exists and env.isStrict()) {
                    _ = throwError(env, "ReferenceError", .{ .string = "Assignment to undeclared variable" });
                    return error.Thrown;
                }
                const had_throw_w2 = env.throw_hit;
                if (!withSetHook(env, w, a.name, value)) {
                    if (!had_throw_w2 and env.throw_hit) return error.Thrown;
                }
            } else if (target_env) |te| {
                if (te.constants.contains(a.name) or te.lexical_names.contains(a.name)) {
                    try assignDestructureBinding(env, a.name, value);
                } else {
                    // PutValue uses the reference resolved before the RHS ran.
                    try te.set(a.name, value);
                    // Only mirror root bindings; a local `var` assignment
                    // must not overwrite a same-named global object property.
                    if (te == te.root()) te.setGlobalProperty(a.name, value);
                }
            } else {
                try assignDestructureBinding(env, a.name, value);
            }
            return value;
        },
        .UpdateExpression => |u| {
            // Resolve the current value from the operand
            var resolved_with: ?*ast.ObjectValue = null;
            const current = blk: {
                switch (u.operand.*) {
                    .Identifier => |ident| {
                        const had_throw = env.throw_hit;
                        const val = env.get(ident.name);
                        if (!had_throw and env.throw_hit) return error.Thrown;
                        resolved_with = env.last_with_obj;
                        const v = val orelse break :blk null;
                        break :blk v;
                    },
                    .MemberAccess => |m| {
                        const obj_val = try evaluate(m.object, env);
                        break :blk try ocMember(obj_val, m.property, env);
                    },
                    .ArrayIndex => |ai| {
                        const obj_val = try evaluate(ai.array, env);
                        const idx_val = try evaluate(ai.index, env);
                        if (proxyMod.isProxy(obj_val)) {
                            const key = try ocKeyString(idx_val, env);
                            break :blk try proxyGet(env, obj_val, key, obj_val);
                        }
                        if (obj_val == .array) {
                            const index = switch (idx_val) {
                                .integer => |i| if (i >= 0) @as(usize, @intCast(i)) else break :blk null,
                                else => break :blk null,
                            };
                            if (index < obj_val.array.elements.items.len) {
                                const val = obj_val.array.elements.items[index];
                                break :blk if (val == .hole) null else val;
                            }
                        }
                        break :blk null;
                    },
                    else => return error.InvalidAssignmentTarget,
                }
            } orelse return error.UndefinedVariable;

            const new_val = blk: {
                switch (current) {
                    .big_int => |bi| {
                        const result = ast.BigIntValue.init(env.allocator) catch return error.OutOfMemory;
                        env.bigints.append(env.allocator, result) catch {};
                        const delta = ast.BigIntValue.fromString(env.allocator, "1") catch return error.OutOfMemory;
                        env.bigints.append(env.allocator, delta) catch {};
                        if (u.operator == .Increment) {
                            result.value.add(&bi.value, &delta.value) catch return error.OutOfMemory;
                        } else {
                            result.value.sub(&bi.value, &delta.value) catch return error.OutOfMemory;
                        }
                        break :blk ast.Value{ .big_int = result };
                    },
                    .integer => |i| {
                        if (u.operator == .Increment) {
                            const ov = @addWithOverflow(i, 1);
                            if (ov[1] != 0) {
                                break :blk ast.Value{ .float = @as(f64, @floatFromInt(i)) + 1.0 };
                            }
                            break :blk ast.Value{ .integer = ov[0] };
                        } else {
                            const ov = @subWithOverflow(i, 1);
                            if (ov[1] != 0) {
                                break :blk ast.Value{ .float = @as(f64, @floatFromInt(i)) - 1.0 };
                            }
                            break :blk ast.Value{ .integer = ov[0] };
                        }
                    },
                    .float => |f| {
                        if (u.operator == .Increment) {
                            break :blk ast.Value{ .float = f + 1.0 };
                        } else {
                            break :blk ast.Value{ .float = f - 1.0 };
                        }
                    },
                    else => return error.InvalidAssignmentTarget,
                }
            };
            // Store the new value back
            switch (u.operand.*) {
                .Identifier => |ident| {
                    if (resolved_with) |w| {
                        try env.setResolvedWithBinding(w, ident.name, new_val);
                    } else {
                        try assignDestructureBinding(env, ident.name, new_val);
                    }
                },
                .MemberAccess => |m| {
                    const obj_val = try evaluate(m.object, env);
                    if (proxyMod.isProxy(obj_val)) {
                        try proxySet(env, obj_val, m.property, new_val, obj_val);
                    } else if (obj_val == .function or obj_val == .closure) {
                        const fn_node: *ast.Node = switch (obj_val) {
                            .function => @ptrCast(@alignCast(obj_val.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        if (std.mem.eql(u8, m.property, "prototype") and fn_node.* == .FunctionDeclaration and new_val == .js_object) {
                            try env.setFunctionPrototype(fn_node, new_val.js_object);
                        } else {
                            try env.setFunctionProperty(fn_node, m.property, new_val);
                        }
                    } else if (obj_val == .array) {
                        if (std.mem.eql(u8, m.property, "length")) {
                            try arraySetLength(env, obj_val.array, new_val);
                        } else {
                            if (obj_val.array.extras == null) {
                                const extras = try ast.ObjectValue.init(env.allocator);
                                obj_val.array.extras = extras;
                            }
                            try obj_val.array.extras.?.properties.put(m.property, new_val);
                        }
                    } else if (obj_val == .js_object) {
                        if (isPrivateName(m.property)) {
                            if (try assignAccessorProperty(env, obj_val.js_object, m.property, new_val)) {
                            } else {
                                try brandSet(env, obj_val.js_object, m.property, new_val);
                            }
                        } else {
                            try obj_val.js_object.properties.put(m.property, new_val);
                        }
                    }
                },
                .ArrayIndex => |ai| {
                    const obj_val = try evaluate(ai.array, env);
                    const idx_val = try evaluate(ai.index, env);
                    if (proxyMod.isProxy(obj_val)) {
                        const key = try ocKeyString(idx_val, env);
                        try proxySet(env, obj_val, key, new_val, obj_val);
                    } else if (obj_val == .array) {
                        const index = switch (idx_val) {
                            .integer => |i| if (i >= 0) @as(usize, @intCast(i)) else return error.InvalidAssignmentTarget,
                            else => return error.InvalidAssignmentTarget,
                        };
                        try obj_val.array.set(index, new_val);
                    }
                },
                else => return error.InvalidAssignmentTarget,
            }
            return if (u.prefix) new_val else current;
        },
        .AwaitExpression => |a| {
            const awaited = try evaluate(a.value, env);
            return try awaitValue(env, awaited);
        },
        .YieldExpression => |y| {
            if (y.is_star) {
                // yield* — delegate to another generator or iterable
                // On re-entry after a yield, cached delegate state may persist

                // First entry: evaluate the expression and set up delegation
                const yield_star_active = env.yield_star_gen != null or env.yield_star_array != null or env.yield_star_iterator != null or env.yield_star_string != null or env.yield_star_js_iterator != null;
                if (!yield_star_active) {
                    const iterable = if (y.value) |v| try evaluate(v, env) else @as(ast.Value, .{ .void = {} });
                    switch (iterable) {
                        .generator => |gen| {
                            env.yield_star_gen = gen;
                        },
                        .array => |arr| {
                            env.yield_star_array = arr;
                            env.yield_star_index = 0;
                        },
                        .string => |s| {
                            env.yield_star_string = s;
                            env.yield_star_index = 0;
                        },
                        .iterator => |it| {
                            env.yield_star_iterator = it;
                        },
                        .js_object => |obj| {
                            if (obj.properties.get("@@asyncIterator")) |iterator_fn| {
                                const iterator_val = try callFunctionValue(iterator_fn, &.{}, env, .{ .js_object = obj });
                                if (iterator_val == .js_object) {
                                    env.yield_star_js_iterator = iterator_val.js_object;
                                }
                            } else if (obj.properties.get("@@iterator")) |iterator_fn| {
                                const iterator_val = try callFunctionValue(iterator_fn, &.{}, env, .{ .js_object = obj });
                                if (iterator_val == .js_object) {
                                    env.yield_star_js_iterator = iterator_val.js_object;
                                }
                            }
                        },
                        else => {},
                    }
                }

                // Handle generator delegation (cached or fresh)
                if (env.yield_star_gen) |delegate| {
                    while (true) {
                        const next_raw = try evaluateGeneratorNext(delegate, env);
                        const next_val = if (env.is_async_generator) try awaitValue(env, next_raw) else next_raw;
                        if (next_val != .js_object) break;
                        const done_val = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                        const is_done = switch (done_val) {
                            .boolean => |b| b,
                            else => true,
                        };
                        const raw_val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                        const val = if (env.is_async_generator) try awaitValue(env, raw_val) else raw_val;
                        if (is_done) {
                            env.yield_star_gen = null;
                            return val;
                        }
                        env.yield_caught_by_loop = true;
                        env.yield_hit = true;
                        env.yield_value = val;
                        return val;
                    }
                    env.yield_star_gen = null;
                    return .{ .void = {} };
                }

                // Handle array delegation (cached across re-entries)
                if (env.yield_star_array) |delegate| {
                    const i = env.yield_star_index;
                    while (i < delegate.elements.items.len) {
                        const elem = delegate.elements.items[i];
                        env.yield_star_index = i + 1;
                        env.yield_caught_by_loop = true;
                        env.yield_hit = true;
                        env.yield_value = elem;
                        return elem;
                    }
                    env.yield_star_array = null;
                    env.yield_star_index = 0;
                    return .{ .void = {} };
                }

                // Handle string delegation
                if (env.yield_star_string) |delegate| {
                    const i = env.yield_star_index;
                    while (i < delegate.len) {
                        const cp_len = std.unicode.utf8ByteSequenceLength(delegate[i]) catch 1;
                        const char = delegate[i .. i + cp_len];
                        env.yield_star_index = i + cp_len;
                        env.yield_caught_by_loop = true;
                        env.yield_hit = true;
                        env.yield_value = .{ .string = char };
                        return .{ .string = char };
                    }
                    env.yield_star_string = null;
                    env.yield_star_index = 0;
                    return .{ .void = {} };
                }

                // Handle iterator delegation
                if (env.yield_star_iterator) |delegate| {
                    const next_val = delegate.next(env.allocator, &env.arrays, &env.objects);
                    if (next_val == .js_object) {
                        const done = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                        if (done != .boolean or !done.boolean) {
                            const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                            env.yield_caught_by_loop = true;
                            env.yield_hit = true;
                            env.yield_value = val;
                            return val;
                        }
                    }
                    env.yield_star_iterator = null;
                    return .{ .void = {} };
                }

                // Handle js_object iterator delegation (from @@iterator protocol)
                if (env.yield_star_js_iterator) |delegate| {
                    while (true) {
                        const next_fn = delegate.properties.get("next") orelse {
                            env.yield_star_js_iterator = null;
                            return .{ .void = {} };
                        };
                        const next_raw = try callFunctionValue(next_fn, &.{}, env, .{ .js_object = delegate });
                        const next_val = if (env.is_async_generator) try awaitValue(env, next_raw) else next_raw;
                        if (next_val != .js_object) {
                            env.yield_star_js_iterator = null;
                            return .{ .void = {} };
                        }
                        const done_val = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                        const is_done = switch (done_val) {
                            .boolean => |b| b,
                            else => true,
                        };
                        const raw_val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                        const val = if (env.is_async_generator) try awaitValue(env, raw_val) else raw_val;
                        if (is_done) {
                            env.yield_star_js_iterator = null;
                            return val;
                        }
                        env.yield_caught_by_loop = true;
                        env.yield_hit = true;
                        env.yield_value = val;
                        return val;
                    }
                    env.yield_star_js_iterator = null;
                    return .{ .void = {} };
                }

                return .{ .void = {} };
            } else {
                const gen_env = env.generatorEnv();
                if (y.in_pattern and gen_env.is_generator) {
                    const ordinal = gen_env.pattern_yield_ordinal;
                    gen_env.pattern_yield_ordinal += 1;
                    if (ordinal < gen_env.pattern_yield_sent_len) {
                        return gen_env.pattern_yield_sent[ordinal];
                    }
                    const raw_val: ast.Value = if (y.value) |v| try evaluate(v, env) else .{ .void = {} };
                    const val = if (env.is_async_generator) try awaitValue(env, raw_val) else raw_val;
                    gen_env.yield_value = val;
                    gen_env.pattern_yield_suspended = true;
                    return error.GeneratorSuspended;
                }
                const raw_val: ast.Value = if (y.value) |v| try evaluate(v, env) else .{ .void = {} };
                const val = if (env.is_async_generator) try awaitValue(env, raw_val) else raw_val;
                env.yield_hit = true;
                env.yield_value = val;
                return val;
            }
        },
        .ConstantDeclaration => |c| {
            // const always has a value at the AST level — the parser
            // rejects `for (const x;;)` so c.value.? is safe here.
            const val_expr = c.value.?;
            if (val_expr.* == .FunctionDeclaration or val_expr.* == .ArrowFunction or val_expr.* == .GeneratorDeclaration) {
                const value = try evaluate(val_expr, env);
                try inferFunctionName(env, value, c.name);
                try env.setFunction(c.name, val_expr);
                try env.setConstant(c.name, value);
                return value;
            } else {
                const value = try evaluate(val_expr, env);
                if (val_expr.* == .ClassExpression) try inferFunctionName(env, value, c.name);
                try env.setConstant(c.name, value);
                return value;
            }
        },
        .VariableDeclaration => |v| {
            if (v.value) |val_expr| {
                if (val_expr.* == .FunctionDeclaration or val_expr.* == .ArrowFunction or val_expr.* == .GeneratorDeclaration) {
                    const value = try evaluate(val_expr, env);
                    try inferFunctionName(env, value, v.name);
                    try env.setFunction(v.name, val_expr);
                    if (try assignVarWithWith(env, v.name, value)) return value;
                    try env.setVar(v.name, value);
                    return value;
                }
                const value = try evaluate(val_expr, env);
                if (val_expr.* == .ClassExpression) try inferFunctionName(env, value, v.name);
                if (try assignVarWithWith(env, v.name, value)) return value;
                try env.setVar(v.name, value);
                return value;
            }
            // No initializer — declared but undefined (`for (var i; ...)`)
            try env.setVar(v.name, .{ .void = {} });
            return .{ .void = {} };
        },
        .LetDeclaration => |v| {
            if (v.value) |val_expr| {
                if (val_expr.* == .FunctionDeclaration or val_expr.* == .ArrowFunction or val_expr.* == .GeneratorDeclaration) {
                    const value = try evaluate(val_expr, env);
                    try inferFunctionName(env, value, v.name);
                    try env.setFunction(v.name, val_expr);
                    try env.setLet(v.name, value);
                    return value;
                }
                const value = try evaluate(val_expr, env);
                if (val_expr.* == .ClassExpression) try inferFunctionName(env, value, v.name);
                try env.setLet(v.name, value);
                return value;
            }
            // No initializer — declared but undefined (`for (let x;;)`)
            try env.setLet(v.name, .{ .void = {} });
            return .{ .void = {} };
        },
        .BlockStatement => |b| {
            var has_block_scope = false;
            if (b.is_scope) {
                for (b.statements) |stmt| {
                    if (stmt.* == .LetDeclaration or stmt.* == .ConstantDeclaration or stmt.* == .UsingDeclaration) {
                        has_block_scope = true;
                        break;
                    }
                }
            }

            if (!has_block_scope) {
                var result: ast.Value = .{ .hole = {} };
                for (b.statements) |stmt| {
                    if (stmt.* == .ReturnStatement) {
                        const ret_stmt = stmt.ReturnStatement;
                        // A return nested in a block must abort the enclosing
                        // function, not just this block.
                        env.return_hit = true;
                        if (ret_stmt.value) |val| {
                            if (try tryPrepareTailCall(val, env)) return .{ .void = {} };
                            return try evaluate(val, env);
                        } else {
                            return .{ .void = {} };
                        }
                    }
                    const stmt_result = try evaluate(stmt, env);
                    if (stmt_result != .hole) result = stmt_result;
                    if (env.return_hit or env.break_hit or env.continue_hit or env.throw_hit) break;
                }
                return result;
            }

            // Heap block scope only when the block creates closures:
            // they adopt this env via captureEnv() so `let` mutations
            // stay shared both ways. Plain blocks keep the cheap stack
            // env (heap env teardown per block execution is ~30x slower
            // in tight call loops under the safety allocator).
            var block_env_buf: Environment = undefined;
            var heap_block_env: ?*Environment = null;
            const block_env: *Environment = if (ast.containsClosure(node)) blk: {
                const he = try Environment.initBlockHeap(env.allocator, env);
                heap_block_env = he;
                break :blk he;
            } else blk: {
                block_env_buf = try Environment.initBlock(env.allocator, env);
                break :blk &block_env_buf;
            };
            defer {
                if (heap_block_env) |he| {
                    if (!he.captured) {
                        he.deinit();
                        env.allocator.destroy(he);
                    }
                } else {
                    block_env_buf.deinit();
                }
            }
            predeclareLexicals(block_env, b.statements);

            var result: ast.Value = .{ .hole = {} };
            var block_err: ?anyerror = null;
            stmt_loop: for (b.statements) |stmt| {
                if (stmt.* == .ReturnStatement) {
                    const ret_stmt = stmt.ReturnStatement;
                    block_env.return_hit = true;
                    env.return_hit = true;
                    if (ret_stmt.value) |val| {
                        if (block_env.disposables.items.len == 0 and (try tryPrepareTailCall(val, block_env))) return .{ .void = {} };
                        result = evaluate(val, block_env) catch |err| {
                            block_err = err;
                            break :stmt_loop;
                        };
                    } else {
                        result = .{ .void = {} };
                    }
                    break;
                }

                const stmt_result = evaluate(stmt, block_env) catch |err| {
                    block_err = err;
                    break :stmt_loop;
                };
                if (stmt_result != .hole) result = stmt_result;
                if (block_env.return_hit or block_env.break_hit or block_env.continue_hit or block_env.throw_hit) break;
            }
            propagateAbruptFlags(block_env, env);
            if (block_err) |err| {
                // Dispose with errors suppressed; the primary error wins.
                disposeEnvDisposables(block_env, true);
                if (block_env.throw_hit) {
                    env.throw_hit = true;
                    env.throw_value = block_env.throw_value;
                }
                return err;
            }
            disposeEnvDisposables(block_env, false);
            if (block_env.throw_hit) {
                env.throw_hit = true;
                env.throw_value = block_env.throw_value;
                env.return_hit = false;
                env.break_hit = false;
                env.continue_hit = false;
                return error.Thrown;
            }
            return result;
        },
        .ForLoop => |f| {
            var pre_limit: ?f64 = null;
            if (f.condition) |cond| {
                if (cond.* == .BinaryExpression) {
                    const be = cond.BinaryExpression;
                    if (be.operator == .LessThan and be.left.* == .Identifier) {
                        pre_limit = switch (be.right.*) {
                            .FloatLiteral => |v| v.value,
                            .IntegerLiteral => |v| @floatFromInt(v.value),
                            else => null,
                        };
                        if (pre_limit == null) {
                            const val = evaluate(be.right, env) catch null;
                            if (val) |v| {
                                pre_limit = switch (v) {
                                    .float => |fval| fval,
                                    .integer => |ival| @floatFromInt(ival),
                                    else => null,
                                };
                            }
                        }
                    }
                }
            }
            const is_let_init = if (f.init) |init| blk: {
                if (init.* == .LetDeclaration) break :blk true;
                if (init.* == .BlockStatement) {
                    for (init.BlockStatement.statements) |s| {
                        if (s.* == .LetDeclaration or s.* == .ConstantDeclaration) break :blk true;
                    }
                }
                break :blk false;
            } else false;
            // A for-let loop whose body creates a closure needs a fresh
            // binding per iteration so each closure sees its own copy.
            const per_iter = is_let_init and (ast.containsClosure(f.body) or env.is_generator);
            if (!per_iter) {
                debugPrint("[OPTIMIZATION] Trying optimizeSimpleForLoop, pre_limit={?}\n", .{pre_limit});
                if (try optimizations.optimizeSimpleForLoop(f, env, pre_limit)) |result| {
                    debugPrint("[OPTIMIZATION] SUCCESS!\n", .{});
                    return result;
                }
                debugPrint("[OPTIMIZATION] FAILED - falling through\n", .{});
            }

            var scope_names = std.ArrayList([]const u8).initCapacity(env.allocator, 0) catch {
                return error.OutOfMemory;
            };
            defer scope_names.deinit(env.allocator);
            if (per_iter) {
                if (f.init) |init| {
                    switch (init.*) {
                        .LetDeclaration => |v| try scope_names.append(env.allocator, v.name),
                        .ConstantDeclaration => |v| try scope_names.append(env.allocator, v.name),
                        .BlockStatement => |b| {
                            for (b.statements) |st| {
                                switch (st.*) {
                                    .LetDeclaration => |v| try scope_names.append(env.allocator, v.name),
                                    .ConstantDeclaration => |v| try scope_names.append(env.allocator, v.name),
                                    else => {},
                                }
                            }
                        },
                        else => {},
                    }
                }
            }

            var loop_env_ptr: ?*Environment = null;
            var eval_env: *Environment = undefined;
            if (per_iter) {
                if (env.for_yield_iter_env) |saved| {
                    eval_env = @ptrCast(@alignCast(saved));
                } else {
                    eval_env = try Environment.initIterHeap(env.allocator, env);
                }
            } else if (is_let_init) {
                const le = try Environment.initBlockHeap(env.allocator, env);
                loop_env_ptr = le;
                eval_env = le;
            } else {
                eval_env = env;
            }
            defer if (loop_env_ptr) |le| if (!le.captured) {
                le.deinit();
                env.allocator.destroy(le);
            };

            var result: ast.Value = .{ .hole = {} };
            var loop_yielded = false;

            // Run init on first entry; skip on generator yield re-entry
            if (f.init) |init| {
                if (env.for_yield_node != @as(?*const anyopaque, @ptrCast(node))) {
                    // Unroll BlockStatement inits directly into eval_env so let/const
                    // declarations are visible to the condition/body/increment.
                    if (init.* == .BlockStatement) {
                        for (init.BlockStatement.statements) |s| {
                            _ = try evaluate(s, eval_env);
                        }
                    } else {
                        _ = try evaluate(init, eval_env);
                    }
                }
            }

            const loop_var_name: ?[]const u8 = if (f.condition) |cond|
                if (cond.* == .BinaryExpression)
                    if (cond.BinaryExpression.left.* == .Identifier)
                        cond.BinaryExpression.left.Identifier.name
                    else
                        null
                else
                    null
            else
                null;

            const my_label = env.pending_loop_label;
            env.pending_loop_label = null;
            while (true) {
                if (pre_limit != null and loop_var_name != null) {
                    const current_val = eval_env.get(loop_var_name.?) orelse break;
                    const current_f: f64 = switch (current_val) {
                        .float => |v| v,
                        .integer => |v| @floatFromInt(v),
                        else => break,
                    };
                    if (current_f >= pre_limit.?) break;
                } else if (f.condition) |cond| {
                    const cond_val = try evaluate(cond, eval_env);
                    const is_false = switch (cond_val) {
                        .boolean => |bv| !bv,
                        .float => |fv| fv == 0.0,
                        .integer => |iv| iv == 0,
                        else => false,
                    };
                    if (is_false) break;
                }

                result = try evaluate(f.body, eval_env);
                if (eval_env.throw_hit) return result;
                if (eval_env.yield_hit) {
                    const yielded_value = eval_env.yield_value;
                    // Track which for-loop node yielded so init is skipped on re-entry
                    env.for_yield_node = @ptrCast(node);
                    loop_yielded = true;
                    // If yield came from an active yield*, don't advance the loop variable.
                    // yield* spans multiple generator.next() calls — the loop should not
                    // advance until yield* completes and the body finishes normally.
                    if (eval_env.yield_star_gen == null and eval_env.yield_star_array == null) {
                        if (per_iter) {
                            const next_scope = try Environment.initIterHeap(env.allocator, env);
                            for (scope_names.items) |n| {
                                if (eval_env.get(n)) |v| next_scope.setVar(n, v) catch {};
                            }
                            eval_env = next_scope;
                        }
                        if (f.increment) |inc| {
                            _ = try evaluate(inc, eval_env);
                        }
                    }
                    // Persist the scope AFTER advancing the loop variable so the
                    // next next() re-enters with the incremented value.
                    env.for_yield_iter_env = @ptrCast(eval_env);
                    eval_env.yield_caught_by_loop = true;
                    result = yielded_value;
                    if (eval_env != env) {
                        env.yield_hit = true;
                        env.yield_value = yielded_value;
                        env.yield_caught_by_loop = true;
                    }
                    eval_env.yield_hit = false; // Consume so outer loops don't also catch it
                    break;
                }
                if (eval_env.return_hit) break;
                if (eval_env.break_hit) {
                    const matches = (eval_env.break_label == null) or
                        labelSetContains(my_label, eval_env.break_label.?);
                    if (matches) {
                        eval_env.break_hit = false;
                        eval_env.break_label = null;
                    }
                    break;
                }
                if (eval_env.continue_hit) {
                    const matches = (eval_env.continue_label == null) or
                        labelSetContains(my_label, eval_env.continue_label.?);
                    if (matches) {
                        eval_env.continue_hit = false;
                        eval_env.continue_label = null;
                        if (per_iter) {
                            const next_scope = try Environment.initIterHeap(env.allocator, env);
                            for (scope_names.items) |n| {
                                if (eval_env.get(n)) |v| next_scope.setVar(n, v) catch {};
                            }
                            eval_env = next_scope;
                        }
                        if (f.increment) |inc| {
                            _ = try evaluate(inc, eval_env);
                        }
                        continue;
                    }
                    break;
                }
                if (per_iter) {
                    const next_scope = try Environment.initIterHeap(env.allocator, env);
                    for (scope_names.items) |n| {
                        if (eval_env.get(n)) |v| next_scope.setVar(n, v) catch {};
                    }
                    eval_env = next_scope;
                }
                if (f.increment) |inc| {
                    _ = try evaluate(inc, eval_env);
                }
            }

            // For-loop completed without yielding — clear for_yield_node
            if (!loop_yielded and env.for_yield_node == @as(?*const anyopaque, @ptrCast(node))) {
                env.for_yield_node = null;
                env.for_yield_iter_env = null;
            }
            return result;
        },
        .ForOfLoop => |f| {
            var result: ast.Value = .{ .hole = {} };
            const fo_my_label = env.pending_loop_label;
            env.pending_loop_label = null;

            // `for await` eagerly awaits the iterable into an array, then reuses
            // the cache-friendly array loop below. This keeps yield/break/continue
            // re-entry working inside async generators.
            if (f.is_await and env.for_of_array == null and env.for_of_gen == null) {
                const awaited_iterable = try evaluate(f.iterable, env);
                env.for_of_array = try collectForAwaitValues(env, awaited_iterable);
                env.for_of_array_index = 0;
            }

            // On re-entry after yield, check for cached iteration state first
            // (these fields persist in the generator's environment)
            if (env.for_of_gen) |cached_gen| {
                var block_env_ptr: ?*Environment = null;
                const loop_env: *Environment = if (f.kind == .Let or f.kind == .Const) blk: {
                    const be = try Environment.initBlockHeap(env.allocator, env);
                    block_env_ptr = be;
                    break :blk be;
                } else env;
                defer if (block_env_ptr) |be| {
                if (be.throw_hit and !env.throw_hit) {
                    env.throw_hit = true;
                    env.throw_value = be.throw_value;
                }
                if (!be.captured) {
                    be.deinit();
                    env.allocator.destroy(be);
                }
            };

                // If yield_star is active from a previous body evaluation,
                // DON'T advance the cached generator — let yield* continue delegating.
                if (env.yield_star_gen == null and env.yield_star_array == null and env.yield_star_iterator == null and env.yield_star_string == null) {
                    const next_val = try evaluateGeneratorNext(cached_gen, env);
                    if (next_val != .js_object) {
                        env.for_of_gen = null;
                        return result;
                    }
                    const done_val = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                    const is_done = switch (done_val) {
                        .boolean => |b| b,
                        else => true,
                    };
                    if (is_done) {
                        env.for_of_gen = null;
                        return result;
                    }
                    const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                    try setLoopVar(loop_env, f.kind, f.variable, val);
                }
                result = try evaluate(f.body, loop_env);
                if (loop_env.throw_hit) return result;
                if (loop_env.yield_hit) {
                    // Propagate yield_star state from loop_env to outer env
                    if (loop_env.yield_star_gen != null) env.yield_star_gen = loop_env.yield_star_gen;
                    if (loop_env.yield_star_array != null) {
                        env.yield_star_array = loop_env.yield_star_array;
                        env.yield_star_index = loop_env.yield_star_index;
                    }
                    env.yield_hit = true;
                    env.yield_value = loop_env.yield_value;
                    env.yield_caught_by_loop = true;
                    result = loop_env.yield_value;
                    loop_env.yield_hit = false;
                }
                if (loop_env.break_hit) {
                    if (loop_env.throw_hit) return result;
                    consumeBreak(loop_env, fo_my_label);
                    env.for_of_gen = null;
                    return result;
                }
                if (loop_env.continue_hit) {
                    if (consumeContinue(loop_env, fo_my_label)) {
                        return result;
                    }
                    // Labeled continue for outer loop — propagate
                    return result;
                }
                return result;
            }

            if (env.for_of_array) |cached_arr| {
                var block_env_ptr: ?*Environment = null;
                const loop_env: *Environment = if (f.kind == .Let or f.kind == .Const) blk: {
                    const be = try Environment.initBlockHeap(env.allocator, env);
                    block_env_ptr = be;
                    break :blk be;
                } else env;
                defer if (block_env_ptr) |be| {
                if (be.throw_hit and !env.throw_hit) {
                    env.throw_hit = true;
                    env.throw_value = be.throw_value;
                }
                if (!be.captured) {
                    be.deinit();
                    env.allocator.destroy(be);
                }
            };

                var i = env.for_of_array_index;
                while (i < cached_arr.elements.items.len) {
                    // If yield_star is still active from a previous body evaluation,
                    // DON'T set the loop variable — keep the old value so yield*
                    // continues delegating from the SAME element.
                    const yield_star_active = env.yield_star_gen != null or env.yield_star_array != null;
                    if (!yield_star_active) {
                        const val = cached_arr.elements.items[i];
                        try setLoopVar(loop_env, f.kind, f.variable, val);
                    }
                    // Restore yield_star state to loop_env before body evaluation
                    // (loop_env is freshly created, so yield_star_* starts null)
                    if (env.yield_star_gen != null) loop_env.yield_star_gen = env.yield_star_gen;
                    if (env.yield_star_array != null) {
                        loop_env.yield_star_array = env.yield_star_array;
                        loop_env.yield_star_index = env.yield_star_index;
                    }
                    result = try evaluate(f.body, loop_env);
                    if (loop_env.throw_hit) return result;
                    if (loop_env.yield_hit) {
                        // Propagate yield_star state from loop_env back to outer env
                        if (loop_env.yield_star_gen != null) env.yield_star_gen = loop_env.yield_star_gen;
                        if (loop_env.yield_star_array != null) {
                            env.yield_star_array = loop_env.yield_star_array;
                            env.yield_star_index = loop_env.yield_star_index;
                        } else if (env.yield_star_array != null) {
                            // yield* exhausted: clear stale state on env
                            env.yield_star_array = null;
                            env.yield_star_index = 0;
                        }
                        env.yield_hit = true;
                        env.yield_value = loop_env.yield_value;
                        env.yield_caught_by_loop = true;
                        result = loop_env.yield_value;
                        loop_env.yield_hit = false;
                        // Always persist current array position for re-entry
                        // If yield* is still active, keep position (don't advance).
                        // Otherwise advance to next element.
                        const still_active = env.yield_star_gen != null or env.yield_star_array != null;
                        if (still_active) {
                            env.for_of_array_index = i;
                        } else {
                            env.for_of_array_index = i + 1;
                        }
                        return result;
                    }
                    // Body completed without yield — clear yield_star state on env
                    // (yield* was exhausted or wasn't used)
                    env.yield_star_array = loop_env.yield_star_array;
                    env.yield_star_gen = loop_env.yield_star_gen;
                    if (loop_env.return_hit) break;
                    if (loop_env.break_hit) {
                        if (loop_env.throw_hit) return result;
                        consumeBreak(loop_env, fo_my_label);
                        env.for_of_array = null;
                        return result;
                    }
                    if (loop_env.continue_hit) {
                        if (consumeContinue(loop_env, fo_my_label)) {
                            i += 1;
                            env.for_of_array_index = i;
                            continue;
                        }
                        break;
                    }
                    i += 1;
                    // Persist current position across re-entries
                    env.for_of_array_index = i;
                }
                // Array exhausted
                env.for_of_array = null;
                return result;
            }

            // First entry: evaluate iterable and start fresh
            const iterable = try evaluate(f.iterable, env);

            var block_env_ptr: ?*Environment = null;
            const loop_env: *Environment = if (f.kind == .Let or f.kind == .Const) blk: {
                const be = try Environment.initBlockHeap(env.allocator, env);
                block_env_ptr = be;
                break :blk be;
            } else env;
            defer if (block_env_ptr) |be| {
                if (be.throw_hit and !env.throw_hit) {
                    env.throw_hit = true;
                    env.throw_value = be.throw_value;
                }
                if (!be.captured) {
                    be.deinit();
                    env.allocator.destroy(be);
                }
            };

            if (typedArrayMod.isTypedArray(iterable)) {
                const tlen = typedArrayMod.getLength(iterable);
                var ti: usize = 0;
                while (ti < tlen) {
                    const tval = typedArrayMod.getElement(iterable, ti, env);
                    try setLoopVar(loop_env, f.kind, f.variable, tval);
                    result = try evaluate(f.body, loop_env);
                    if (loop_env.throw_hit) return result;
                    if (loop_env.yield_hit) {
                        env.yield_hit = true;
                        env.yield_value = loop_env.yield_value;
                        env.yield_caught_by_loop = true;
                        result = loop_env.yield_value;
                        loop_env.yield_hit = false;
                        break;
                    }
                    if (loop_env.return_hit) break;
                    if (loop_env.break_hit) {
                        if (loop_env.throw_hit) return result;
                        consumeBreak(loop_env, fo_my_label);
                        break;
                    }
                    if (loop_env.continue_hit) {
                        if (consumeContinue(loop_env, fo_my_label)) {
                            ti += 1;
                            continue;
                        }
                        break;
                    }
                    ti += 1;
                }
                return result;
            }

            switch (iterable) {
                .array => |arr| {
                    var i: usize = 0;
                    while (i < arr.elements.items.len) {
                        const val = arr.elements.items[i];
                        try setLoopVar(loop_env, f.kind, f.variable, val);
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.yield_hit) {
                            // Propagate yield_star state from loop_env to outer env
                            if (loop_env.yield_star_gen != null) env.yield_star_gen = loop_env.yield_star_gen;
                            if (loop_env.yield_star_array != null) {
                                env.yield_star_array = loop_env.yield_star_array;
                                env.yield_star_index = loop_env.yield_star_index;
                            } else if (env.yield_star_array != null) {
                                // yield* exhausted: clear stale state on env
                                env.yield_star_array = null;
                                env.yield_star_index = 0;
                            }
                            env.yield_hit = true;
                            env.yield_value = loop_env.yield_value;
                            env.yield_caught_by_loop = true;
                            result = loop_env.yield_value;
                            loop_env.yield_hit = false;
                            env.for_of_array = arr;
                            // Always persist current array position for re-entry
                            const still_active = env.yield_star_gen != null or env.yield_star_array != null;
                            if (still_active) {
                                env.for_of_array_index = i;
                            } else {
                                env.for_of_array_index = i + 1;
                            }
                            break;
                        }
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fo_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fo_my_label)) {
                                i += 1;
                                continue;
                            }
                            break;
                        }
                        // Clear stale yield_star state after body completes without yield
                        env.yield_star_array = loop_env.yield_star_array;
                        env.yield_star_gen = loop_env.yield_star_gen;
                        i += 1;
                    }
                },
                .string => |s| {
                    var i: usize = 0;
                    while (i < s.len) {
                        const cp_len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
                        const char = s[i .. i + cp_len];
                        try setLoopVar(loop_env, f.kind, f.variable, .{ .string = char });
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.yield_hit) {
                            // Propagate yield_star state from loop_env to outer env
                            if (loop_env.yield_star_gen != null) env.yield_star_gen = loop_env.yield_star_gen;
                            if (loop_env.yield_star_array != null) {
                                env.yield_star_array = loop_env.yield_star_array;
                                env.yield_star_index = loop_env.yield_star_index;
                            } else if (env.yield_star_array != null) {
                                // yield* exhausted: clear stale state on env
                                env.yield_star_array = null;
                                env.yield_star_index = 0;
                            }
                            env.yield_hit = true;
                            env.yield_value = loop_env.yield_value;
                            env.yield_caught_by_loop = true;
                            result = loop_env.yield_value;
                            loop_env.yield_hit = false;
                            break;
                        }
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fo_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fo_my_label)) {
                                i += cp_len;
                                continue;
                            }
                            break;
                        }
                        i += cp_len;
                    }
                },
                .js_object => |obj| {
                    if (obj.properties.get("@@iterator")) |iter_fn| {
                        const it = try callFunctionValue(iter_fn, &[_]ast.Value{}, env, .{ .js_object = obj });
                        if (it == .js_object) {
                            const iterator_obj = it.js_object;
                            while (true) {
                                const next_fn = iterator_obj.properties.get("next") orelse break;
                                const next_res = try callFunctionValue(next_fn, &[_]ast.Value{}, env, .{ .js_object = iterator_obj });
                                if (next_res != .js_object) break;
                                const done_val = next_res.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                                const is_done = switch (done_val) {
                                    .boolean => |b| b,
                                    else => true,
                                };
                                if (is_done) break;
                                const val = next_res.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                                try setLoopVar(loop_env, f.kind, f.variable, val);
                                result = evaluate(f.body, loop_env) catch |err| {
                                    // Abrupt completion: IteratorClose, then rethrow.
                                    if (iterator_obj.properties.get("return")) |ret_fn| {
                                        _ = callFunctionValue(ret_fn, &[_]ast.Value{}, env, .{ .js_object = iterator_obj }) catch {};
                                        env.throw_hit = false;
                                        env.throw_value = .{ .void = {} };
                                    }
                                    return err;
                                };
                                if (loop_env.throw_hit) {
                                    if (iterator_obj.properties.get("return")) |ret_fn| {
                                        const saved_throw = loop_env.throw_value;
                                        _ = callFunctionValue(ret_fn, &[_]ast.Value{}, env, .{ .js_object = iterator_obj }) catch {};
                                        loop_env.throw_hit = true;
                                        loop_env.throw_value = saved_throw;
                                    }
                                }
                                if (loop_env.yield_hit) {
                                    if (loop_env.yield_star_gen != null) env.yield_star_gen = loop_env.yield_star_gen;
                                    if (loop_env.yield_star_array != null) {
                                        env.yield_star_array = loop_env.yield_star_array;
                                        env.yield_star_index = loop_env.yield_star_index;
                                    }
                                    env.yield_hit = true;
                                    env.yield_value = loop_env.yield_value;
                                    env.yield_caught_by_loop = true;
                                    result = loop_env.yield_value;
                                    loop_env.yield_hit = false;
                                    break;
                                }
                                if (loop_env.return_hit) {
                                    if (iterator_obj.properties.get("return")) |ret_fn| {
                                        _ = try callFunctionValue(ret_fn, &[_]ast.Value{}, env, .{ .js_object = iterator_obj });
                                    }
                                    break;
                                }
                                if (loop_env.break_hit) {
                                    if (loop_env.throw_hit) return result;
                                    consumeBreak(loop_env, fo_my_label);
                                    if (iterator_obj.properties.get("return")) |ret_fn| {
                                        _ = try callFunctionValue(ret_fn, &[_]ast.Value{}, env, .{ .js_object = iterator_obj });
                                    }
                                    break;
                                }
                                if (loop_env.continue_hit) {
                                    if (consumeContinue(loop_env, fo_my_label)) continue;
                                    break;
                                }
                            }
                        }
                        return result;
                    }
                    const type_tag = obj.slotGet("@@type");
                    var handled = false;
                    if (type_tag != null and type_tag.? == .string) {
                        if (std.mem.eql(u8, type_tag.?.string, "Set")) {
                            handled = true;
                            if (obj.slotGet("@@setValues")) |vals| {
                                if (vals == .array) {
                                    for (vals.array.elements.items) |val| {
                                        try setLoopVar(loop_env, f.kind, f.variable, val);
                                        result = try evaluate(f.body, loop_env);
                                        if (loop_env.throw_hit) return result;
                                        if (loop_env.yield_hit) {
                                            env.yield_hit = true;
                                            env.yield_value = loop_env.yield_value;
                                            env.yield_caught_by_loop = true;
                                            result = loop_env.yield_value;
                                            loop_env.yield_hit = false;
                                            break;
                                        }
                                        if (loop_env.return_hit) break;
                                        if (loop_env.break_hit) {
                                            if (loop_env.throw_hit) return result;
                                            consumeBreak(loop_env, fo_my_label);
                                            break;
                                        }
                                        if (loop_env.continue_hit) {
                                            if (consumeContinue(loop_env, fo_my_label)) {
                                                continue;
                                            }
                                            break;
                                        }
                                    }
                                }
                            }
                        } else if (std.mem.eql(u8, type_tag.?.string, "Map")) {
                            handled = true;
                            if (obj.slotGet("@@mapEntries")) |ents| {
                                if (ents == .array) {
                                    for (ents.array.elements.items) |entry| {
                                        try setLoopVar(loop_env, f.kind, f.variable, entry);
                                        result = try evaluate(f.body, loop_env);
                                        if (loop_env.throw_hit) return result;
                                        if (loop_env.yield_hit) {
                                            env.yield_hit = true;
                                            env.yield_value = loop_env.yield_value;
                                            env.yield_caught_by_loop = true;
                                            result = loop_env.yield_value;
                                            loop_env.yield_hit = false;
                                            break;
                                        }
                                        if (loop_env.return_hit) break;
                                        if (loop_env.break_hit) {
                                            if (loop_env.throw_hit) return result;
                                            consumeBreak(loop_env, fo_my_label);
                                            break;
                                        }
                                        if (loop_env.continue_hit) {
                                            if (consumeContinue(loop_env, fo_my_label)) {
                                                continue;
                                            }
                                            break;
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (!handled) return error.TypeError;
                },
                .generator => |gen| {
                    // Cache the generator for re-entry
                    env.for_of_gen = gen;
                    while (true) {
                        const next_val = try evaluateGeneratorNext(gen, env);
                        if (next_val != .js_object) {
                            env.for_of_gen = null;
                            break;
                        }
                        const done_val = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                        const is_done = switch (done_val) {
                            .boolean => |b| b,
                            else => true,
                        };
                        if (is_done) {
                            env.for_of_gen = null;
                            break;
                        }
                        const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                        try setLoopVar(loop_env, f.kind, f.variable, val);
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.yield_hit) {
                            // Propagate yield_star state from loop_env to outer env
                            if (loop_env.yield_star_gen != null) env.yield_star_gen = loop_env.yield_star_gen;
                            if (loop_env.yield_star_array != null) {
                                env.yield_star_array = loop_env.yield_star_array;
                                env.yield_star_index = loop_env.yield_star_index;
                            }
                            env.yield_hit = true;
                            env.yield_value = loop_env.yield_value;
                            env.yield_caught_by_loop = true;
                            result = loop_env.yield_value;
                            loop_env.yield_hit = false;
                            break;
                        }
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fo_my_label);
                            env.for_of_gen = null;
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fo_my_label)) {
                                continue;
                            }
                            break;
                        }
                    }
                },
                .iterator => |iter| {
                    while (true) {
                        const next_val = iter.next(env.allocator, &env.arrays, &env.objects);
                        if (next_val != .js_object) break;
                        const done_val = next_val.js_object.properties.get("done") orelse @as(ast.Value, .{ .boolean = true });
                        const is_done = switch (done_val) {
                            .boolean => |b| b,
                            else => true,
                        };
                        if (is_done) break;
                        const val = next_val.js_object.properties.get("value") orelse @as(ast.Value, .{ .void = {} });
                        try setLoopVar(loop_env, f.kind, f.variable, val);
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.yield_hit) {
                            if (loop_env.yield_star_gen != null) env.yield_star_gen = loop_env.yield_star_gen;
                            if (loop_env.yield_star_array != null) {
                                env.yield_star_array = loop_env.yield_star_array;
                                env.yield_star_index = loop_env.yield_star_index;
                            }
                            env.yield_hit = true;
                            env.yield_value = loop_env.yield_value;
                            env.yield_caught_by_loop = true;
                            result = loop_env.yield_value;
                            loop_env.yield_hit = false;
                            break;
                        }
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fo_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fo_my_label)) {
                                continue;
                            }
                            break;
                        }
                    }
                },
                else => {
                    return error.TypeError;
                },
            }

            return result;
        },
        .ForInLoop => |f| {
            var result: ast.Value = .{ .hole = {} };
            const fi_my_label = env.pending_loop_label;
            env.pending_loop_label = null;
            const object_val = try evaluate(f.object, env);

            var block_env_ptr: ?*Environment = null;
            const loop_env: *Environment = if (f.kind == .Let or f.kind == .Const) blk: {
                const be = try Environment.initBlockHeap(env.allocator, env);
                block_env_ptr = be;
                break :blk be;
            } else env;
            defer if (block_env_ptr) |be| {
                if (be.throw_hit and !env.throw_hit) {
                    env.throw_hit = true;
                    env.throw_value = be.throw_value;
                }
                if (!be.captured) {
                    be.deinit();
                    env.allocator.destroy(be);
                }
            };

            switch (object_val) {
                .js_object => |obj| {
                    // ES [[OwnPropertyKeys]] order: integer keys ascending, then
                    // string keys in insertion order (@@ internals skipped).
                    const ordered = obj.getForInKeys(env.allocator, &env.arrays) catch return error.OutOfMemory;
                    for (ordered.elements.items) |key_value| {
                        const key = key_value.string;
                        try setLoopVar(loop_env, f.kind, f.variable, .{ .string = key });
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fi_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fi_my_label)) {
                                continue;
                            }
                            break;
                        }
                    }
                },
                .array => |arr| {
                    // Present indices plus enumerable extras properties
                    // (e.g. exec results expose index/input/groups/indices).
                    const ordered = arr.collectForInKeys(env.allocator, &env.arrays, &env.owned_strings) catch return error.OutOfMemory;
                    for (ordered.elements.items) |key_value| {
                        const key = key_value.string;
                        try setLoopVar(loop_env, f.kind, f.variable, .{ .string = key });
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fi_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fi_my_label)) {
                                continue;
                            }
                            break;
                        }
                    }
                },
                .string => |s| {
                    var i: usize = 0;
                    while (i < s.len) {
                        var buf: [32]u8 = undefined;
                        const key_slice = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break;
                        const key = try env.allocator.dupe(u8, key_slice);
                        env.owned_strings.append(env.allocator, key) catch {};
                        try setLoopVar(loop_env, f.kind, f.variable, .{ .string = key });
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fi_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fi_my_label)) {
                                i += 1;
                                continue;
                            }
                            break;
                        }
                        i += 1;
                    }
                },
                .integer => |n| {
                    var repr: [32]u8 = undefined;
                    const str = std.fmt.bufPrint(&repr, "{d}", .{n}) catch "";
                    var i: usize = 0;
                    while (i < str.len) {
                        var buf: [4]u8 = undefined;
                        const key_slice = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break;
                        const key = try env.allocator.dupe(u8, key_slice);
                        env.owned_strings.append(env.allocator, key) catch {};
                        try setLoopVar(loop_env, f.kind, f.variable, .{ .string = key });
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fi_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fi_my_label)) {
                                i += 1;
                                continue;
                            }
                            break;
                        }
                        i += 1;
                    }
                },
                .float => |n| {
                    var repr: [64]u8 = undefined;
                    const str = std.fmt.bufPrint(&repr, "{d}", .{n}) catch "";
                    var i: usize = 0;
                    while (i < str.len) {
                        var buf: [4]u8 = undefined;
                        const key_slice = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break;
                        const key = try env.allocator.dupe(u8, key_slice);
                        env.owned_strings.append(env.allocator, key) catch {};
                        try setLoopVar(loop_env, f.kind, f.variable, .{ .string = key });
                        result = try evaluate(f.body, loop_env);
                        if (loop_env.throw_hit) return result;
                        if (loop_env.return_hit) break;
                        if (loop_env.break_hit) {
                            if (loop_env.throw_hit) return result;
                            consumeBreak(loop_env, fi_my_label);
                            break;
                        }
                        if (loop_env.continue_hit) {
                            if (consumeContinue(loop_env, fi_my_label)) {
                                i += 1;
                                continue;
                            }
                            break;
                        }
                        i += 1;
                    }
                },
                else => {},
            }

            return result;
        },
        .WhileLoop => |w| {
            if (try optimizations.optimizeArrayPushLoop(w, env)) |result| {
                return result;
            }

            if (try optimizations.optimizeSimpleWhileLoop(w, env)) |result| {
                return result;
            }

            var w_pre_limit: ?f64 = null;
            if (w.condition.* == .BinaryExpression) {
                const be = w.condition.BinaryExpression;
                if (be.left.* == .Identifier) {
                    w_pre_limit = switch (be.right.*) {
                        .FloatLiteral => |v| v.value,
                        .IntegerLiteral => |v| @floatFromInt(v.value),
                        else => null,
                    };
                    if (w_pre_limit == null) {
                        const val = evaluate(be.right, env) catch null;
                        if (val) |v| {
                            w_pre_limit = switch (v) {
                                .float => |fval| fval,
                                .integer => |ival| @floatFromInt(ival),
                                else => null,
                            };
                        }
                    }
                }
            }

            const w_loop_var: ?[]const u8 = if (w_pre_limit != null)
                if (w.condition.* == .BinaryExpression)
                    if (w.condition.BinaryExpression.left.* == .Identifier)
                        w.condition.BinaryExpression.left.Identifier.name
                    else
                        null
                else
                    null
            else
                null;

            var result: ast.Value = .{ .hole = {} };

            const w_my_label = env.pending_loop_label;
            env.pending_loop_label = null;
            while (true) {
                if (w_loop_var) |vn| {
                    const current_val = env.get(vn) orelse break;
                    const current_f: f64 = switch (current_val) {
                        .float => |v| v,
                        .integer => |v| @floatFromInt(v),
                        else => break,
                    };
                    if (w.condition.* == .BinaryExpression and w.condition.BinaryExpression.operator == .LessThanOrEqual) {
                        if (current_f > w_pre_limit.?) break;
                    } else {
                        if (current_f >= w_pre_limit.?) break;
                    }
                } else {
                    const cond_val = try evaluate(w.condition, env);
                    const is_false = switch (cond_val) {
                        .boolean => |bv| !bv,
                        .float => |fv| fv == 0.0,
                        .integer => |iv| iv == 0,
                        else => false,
                    };
                    if (is_false) break;
                }

                result = try evaluate(w.body, env);
                if (env.throw_hit) return result;
                if (env.yield_hit) {
                    env.yield_caught_by_loop = true;
                    result = env.yield_value;
                    env.yield_hit = false;
                    break;
                }
                if (env.return_hit) break;
                if (env.break_hit) {
                    if (env.throw_hit) return result;
                    consumeBreak(env, w_my_label);
                    break;
                }
                if (env.continue_hit) {
                    if (consumeContinue(env, w_my_label)) {
                        continue;
                    }
                    break;
                }
            }

            return result;
        },
        .WithStatement => |w| {
            const obj_val = try evaluate(w.object, env);
            if (obj_val == .void or obj_val == .null) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot convert undefined or null to object" });
                return error.Thrown;
            }
            // ToObject(expr): primitives are boxed, other object kinds
            // expose their properties through a snapshot object.
            const with_obj = try toObjectForWith(obj_val, env);
            // Heap-owned: a closure created in the body may outlive the
            // statement and must keep the `with` scope (and its object) alive.
            const with_env = try Environment.initHeap(env.allocator, env);
            defer if (!with_env.captured) {
                with_env.deinit();
                env.allocator.destroy(with_env);
            };
            with_env.scope_kind = .block;
            with_env.with_object = with_obj;
            with_env.with_has = withHasHook;
            with_env.with_get = withGetHook;
            with_env.with_set = withSetHook;
            const with_result = evaluate(w.body, with_env) catch |err| {
                propagateAbruptFlags(with_env, env);
                return err;
            };
            propagateAbruptFlags(with_env, env);
            // UpdateEmpty: an empty body completion becomes undefined.
            return if (with_result == .hole) @as(ast.Value, .{ .void = {} }) else with_result;
        },
        .DoWhileLoop => |d| {
            var result: ast.Value = .{ .hole = {} };

            const d_my_label = env.pending_loop_label;
            env.pending_loop_label = null;
            while (true) {
                result = try evaluate(d.body, env);
                if (env.throw_hit) return result;
                if (env.yield_hit) {
                    env.yield_caught_by_loop = true;
                    result = env.yield_value;
                    env.yield_hit = false;
                    break;
                }
                if (env.return_hit) break;
                if (env.break_hit) {
                    if (env.throw_hit) return result;
                    consumeBreak(env, d_my_label);
                    break;
                }

                // Reset continue_hit so it doesn't propagate to outer loops
                // Then evaluate condition to determine if loop continues
                if (env.continue_hit) {
                    if (!consumeContinue(env, d_my_label)) {
                        // Labeled continue for outer loop — propagate
                        break;
                    }
                }

                const cond_val = try evaluate(d.condition, env);
                const is_false = switch (cond_val) {
                    .boolean => |bv| !bv,
                    .float => |fv| fv == 0.0,
                    .integer => |iv| iv == 0,
                    else => false,
                };
                if (is_false) break;
            }

            return result;
        },
        .IfStatement => |i| {
            const cond_val = try evaluate(i.condition, env);
            const is_truthy = switch (cond_val) {
                .boolean => |b| b,
                .float => |f| f != 0.0,
                .integer => |iv| iv != 0,
                .string => |s| s.len > 0,
                .void => false,
                else => true,
            };

            if (is_truthy) {
                const result = try evaluate(i.consequence, env);
                return result;
            } else if (i.alternative) |alt| {
                const result = try evaluate(alt, env);
                return result;
            } else {
                // No branch taken: empty completion.
                return .{ .hole = {} };
            }
        },
        .ConditionalExpression => |c| {
            // Lazy evaluation: only evaluate the chosen branch.
            const cond_val = try evaluate(c.condition, env);
            const is_truthy = valueTruthy(cond_val);
            if (is_truthy) {
                return try evaluate(c.consequent, env);
            } else {
                return try evaluate(c.alternate, env);
            }
        },
        .BreakStatement => |bs| {
            env.break_hit = true;
            env.break_label = bs.label;
            return .{ .hole = {} };
        },
        .ContinueStatement => |cs| {
            env.continue_hit = true;
            env.continue_label = cs.label;
            return .{ .hole = {} };
        },
        .LabeledStatement => |ls| {
            // Set pending_loop_label so the inner loop can capture it
            const label_set = Environment.LabelSet{ .first = ls.label, .rest = ls.extra_labels };
            env.pending_loop_label = label_set;
            const result = try evaluate(ls.body, env);
            // Consume labeled break targeting this label
            if (env.break_hit and env.break_label != null and
                labelSetContains(label_set, env.break_label.?))
            {
                env.break_hit = false;
                env.break_label = null;
            }
            // Consume labeled continue targeting this label
            if (env.continue_hit and env.continue_label != null and
                labelSetContains(label_set, env.continue_label.?))
            {
                // continue can only target iteration statements (loops)
                const is_loop = switch (ls.body.*) {
                    .ForLoop, .WhileLoop, .DoWhileLoop, .ForOfLoop, .ForInLoop => true,
                    else => false,
                };
                if (!is_loop) {
                    return error.InvalidContinueTarget;
                }
                env.continue_hit = false;
                env.continue_label = null;
            }
            return result;
        },
        .DeleteExpression => |d| {
            // delete operator: delete obj.prop, delete arr[idx]
            // In non-strict mode, delete always returns true
            switch (d.operand.*) {
                .MemberAccess => |m| {
                    const obj_val = try evaluate(m.object, env);
                    if (obj_val == .void or obj_val == .null) {
                        const _msg = std.fmt.allocPrint(env.allocator, "Cannot convert {s} to object", .{
                            if (obj_val == .null) "null" else "undefined",
                        }) catch "Cannot convert undefined or null to object";
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    }
                    if (proxyMod.isProxy(obj_val)) {
                        return .{ .boolean = try proxyDelete(env, obj_val, m.property) };
                    }
                    if (obj_val == .js_object) {
                        if (env.root().cjs_cache_view == obj_val.js_object) {
                            return .{ .boolean = removeCjsCacheEntry(env.root(), m.property, false) };
                        }
                        if (!obj_val.js_object.properties.contains(m.property)) return .{ .boolean = true };
                        if (!obj_val.js_object.descriptorOf(m.property).configurable) {
                            if (env.isStrict()) {
                                _ = throwError(env, "TypeError", .{ .string = "Cannot delete property" });
                                return error.Thrown;
                            }
                            return .{ .boolean = false };
                        }
                        _ = obj_val.js_object.properties.remove(m.property);
                        obj_val.js_object.removeDescriptor(m.property);
                        if (env.globalObject()) |g| {
                            if (g == obj_val.js_object) env.removeGlobalProperty(m.property);
                        }
                        return .{ .boolean = true };
                    }
                    if (obj_val == .object) {
                        const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj_val.object));
                        if (impl.getProperty(m.property) != null) {
                            if (env.isStrict()) {
                                _ = throwError(env, "TypeError", .{ .string = "Cannot delete property" });
                                return error.Thrown;
                            }
                            return .{ .boolean = false };
                        }
                        if (impl.getMethod(m.property) != null) {
                            try env.markBuiltinPropertyDeleted(impl.name, m.property);
                        }
                        return .{ .boolean = true };
                    }
                    if (obj_val == .regexp) {
                        // `lastIndex` is a non-configurable own property;
                        // extras own properties follow their descriptors.
                        if (std.mem.eql(u8, m.property, "lastIndex")) {
                            if (env.isStrict()) {
                                _ = throwError(env, "TypeError", .{ .string = "Cannot delete property" });
                                return error.Thrown;
                            }
                            return .{ .boolean = false };
                        }
                        if (obj_val.regexp.extras) |extras| {
                            if (extras.properties.contains(m.property)) {
                                if (!extras.descriptorOf(m.property).configurable) {
                                    if (env.isStrict()) {
                                        _ = throwError(env, "TypeError", .{ .string = "Cannot delete property" });
                                        return error.Thrown;
                                    }
                                    return .{ .boolean = false };
                                }
                                _ = extras.properties.remove(m.property);
                                extras.removeDescriptor(m.property);
                            }
                        }
                        return .{ .boolean = true };
                    }
                    if (obj_val == .function) {
                        return .{ .boolean = env.deleteFunctionProperty(@ptrCast(@alignCast(obj_val.function)), m.property) };
                    }
                    if (obj_val == .closure) {
                        return .{ .boolean = env.deleteFunctionProperty(@ptrCast(@alignCast(obj_val.closure.func_node)), m.property) };
                    }
                    if (obj_val == .array and std.mem.eql(u8, m.property, "length")) {
                        if (env.isStrict()) {
                            _ = throwError(env, "TypeError", .{ .string = "Cannot delete property 'length'" });
                            return error.Thrown;
                        }
                        return .{ .boolean = false };
                    }
                    if (obj_val == .array) {
                        // Own named properties live in extras (exec results
                        // expose index/input/groups/indices there).
                        if (obj_val.array.extras) |extras| {
                            if (extras.properties.contains(m.property)) {
                                if (!extras.descriptorOf(m.property).configurable) {
                                    if (env.isStrict()) {
                                        _ = throwError(env, "TypeError", .{ .string = "Cannot delete property" });
                                        return error.Thrown;
                                    }
                                    return .{ .boolean = false };
                                }
                                _ = extras.properties.remove(m.property);
                                extras.removeDescriptor(m.property);
                            }
                        }
                        return .{ .boolean = true };
                    }
                    return .{ .boolean = true };
                },
                .ArrayIndex => |ai| {
                    const obj_val = try evaluate(ai.array, env);
                    const idx_val = try evaluate(ai.index, env);
                    if (proxyMod.isProxy(obj_val)) {
                        const key = try ocKeyString(idx_val, env);
                        return .{ .boolean = try proxyDelete(env, obj_val, key) };
                    }
                    if (obj_val == .void or obj_val == .null) {
                        _ = throwError(env, "TypeError", .{ .string = "Cannot convert undefined or null to object" });
                        return error.Thrown;
                    }
                    if (obj_val == .function or obj_val == .closure) {
                        const key: []const u8 = try ocKeyString(idx_val, env);
                        const fn_node: *ast.Node = switch (obj_val) {
                            .function => @ptrCast(@alignCast(obj_val.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        return .{ .boolean = env.deleteFunctionProperty(fn_node, key) };
                    }
                    if (obj_val == .js_object) {
                        const key = try ocKeyString(idx_val, env);
                        if (env.root().cjs_cache_view == obj_val.js_object) {
                            return .{ .boolean = removeCjsCacheEntry(env.root(), key, false) };
                        }
                        if (!obj_val.js_object.properties.contains(key)) return .{ .boolean = true };
                        if (!obj_val.js_object.descriptorOf(key).configurable) return .{ .boolean = false };
                        _ = obj_val.js_object.properties.remove(key);
                        obj_val.js_object.removeDescriptor(key);
                        if (env.globalObject()) |g| {
                            if (g == obj_val.js_object) env.removeGlobalProperty(key);
                        }
                    } else if (obj_val == .array) {
                        const key = try ocKeyString(idx_val, env);
                        if (std.mem.eql(u8, key, "length")) return .{ .boolean = false };
                        // Canonical numeric strings address elements; other
                        // names address own properties in extras.
                        var is_index = false;
                        if (std.fmt.parseInt(usize, key, 10)) |uidx| {
                            var num_buf: [32]u8 = undefined;
                            const canonical = std.fmt.bufPrint(&num_buf, "{d}", .{uidx}) catch "_";
                            if (uidx < 4294967295 and std.mem.eql(u8, key, canonical)) {
                                is_index = true;
                                if (uidx < obj_val.array.elements.items.len) {
                                    obj_val.array.elements.items[uidx] = .{ .hole = {} };
                                }
                            }
                        } else |_| {}
                        if (!is_index) {
                            if (obj_val.array.extras) |extras| {
                                if (extras.properties.contains(key)) {
                                    if (!extras.descriptorOf(key).configurable) {
                                        if (env.isStrict()) {
                                            _ = throwError(env, "TypeError", .{ .string = "Cannot delete property" });
                                            return error.Thrown;
                                        }
                                        return .{ .boolean = false };
                                    }
                                    _ = extras.properties.remove(key);
                                    extras.removeDescriptor(key);
                                }
                            }
                        }
                    }
                    return .{ .boolean = true };
                },
                .Identifier => |id| {
                    if (env.withBase(id.name)) |w| {
                        if (w.properties.contains(id.name)) {
                            if (!w.descriptorOf(id.name).configurable) {
                                if (env.isStrict()) {
                                    _ = throwError(env, "TypeError", .{ .string = "Cannot delete property" });
                                    return error.Thrown;
                                }
                                return .{ .boolean = false };
                            }
                            _ = w.properties.remove(id.name);
                            w.removeDescriptor(id.name);
                            return .{ .boolean = true };
                        }
                    }
                    if (env.isConstant(id.name)) return .{ .boolean = false };
                    if (env.findEnv(id.name)) |target| {
                        if (target.outer != null) return .{ .boolean = false };
                        if (env.globalObject()) |g| {
                            if (g.properties.contains(id.name)) {
                                if (g.descriptorOf(id.name).configurable) {
                                    env.removeGlobalProperty(id.name);
                                    return .{ .boolean = true };
                                }
                                return .{ .boolean = false };
                            }
                        }
                        return .{ .boolean = false };
                    }
                    if (env.getFunction(id.name) != null) return .{ .boolean = false };
                    if (env.getBuiltinObject(id.name) != null or env.getBuiltin(id.name) != null) return .{ .boolean = true };
                    return .{ .boolean = true };
                },
                else => {
                    _ = try evaluate(d.operand, env);
                    return .{ .boolean = true };
                },
            }
        },
        .TypeOfExpression => |t| {
            // Only a bare identifier reference may be undeclared here; anything else
            // (typeof (x + 1), typeof a.b with a undeclared) must still throw.
            const val = if (t.operand.* == .Identifier) blk: {
                const name = t.operand.Identifier.name;
                if (!env.hasBinding(name)) return .{ .string = "undefined" };
                // Global builtin functions are represented as `.object`
                // constructors at runtime; typeof still reports function.
                if (env.getBuiltin(name) != null) return .{ .string = "function" };
                break :blk try evaluate(t.operand, env);
            } else try evaluate(t.operand, env);
            const type_str: []const u8 = switch (val) {
                .integer => "number",
                .float => "number",
                .big_int => "bigint",
                .string => "string",
                .boolean => "boolean",
                .void => "undefined",
                .null => "object",
                .array => "object",
                .js_object => if (objectPrototypeMod.isObjectPrototypeMethodStub(val) != null or functionMod.isBoundFunction(val.js_object) or isCallableValue(val)) "function" else "object",
                .function => "function",
                .closure => "function",
                .object => |obj| blk: {
                    const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj));
                    // Constructors have a registered prototype; namespace objects
                    // (Math, JSON, console, path, …) do not.
                    if (std.mem.eql(u8, bObjPtr.name, "Proxy") or env.isExplicitBuiltinPrototype(bObjPtr.name)) break :blk "function";
                    break :blk "object";
                },
                .generator => "function",
                .symbol => "symbol",
                .iterator => "object",
                .hole => "undefined",
                .array_iterator => "object",
                .regexp => "object",
            };
            return .{ .string = type_str };
        },
        .ReturnStatement => |r| {
            env.return_hit = true;
            if (r.value) |val| {
                if (try tryPrepareTailCall(val, env)) return .{ .void = {} };
                const v = try evaluate(val, env);
                return v;
            } else {
                return .{ .void = {} };
            }
        },
        .ThrowStatement => |ts| {
            const val = try evaluate(ts.value, env);
            env.setTraceLine(@intCast(ts.line));
            env.throw_hit = true;
            env.throw_value = val;
            return val;
        },
        .TryCatchFinally => |tc| {
            var body_val: ast.Value = .{ .void = {} };
            var threw = false;
            if (evaluate(tc.body, env)) |val| {
                body_val = val;
            } else |err| {
                if (err == error.GeneratorSuspended) return err;
                threw = true;
            }
            if (!threw) threw = env.throw_hit;
            if (!threw) {
                if (tc.finally_body) |fb| _ = try evaluate(fb, env);
                return body_val;
            }
            if (tc.catch_body) |cb| {
                const error_val: ast.Value = if (env.throw_hit) blk: {
                    const v = env.throw_value;
                    env.throw_hit = false;
                    env.throw_value = .{ .void = {} };
                    break :blk v;
                } else .{ .void = {} };
                if (tc.catch_param) |param| try env.setVar(param, error_val);
                if (tc.catch_pattern) |pattern| try assignDestructuringPattern(env, pattern, error_val);
                // A throw can interrupt a `return` in the try block; the
                // pending control transfer must not skip the first catch
                // statement (or its return value).
                env.return_hit = false;
                env.break_hit = false;
                env.continue_hit = false;
                var catch_val: ast.Value = .{ .void = {} };
                if (evaluate(cb, env)) |v| {
                    catch_val = v;
                } else |err| {
                    if (err == error.GeneratorSuspended) return err;
                }
                if (tc.finally_body) |fb| {
                    if (evaluate(fb, env)) |_| {} else |err| {
                        if (err == error.GeneratorSuspended) return err;
                        if (!env.throw_hit) return err;
                    }
                }
                return catch_val;
            }
            if (tc.finally_body) |fb| {
                if (evaluate(fb, env)) |_| {} else |err| {
                    if (err == error.GeneratorSuspended) return err;
                    if (!env.throw_hit) return err;
                }
            }
            if (env.throw_hit) return env.throw_value;
            return error.PropagatedError;
        },
        .GeneratorDeclaration => |g| {
            try env.setFunction(g.name, node);
            return .{ .function = @ptrCast(node) };
        },
        .ClassDeclaration => |c| {
            const class_val = try createClassValue(env, node, c.name, c.superclass, c.methods, c.fields);
            try env.setLet(c.name, class_val);
            return class_val;
        },
        .ClassExpression => |c| {
            return try createClassValue(env, node, c.name, c.superclass, c.methods, c.fields);
        },
        .FunctionDeclaration => |f| {
            if (f.name.len > 0 and !f.is_expression) try env.setFunction(f.name, node);
            // Capture the defining scope so calls keep reading/writing the
            // same bindings after the enclosing call returns.
            const scope = try env.captureEnv();
            const closure_val: ast.Value = .{ .closure = try ast.ClosureValue.init(env.allocator, @ptrCast(@as(*anyopaque, node)), @ptrCast(scope)) };
            if (f.name.len > 0 and !f.is_expression) {
                // Also bind the closure itself as the name's value in
                // this scope, so identifier reads of the declaration
                // capture the defining environment (a bare `.function`
                // node value would lose it and break sibling lookups).
                env.values.put(f.name, closure_val) catch {};
            }
            return closure_val;
        },
        .FunctionCall => |f| {
            env.setTraceLine(@intCast(f.line));
            if (std.mem.eql(u8, f.name, "super")) {
                var super_args = try evaluateArgs(f.arguments, env);
                defer super_args.deinit(env.allocator);
                return try invokeSuperConstructor(env, super_args.items);
            }
            const has_spread_args = blk: {
                var found = false;
                for (f.arguments) |arg| {
                    if (arg.* == .SpreadExpression) {
                        found = true;
                        break;
                    }
                }
                break :blk found;
            };

            if (std.mem.eql(u8, f.name, "Proxy")) {
                _ = throwError(env, "TypeError", .{ .string = "Constructor Proxy requires 'new'" });
                return error.Thrown;
            }

            // Resolve the callee once up front. When it comes from a
            // `with` object, later stages reuse this resolution (a
            // second env.get would re-fire Proxy traps and
            // @@unscopables getters); otherwise they re-resolve as
            // before (destructuring-generated code depends on it).
            const had_throw_call = env.throw_hit;
            const callee_val = env.get(f.name);
            if (!had_throw_call and env.throw_hit) return error.Thrown;
            const use_cached_callee = env.last_with_obj != null;
            if (callee_val) |callee| {
                if (callee == .js_object and symbolMod.isSymbolNamespace(callee.js_object)) {
                    var symbol_args = try evaluateArgs(f.arguments, env);
                    defer symbol_args.deinit(env.allocator);
                    const result = symbolMod.SymbolConstructor(symbol_args.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .{ .void = {} },
                    };
                }
            }

            if ((if (callee_val == null and env.getFunctionWithModuleFallback(f.name) == null) env.getBuiltin(f.name) else null)) |builtin_fn| {
                if (has_spread_args) {
                    var expanded = try evaluateArgs(f.arguments, env);
                    defer expanded.deinit(env.allocator);
                    const result = builtin_fn(expanded.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .{ .float = 0.0 },
                    };
                }
                var stack_buf: [16]ast.Value = undefined;
                const total = f.arguments.len;
                if (total <= 16) {
                    for (f.arguments, 0..) |arg, idx| {
                        stack_buf[idx] = try evaluate(arg, env);
                    }
                    const result = builtin_fn(stack_buf[0..total], env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .{ .float = 0.0 },
                    };
                }
                var args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 0);
                defer args.deinit(env.allocator);
                for (f.arguments) |arg| {
                    const val = try evaluate(arg, env);
                    try args.append(env.allocator, val);
                }
                const result = builtin_fn(args.items, env);
                args.clearAndFree(env.allocator);
                if (env.throw_hit) return error.Thrown;
                return switch (result) {
                    .value => |val| val,
                    .void => .{ .float = 0.0 },
                };
            }

            if (env.getFunctionWithModuleFallback(f.name) == null) {
                if ((if (use_cached_callee) callee_val else env.get(f.name))) |val| {
                    if (proxyMod.isProxy(val)) {
                        var proxy_call_args = try evaluateArgs(f.arguments, env);
                        defer proxy_call_args.deinit(env.allocator);
                        return try proxyApply(env, val, proxy_call_args.items, .{ .void = {} });
                    }
                    if (val == .closure) {
                        var closed_args = try evaluateArgs(f.arguments, env);
                        defer closed_args.deinit(env.allocator);
                        const closed_this: ast.Value = if (env.last_with_obj) |w| .{ .js_object = w } else .{ .void = {} };
                        return try callFunctionValue(val, closed_args.items, env, closed_this);
                    }
                    if (val == .js_object and functionMod.isBoundFunction(val.js_object)) {
                        var bound_call_args = try evaluateArgs(f.arguments, env);
                        defer bound_call_args.deinit(env.allocator);
                        return try invokeBoundFunction(val.js_object, bound_call_args.items, env);
                    }
                    if (val == .js_object and promiseMod.isResolver(val)) {
                        var resolver_args = try evaluateArgs(f.arguments, env);
                        defer resolver_args.deinit(env.allocator);
                        promiseMod.callResolver(env, val.js_object, resolver_args.items);
                        return .{ .void = {} };
                    }
                    if (val == .object or val == .js_object) {
                        var object_call_args = try evaluateArgs(f.arguments, env);
                        defer object_call_args.deinit(env.allocator);
                        const call_this: ?ast.Value = if (env.last_with_obj) |w| .{ .js_object = w } else null;
                        return try callFunctionValue(val, object_call_args.items, env, call_this);
                    }
                }
            }

            if (std.mem.eql(u8, f.name, "this") or env.getBuiltinObject(f.name) != null) {
                var non_callable_args = try evaluateArgs(f.arguments, env);
                defer non_callable_args.deinit(env.allocator);
                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{f.name}) catch {
                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                    return error.Thrown;
                };
                defer env.allocator.free(_msg);
                _ = throwError(env, "TypeError", .{ .string = _msg });
                return error.Thrown;
            }

            if ((if (use_cached_callee) callee_val else env.get(f.name))) |bound_callee| {
                if (bound_callee == .closure or bound_callee == .function) {
                    var bound_args = try evaluateArgs(f.arguments, env);
                    defer bound_args.deinit(env.allocator);
                    return try callFunctionValue(bound_callee, bound_args.items, env, .{ .void = {} });
                }
            }
            const func_node = env.getFunctionWithModuleFallback(f.name) orelse blk: {
                // Not a named function — try variable value (e.g. anonymous function passed as arg)
                const val = (if (use_cached_callee) callee_val else env.get(f.name)) orelse return throwReferenceError(env, f.name);
                switch (val) {
                    .function => |fn_ptr| break :blk @as(*ast.Node, @ptrCast(@alignCast(fn_ptr))),
                    .generator => |gen| {
                        // Evaluate args for side effects, then return the generator
                        for (f.arguments) |arg| {
                            _ = try evaluate(arg, env);
                        }
                        return .{ .generator = gen };
                    },
                    .object, .js_object => {
                        var object_args = try evaluateArgs(f.arguments, env);
                        defer object_args.deinit(env.allocator);
                        return try callFunctionValue(val, object_args.items, env, null);
                    },
                    else => {
                        var not_fn_args = try evaluateArgs(f.arguments, env);
                        defer not_fn_args.deinit(env.allocator);
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{f.name}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    },
                }
            };

            // Invoke the function via the shared helper
            const had_throw_fc = env.throw_hit;
            const fc_this: ast.Value = if (env.withBase(f.name)) |w| .{ .js_object = w } else .{ .void = {} };
            if (!had_throw_fc and env.throw_hit) return error.Thrown;
            if (has_spread_args) {
                var expanded = try evaluateArgs(f.arguments, env);
                defer expanded.deinit(env.allocator);
                return try invokeFunctionNode(func_node, expanded.items, env, fc_this);
            }
            var fc_stack: [16]ast.Value = undefined;
            const fc_total = f.arguments.len;
            if (fc_total <= 16) {
                for (f.arguments, 0..) |arg, idx| {
                    fc_stack[idx] = try evaluate(arg, env);
                }
                return try invokeFunctionNode(func_node, fc_stack[0..fc_total], env, fc_this);
            }
            {
                var fc_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, fc_total);
                defer fc_args.deinit(env.allocator);
                for (f.arguments) |arg| {
                    try fc_args.append(env.allocator, try evaluate(arg, env));
                }
                return try invokeFunctionNode(func_node, fc_args.items, env, fc_this);
            }
        },
        .ArrowFunction => {
            const scope = try env.captureEnv();
            return .{ .closure = try ast.ClosureValue.init(env.allocator, @ptrCast(@as(*anyopaque, node)), @ptrCast(scope)) };
        },
        .NewTargetExpression => return env.get("@@new_target") orelse ast.Value{ .void = {} },
        .PrivateNameRef => {
            _ = throwError(env, "SyntaxError", .{ .string = "Private name is only valid as the left operand of 'in'" });
            return error.Thrown;
        },
        .NewExpression => |ne| {
            env.setTraceLine(@intCast(ne.line));
            if (ne.callee.* == .MemberAccess) {
                const member = ne.callee.MemberAccess;
                const owner = try evaluate(member.object, env);
                var ctor_value: ?ast.Value = null;
                if (owner == .object) {
                    const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(owner.object));
                    ctor_value = impl.getProperty(member.property);
                    if (ctor_value == null) {
                        if (impl.getStaticMethod(member.property)) |method| {
                            var method_args = try evaluateArgs(ne.arguments, env);
                            defer method_args.deinit(env.allocator);
                            const result = method(method_args.items, env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result) {
                                .value => |val| val,
                                .void => .{ .void = {} },
                            };
                        }
                    }
                } else if (owner == .js_object) {
                    if (findPropertyInChain(owner.js_object, member.property)) |v| ctor_value = v;
                }
                if (ctor_value) |cv| {
                    if (cv == .object) {
                        const ctor_impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(cv.object));
                        const ctor = ctor_impl.getMethod("constructor") orelse {
                            _ = throwError(env, "TypeError", .{ .string = "not a constructor" });
                            return error.Thrown;
                        };
                        var ctor_args = try evaluateArgs(ne.arguments, env);
                        defer ctor_args.deinit(env.allocator);
                        const result = ctor(ctor_args.items, env);
                        if (env.throw_hit) return error.Thrown;
                        return switch (result) {
                            .value => |val| val,
                            .void => .{ .void = {} },
                        };
                    }
                    if (cv == .function or cv == .closure or cv == .generator) {
                        var ctor_args = try evaluateArgs(ne.arguments, env);
                        defer ctor_args.deinit(env.allocator);
                        return try callFunctionValue(cv, ctor_args.items, env, .{ .void = {} });
                    }
                }
                _ = throwError(env, "TypeError", .{ .string = "not a constructor" });
                return error.Thrown;
            }

            if (ne.callee.* == .FunctionDeclaration or ne.callee.* == .ArrowFunction) {
                const callee_val = try evaluate(ne.callee, env);
                const new_proto: ?*ast.ObjectValue = if (ne.callee.* == .FunctionDeclaration)
                    try env.getFunctionPrototype(ne.callee)
                else
                    env.objectPrototype();
                const new_obj = try ast.ObjectValue.initWithProto(env.allocator, new_proto);
                try env.objects.append(env.allocator, new_obj);
                const ne_this = ast.Value{ .js_object = new_obj };
                var ctor_args = try evaluateArgs(ne.arguments, env);
                defer ctor_args.deinit(env.allocator);
                const result = try callFunctionValue(callee_val, ctor_args.items, env, ne_this);
                return switch (result) {
                    .void, .null, .boolean, .integer, .float, .string => ne_this,
                    else => result,
                };
            }

            if (ne.callee.* == .DirectCall or ne.callee.* == .MethodCall) {
                const ctor_val = try evaluate(ne.callee, env);
                var ctor_args = try evaluateArgs(ne.arguments, env);
                defer ctor_args.deinit(env.allocator);
                if (proxyMod.isProxy(ctor_val)) return try proxyConstruct(env, ctor_val, ctor_args.items);
                if (ctor_val == .js_object and ctor_val.js_object.slotGet("@@class") != null) {
                    return try constructClass(env, ctor_val, ctor_args.items);
                }
                if (ctor_val == .object) {
                    const ctor_impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(ctor_val.object));
                    const ctor = ctor_impl.getMethod("constructor") orelse {
                        _ = throwError(env, "TypeError", .{ .string = "not a constructor" });
                        return error.Thrown;
                    };
                    const result = ctor(ctor_args.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .{ .void = {} },
                    };
                }
                if (ctor_val == .function or ctor_val == .closure) {
                    const fn_node: *ast.Node = switch (ctor_val) {
                        .function => @ptrCast(@alignCast(ctor_val.function)),
                        .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                        else => unreachable,
                    };
                    const new_proto: ?*ast.ObjectValue = try env.getFunctionPrototype(fn_node);
                    const new_obj = try ast.ObjectValue.initWithProto(env.allocator, new_proto);
                    try env.objects.append(env.allocator, new_obj);
                    const ne_this = ast.Value{ .js_object = new_obj };
                    const result = try invokeFunctionNodeWithTarget(fn_node, ctor_args.items, env, ne_this, ctor_val);
                    return switch (result) {
                        .void, .null, .boolean, .integer, .float, .string => ne_this,
                        else => result,
                    };
                }
                _ = throwError(env, "TypeError", .{ .string = "not a constructor" });
                return error.Thrown;
            }
            if (ne.callee.* != .Identifier and ne.callee.* != .MemberAccess) {
                var bad_args = try evaluateArgs(ne.arguments, env);
                defer bad_args.deinit(env.allocator);
                _ = throwError(env, "TypeError", .{ .string = "not a constructor" });
                return error.Thrown;
            }

            const func_name = switch (ne.callee.*) {
                .Identifier => |id| id.name,
                else => return error.InvalidCallee,
            };

            if (std.mem.eql(u8, func_name, "Promise")) {
                var promise_args = try evaluateArgs(ne.arguments, env);
                defer promise_args.deinit(env.allocator);
                return try constructPromise(env, promise_args.items);
            }

            if (std.mem.eql(u8, func_name, "Symbol")) {
                _ = throwError(env, "TypeError", .{ .string = "Symbol is not a constructor" });
                return error.Thrown;
            }

            if (std.mem.eql(u8, func_name, "Iterator")) {
                // Abstract constructor: `new Iterator()` throws, while a
                // derived class reaches this through super() with a
                // different new.target and must succeed (handled in the
                // class construction paths below).
                var iter_args = try evaluateArgs(ne.arguments, env);
                defer iter_args.deinit(env.allocator);
                _ = throwError(env, "TypeError", .{ .string = "Abstract class Iterator not directly constructable" });
                return error.Thrown;
            }

            if (env.get(func_name)) |callee_val| {
                if (proxyMod.isProxy(callee_val)) {
                    var proxy_ctor_args = try evaluateArgs(ne.arguments, env);
                    defer proxy_ctor_args.deinit(env.allocator);
                    return try proxyConstruct(env, callee_val, proxy_ctor_args.items);
                }
                if (callee_val == .js_object and callee_val.js_object.slotGet("@@class") != null) {
                    var class_args = try evaluateArgs(ne.arguments, env);
                    defer class_args.deinit(env.allocator);
                    return try constructClass(env, callee_val, class_args.items);
                }
                if (callee_val == .object) {
                    const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(callee_val.object));
                    const ctor = impl.getMethod("constructor") orelse {
                        _ = throwError(env, "TypeError", .{ .string = "not a constructor" });
                        return error.Thrown;
                    };
                    var ctor_args = try evaluateArgs(ne.arguments, env);
                    defer ctor_args.deinit(env.allocator);
                    const result = ctor(ctor_args.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .{ .void = {} },
                    };
                }
            }

            const has_spread_args = blk: {
                var found = false;
                for (ne.arguments) |arg| {
                    if (arg.* == .SpreadExpression) {
                        found = true;
                        break;
                    }
                }
                break :blk found;
            };

            if (env.getBuiltin(func_name)) |builtin_fn| {
                if (has_spread_args) {
                    var expanded = try evaluateArgs(ne.arguments, env);
                    defer expanded.deinit(env.allocator);
                    const result = builtin_fn(expanded.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| try wrapNewPrimitive(env, func_name, val),
                        .void => .{ .float = 0.0 },
                    };
                }
                var stack_buf: [16]ast.Value = undefined;
                const total = ne.arguments.len;
                if (total <= 16) {
                    for (ne.arguments, 0..) |arg, idx| {
                        stack_buf[idx] = try evaluate(arg, env);
                    }
                    const result = builtin_fn(stack_buf[0..total], env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| try wrapNewPrimitive(env, func_name, val),
                        .void => .{ .float = 0.0 },
                    };
                }
                var args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 0);
                defer args.deinit(env.allocator);
                for (ne.arguments) |arg| {
                    const val = try evaluate(arg, env);
                    try args.append(env.allocator, val);
                }
                const result = builtin_fn(args.items, env);
                args.clearAndFree(env.allocator);
                if (env.throw_hit) return error.Thrown;
                return switch (result) {
                    .value => |val| try wrapNewPrimitive(env, func_name, val),
                    .void => .{ .float = 0.0 },
                };
            }

            const func_node = env.getFunctionWithModuleFallback(func_name) orelse {
                var missing_args = try evaluateArgs(ne.arguments, env);
                defer missing_args.deinit(env.allocator);
                const exists = env.get(func_name) != null or env.getBuiltin(func_name) != null or env.getBuiltinObject(func_name) != null or env.globalObject() != null and env.globalObject().?.properties.contains(func_name);
                if (!exists) return throwReferenceError(env, func_name);
                _ = throwError(env, "TypeError", .{ .string = "not a constructor" });
                return error.Thrown;
            };

            // Create 'this' object for constructor calls. Function
            // declarations expose a stable `.prototype`, so the instance
            // chain makes `new Foo() instanceof Foo` true.
            const new_proto: ?*ast.ObjectValue = if (func_node.* == .FunctionDeclaration)
                try env.getFunctionPrototype(func_node)
            else
                env.objectPrototype();
            const new_obj = try ast.ObjectValue.initWithProto(env.allocator, new_proto);
            try env.objects.append(env.allocator, new_obj);
            const ne_this = ast.Value{ .js_object = new_obj };

            const checkResult = struct {
                fn check(r: ast.Value, t: ast.Value) ast.Value {
                    return switch (r) {
                        .void, .null, .boolean, .integer, .float, .string => t,
                        else => r,
                    };
                }
            }.check;

            if (has_spread_args) {
                var expanded = try evaluateArgs(ne.arguments, env);
                defer expanded.deinit(env.allocator);
                return checkResult(try invokeFunctionNodeWithTarget(func_node, expanded.items, env, ne_this, .{ .function = @ptrCast(func_node) }), ne_this);
            }
            var ne_stack: [16]ast.Value = undefined;
            const ne_total = ne.arguments.len;
            if (ne_total <= 16) {
                for (ne.arguments, 0..) |arg, idx| {
                    ne_stack[idx] = try evaluate(arg, env);
                }
                return checkResult(try invokeFunctionNodeWithTarget(func_node, ne_stack[0..ne_total], env, ne_this, .{ .function = @ptrCast(func_node) }), ne_this);
            }
            {
                var ne_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, ne_total);
                defer ne_args.deinit(env.allocator);
                for (ne.arguments) |arg| {
                    try ne_args.append(env.allocator, try evaluate(arg, env));
                }
                return checkResult(try invokeFunctionNodeWithTarget(func_node, ne_args.items, env, ne_this, .{ .function = @ptrCast(func_node) }), ne_this);
            }
        },
        .UsingDeclaration => |v| {
            const val: ast.Value = if (v.value) |val_expr| try evaluate(val_expr, env) else .{ .void = {} };
            try env.setLet(v.name, val);
            if (val != .void and val != .null) {
                const method = try findDisposeMethod(env, val, v.is_async);
                if (val == .js_object and method == null) {
                    _ = throwError(env, "TypeError", .{ .string = "Object is not disposable" });
                    return error.Thrown;
                }
                try env.disposables.append(env.allocator, .{ .value = val, .method = method, .is_async = v.is_async });
            }
            return .{ .void = {} };
        },
        .VoidExpression => |v| {
            _ = try evaluate(v.operand, env);
            return .{ .void = {} };
        },
        .EmptyStatement => return .{ .void = {} },
        .SwitchStatement => |s| {
            const disc = try evaluate(s.discriminant, env);

            // First pass: evaluate case tests in source order until one matches
            // (tests after the matching case are not evaluated). `default` only
            // records its position; later cases are still tested.
            var start: ?usize = null;
            var default_idx: ?usize = null;
            for (s.cases, 0..) |case_node, i| {
                if (start != null) break;
                if (case_node.* != .SwitchCase) continue;
                const sc = case_node.SwitchCase;
                if (sc.test_expr) |te| {
                    const test_val = try evaluate(te, env);
                    if (valuesEqual(disc, test_val)) start = i;
                } else {
                    default_idx = i;
                }
            }

            const begin = start orelse default_idx orelse return .{ .void = {} };
            const my_label = env.pending_loop_label;
            env.pending_loop_label = null;

            var result: ast.Value = .{ .void = {} };
            var i = begin;
            while (i < s.cases.len) : (i += 1) {
                const case_node = s.cases[i];
                if (case_node.* != .SwitchCase) continue;
                result = try evaluate(case_node.SwitchCase.consequent, env);
                if (env.yield_hit) break;
                if (env.return_hit) break;
                if (env.break_hit) {
                    const matches = (env.break_label == null) or
                        labelSetContains(my_label, env.break_label.?);
                    if (matches) {
                        env.break_hit = false;
                        env.break_label = null;
                    }
                    break;
                }
                if (env.continue_hit) break;
            }
            return result;
        },
        .SwitchCase => return .{ .void = {} },
        .ImportMetaExpression => {
            const obj = try ast.ObjectValue.init(env.allocator);
            try env.objects.append(env.allocator, obj);
            // Populate import.meta.url with the module's canonical file path.
            const url = if (env.module_path orelse env.module_dir) |path| blk: {
                var buf = std.ArrayList(u8).initCapacity(env.allocator, 64) catch break :blk "";
                buf.appendSlice(env.allocator, "file://") catch {};
                buf.appendSlice(env.allocator, path) catch {};
                const s = buf.toOwnedSlice(env.allocator) catch break :blk "";
                env.owned_strings.append(env.allocator, s) catch {};
                break :blk s;
            } else "file:///module";
            if (url.len > 0) {
                try obj.properties.put("url", .{ .string = url });
            }
            // import.meta.resolve is a stub function
            const resolve_buf = try env.allocator.create(ast.Node);

            env.synthetic_asts.append(env.allocator, resolve_buf) catch {};
            resolve_buf.* = .{ .ArrowFunction = .{
                .parameters = try env.allocator.dupe([]const u8, &.{"specifier"}),
                .body = try env.allocator.create(ast.Node),
            } };
            resolve_buf.ArrowFunction.body.* = .{ .StringLiteral = .{ .value = "file:///resolved" } };
            try obj.properties.put("resolve", .{ .function = @ptrCast(resolve_buf) });
            return .{ .js_object = obj };
        },
        .DynamicImportExpression => |dynamic| {
            const module_path: []const u8 = if (dynamic.specifier_expr) |se| blk: {
                // GetValue abrupt completion propagates synchronously
                // (spec step 3 `? GetValue`); only ToString abrupt
                // completion becomes a rejected promise (step 6).
                const spec_val = try evaluate(se, env);
                if (coercion.toStringValue(env.allocator, spec_val)) |owned| {
                    env.owned_strings.append(env.allocator, owned) catch {
                        env.allocator.free(owned);
                    };
                    break :blk owned;
                }
                break :blk ocKeyString(spec_val, env) catch {
                    const err_val: ast.Value = if (env.throw_hit) blk2: {
                        defer {
                            env.throw_hit = false;
                            env.throw_value = .{ .void = {} };
                        }
                        break :blk2 env.throw_value;
                    } else .{ .string = "Error" };
                    return promiseMod.createRejected(env, err_val);
                };
            } else dynamic.module_path;
            const cache_key = loadModule(env, module_path) catch {
                const base = moduleDirOf(env) orelse ".";
                const absolute_owned = std.fs.path.resolve(env.allocator, &.{ base, module_path }) catch null;
                defer if (absolute_owned) |absolute| env.allocator.free(absolute);
                const absolute = absolute_owned orelse module_path;
                const importer = env.module_path orelse "<entry>";
                const message = try std.fmt.allocPrint(env.allocator, "Cannot find module '{s}' imported from {s}", .{ absolute, importer });
                defer env.allocator.free(message);
                _ = throwError(env, "Error", .{ .string = message });
                const error_value = env.throw_value;
                env.throw_hit = false;
                env.throw_value = .{ .void = {} };
                return promiseMod.createRejected(env, error_value);
            };
            const entry = env.root().module_cache.get(cache_key) orelse {
                return promiseMod.createRejected(env, .{ .string = "Error: Module failed to load" });
            };
            const namespace = try buildModuleNamespace(env, &entry.exports);
            return promiseMod.createResolved(env, namespace);
        },
        .DirectCall => |dc| {
            env.setTraceLine(@intCast(dc.line));
            // A call whose callee is a member/index expression keeps the base
            // object as `this` (e.g. `re[Symbol.match](s)`). Evaluating the
            // base twice would duplicate side effects, so only resolve the
            // common identifier form up front.
            var direct_this: ast.Value = .{ .void = {} };
            switch (dc.callee.*) {
                .MemberAccess => |m| {
                    if (m.object.* == .Identifier) {
                        if (env.get(m.object.Identifier.name)) |recv| direct_this = recv;
                    }
                },
                .ArrayIndex => |a| {
                    if (a.array.* == .Identifier) {
                        if (env.get(a.array.Identifier.name)) |recv| direct_this = recv;
                    }
                },
                else => {},
            }
            const callee_val = try evaluate(dc.callee, env);
            if (direct_this == .void) {
                // Non-identifier bases lost `this` above. For pure
                // literal bases (regex literals are RegExp(...) sugar,
                // strings, numbers) re-evaluating the base has no
                // observable side effects, so recover the receiver:
                // `(/a/g)[Symbol.match](s)` must match on that RegExp.
                const base_node: ?*ast.Node = switch (dc.callee.*) {
                    .MemberAccess => |m| m.object,
                    .ArrayIndex => |a| a.array,
                    else => null,
                };
                if (base_node) |bn| {
                    const pure = switch (bn.*) {
                        .StringLiteral, .IntegerLiteral, .FloatLiteral, .BooleanLiteral, .NullLiteral, .VoidLiteral => true,
                        .NewExpression => |ne| blk2: {
                            if (ne.arguments.len != 2) break :blk2 false;
                            if (ne.callee.* != .Identifier or !std.mem.eql(u8, ne.callee.Identifier.name, "RegExp")) break :blk2 false;
                            break :blk2 ne.arguments[0].* == .StringLiteral and ne.arguments[1].* == .StringLiteral;
                        },
                        else => false,
                    };
                    if (pure) direct_this = try evaluate(bn, env);
                }
            }
            if (callee_val == .generator) {
                // Evaluate args for side effects, then return the generator
                for (dc.arguments) |arg| {
                    _ = try evaluate(arg, env);
                }
                return callee_val;
            }
            if (callee_val == .iterator) {
                // arr[Symbol.iterator]() yields the iterator itself.
                for (dc.arguments) |arg| {
                    _ = try evaluate(arg, env);
                }
                return callee_val;
            }
            if (callee_val == .closure) {
                var expanded = try evaluateArgs(dc.arguments, env);
                defer expanded.deinit(env.allocator);
                return try callFunctionValue(callee_val, expanded.items, env, direct_this);
            }
            if (callee_val == .js_object or callee_val == .object) {
                var expanded = try evaluateArgs(dc.arguments, env);
                defer expanded.deinit(env.allocator);
                return try callFunctionValue(callee_val, expanded.items, env, direct_this);
            }
            if (callee_val != .function) {
                return error.NotAFunction;
            }
            const func_node: *ast.Node = @ptrCast(@alignCast(callee_val.function));

            const has_spread_args = blk: {
                var found = false;
                for (dc.arguments) |arg| {
                    if (arg.* == .SpreadExpression) {
                        found = true;
                        break;
                    }
                }
                break :blk found;
            };

            const dc_this = ast.Value{ .void = {} };
            if (has_spread_args) {
                var expanded = try evaluateArgs(dc.arguments, env);
                defer expanded.deinit(env.allocator);
                return try invokeFunctionNode(func_node, expanded.items, env, dc_this);
            }
            var dc_stack: [16]ast.Value = undefined;
            const dc_total = dc.arguments.len;
            if (dc_total <= 16) {
                for (dc.arguments, 0..) |arg, idx| {
                    dc_stack[idx] = try evaluate(arg, env);
                }
                return try invokeFunctionNode(func_node, dc_stack[0..dc_total], env, dc_this);
            }
            {
                var dc_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, dc_total);
                defer dc_args.deinit(env.allocator);
                for (dc.arguments) |arg| {
                    try dc_args.append(env.allocator, try evaluate(arg, env));
                }
                return try invokeFunctionNode(func_node, dc_args.items, env, dc_this);
            }
        },
        .OptionalChain => |oc| {
            var current: ast.Value = .{ .void = {} };
            var receiver: ?ast.Value = null;
            var method_name: []const u8 = "";
            switch (oc.base.*) {
                .MemberAccess => |m| {
                    receiver = try evaluate(m.object, env);
                    method_name = m.property;
                    current = try ocMember(receiver.?, m.property, env);
                },
                .ArrayIndex => |a| {
                    const idx = try evaluate(a.index, env);
                    receiver = try evaluate(a.array, env);
                    current = try ocIndex(receiver.?, idx, env);
                },
                else => current = try evaluate(oc.base, env),
            }
            for (oc.links) |link| {
                if (link.optional and ocIsNullish(current)) {
                    return .{ .void = {} };
                }
                switch (link.kind) {
                    .property => {
                        receiver = current;
                        method_name = link.name;
                        current = try ocMember(current, link.name, env);
                    },
                    .index => {
                        const idx = try evaluate(link.expr.?, env);
                        receiver = current;
                        method_name = "";
                        current = try ocIndex(current, idx, env);
                    },
                    .call => {
                        var args = try evaluateArgs(link.arguments, env);
                        defer args.deinit(env.allocator);
                        current = try ocCall(current, receiver, args.items, env, method_name);
                    },
                }
            }
            return current;
        },
        .MemberAccess => |m| {
            if (m.object.* == .Identifier and std.mem.eql(u8, m.object.Identifier.name, "super")) {
                return try getSuperProperty(env, m.property);
            }
            const value = try evaluate(m.object, env);

            if (value == .void or value == .null) {
                const _msg = std.fmt.allocPrint(env.allocator, "Cannot read properties of {s} (reading '{s}')", .{
                    if (value == .null) "null" else "undefined",
                    m.property,
                }) catch {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot read property of null or undefined" });
                    return error.Thrown;
                };
                defer env.allocator.free(_msg);
                _ = throwError(env, "TypeError", .{ .string = _msg });
                return error.Thrown;
            }

            if (proxyMod.isProxy(value)) {
                return try proxyGet(env, value, m.property, value);
            }
            if (typedArrayMod.isManaged(value)) {
                if (typedArrayMod.isDetachedAccessor(value, m.property)) {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot perform DataView.prototype accessor on a detached ArrayBuffer" });
                    return error.Thrown;
                }
                return typedArrayMod.getMember(value, m.property);
            }

            if (value == .array) {
                if (std.mem.eql(u8, m.property, "length")) {
                    return .{ .integer = @intCast(value.array.elements.items.len) };
                }
                if (value.array.extras) |extras| {
                    if (extras.properties.get(m.property)) |v| return v;
                }

                // Arrays inherit their methods from Array.prototype, or from
                // a custom prototype installed by Object.setPrototypeOf.
                var arr_proto: ?*ast.ObjectValue = if (value.array.prototype_set)
                    value.array.prototype
                else
                    env.getBuiltinPrototype("Array");
                while (arr_proto) |o| {
                    if (o.properties.get(m.property)) |v| {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                        }
                        if (isAccessorValue(v)) return .{ .void = {} };
                        return v;
                    }
                    arr_proto = o.prototype;
                }
                return .{ .void = {} };
            } else if (value == .iterator) {
                return iteratorMod.getMember(env, value, m.property);
            } else if (value == .regexp) {
                return try regexpMod.getPropertyEnv(env, value.regexp, m.property);
            } else if (value == .symbol) {
                if (std.mem.eql(u8, m.property, "description")) {
                    return if (value.symbol.description_defined)
                        .{ .string = value.symbol.description }
                    else
                        .{ .void = {} };
                }
                if (std.mem.eql(u8, m.property, "toString") or std.mem.eql(u8, m.property, "valueOf")) {
                    if (env.getBuiltinPrototype("Symbol")) |proto| {
                        if (proto.properties.get(m.property)) |method| return method;
                    }
                }
                return .{ .void = {} };
            } else if (value == .string) {
                if (std.mem.eql(u8, m.property, "length")) return .{ .integer = @as(i64, @intCast(builtinsTypes.utf16Length(value.string))) };
                return try getWrapperProperty(env, value, "String", m.property);
            } else if (value == .integer or value == .float or value == .boolean or value == .big_int) {
                const wrapper_name: []const u8 = switch (value) {
                    .integer, .float => "Number",
                    .boolean => "Boolean",
                    .big_int => "BigInt",
                    else => unreachable,
                };
                return try getWrapperProperty(env, value, wrapper_name, m.property);
            } else if (value == .js_object) {
                // Function objects (builtin method placeholders) inherit
                // Function.prototype.toString, not the owner prototype's.
                if (objectPrototypeMod.isBuiltinMethod(value) != null and std.mem.eql(u8, m.property, "toString")) {
                    if (env.getBuiltinPrototype("Function")) |fp| {
                        if (fp.properties.get("toString")) |v| return v;
                    }
                }
                var cur: ?*ast.ObjectValue = value.js_object;
                while (cur) |o| {
                    if (o.properties.get(m.property)) |v| {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = value.js_object });
                        }
                        if (isAccessorValue(v)) return .{ .void = {} };
                        return v;
                    }
                    if (isPrivateName(m.property)) {
                        if (o.private_brands.get(m.property)) |v| {
                            if (accessorPart(v, "get")) |getter| {
                                return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = value.js_object });
                            }
                            if (isAccessorValue(v)) return .{ .void = {} };
                            return v;
                        }
                    }
                    cur = o.prototype;
                }
                if (isPrivateName(m.property)) {
                    _ = throwNoPrivateBrand(env, m.property);
                    return error.Thrown;
                }
                return .{ .void = {} };
            } else if (value == .function or value == .closure) {
                const fn_node: *ast.Node = switch (value) {
                    .function => @ptrCast(@alignCast(value.function)),
                    .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                    else => unreachable,
                };
                if (env.isFunctionPropertyDeleted(fn_node, m.property)) return .{ .void = {} };
                if (env.getFunctionProperty(fn_node, m.property)) |v| {
                    const virtual = std.mem.eql(u8, m.property, "name") or std.mem.eql(u8, m.property, "length");
                    if (!(virtual and v == .void)) {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                        }
                        if (isAccessorValue(v)) return .{ .void = {} };
                        return v;
                    }
                }
                if (std.mem.eql(u8, m.property, "prototype") and fn_node.* == .FunctionDeclaration) {
                    const proto = try env.getFunctionPrototype(fn_node);
                    return .{ .js_object = proto };
                }
                if (std.mem.eql(u8, m.property, "name")) {
                    const name = switch (fn_node.*) {
                        .FunctionDeclaration => |f| f.name,
                        .GeneratorDeclaration => |f| f.name,
                        else => "",
                    };
                    return .{ .string = name };
                }
                if (std.mem.eql(u8, m.property, "length")) return functionLengthValue(fn_node);
                // Callable values inherit from Function.prototype (or from a
                // custom [[Prototype]] installed by Object.setPrototypeOf).
                var fn_proto: ?*ast.ObjectValue = env.getFunctionObjectPrototype(fn_node);
                while (fn_proto) |o| {
                    if (o.properties.get(m.property)) |v| {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                        }
                        if (isAccessorValue(v)) return .{ .void = {} };
                        return v;
                    }
                    fn_proto = o.prototype;
                }
                return .{ .void = {} };
            } else if (value == .object) {
                const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(value.object));
                if (std.mem.eql(u8, bObjPtr.name, "path") and std.mem.eql(u8, m.property, "posix")) {
                    return value;
                }
                if (env.isBuiltinPropertyDeleted(bObjPtr.name, m.property)) return .{ .void = {} };
                if (std.mem.eql(u8, bObjPtr.name, "RegExp")) {
                    if (env.getRegExpLegacyProperty(m.property)) |legacy| return legacy;
                }
                if (std.mem.eql(u8, m.property, "prototype")) {
                    if (env.isExplicitBuiltinPrototype(bObjPtr.name)) {
                        if (env.getBuiltinPrototype(bObjPtr.name)) |proto| return .{ .js_object = proto };
                    }
                }
                if (std.mem.eql(u8, m.property, "name")) return .{ .string = bObjPtr.name };
                if (std.mem.eql(u8, m.property, "length")) {
                    if (builtinsTypes.builtinConstructorLength(bObjPtr.name)) |declared| return .{ .integer = declared };
                }
                // Array[Symbol.species] === Array and
                // RegExp[Symbol.species] === RegExp (the getter returns this).
                if (std.mem.eql(u8, m.property, "@@species") and (std.mem.eql(u8, bObjPtr.name, "Array") or std.mem.eql(u8, bObjPtr.name, "RegExp"))) return value;
                if (bObjPtr.getStaticMethod(m.property) != null) {
                    return try createBuiltinMethodStub(env, bObjPtr.name, m.property);
                }
                if (eventEmitterMod.staticProperty(env, value, m.property)) |prop_val| return prop_val;
                if (bObjPtr.getProperty(m.property)) |prop_val| return prop_val;
                return .{ .void = {} };
            } else {
                return error.InvalidMemberAccess;
            }
        },
        .MethodCall => |m| {
            env.setTraceLine(@intCast(m.line));
            if (m.object.* == .Identifier and std.mem.eql(u8, m.object.Identifier.name, "super")) {
                var super_args = try evaluateArgs(m.arguments, env);
                defer super_args.deinit(env.allocator);
                return try callSuperMethod(env, m.method, super_args.items);
            }

            if (m.object.* == .Identifier) {
                if (env.get(m.object.Identifier.name)) |recv| {
                    if (proxyMod.isProxy(recv)) {
                        const method_val = try proxyGet(env, recv, m.method, recv);
                        var proxy_method_args = try evaluateArgs(m.arguments, env);
                        defer proxy_method_args.deinit(env.allocator);
                        return try callFunctionValue(method_val, proxy_method_args.items, env, recv);
                    }
                }
            }

            const has_spread_args = blk: {
                var found = false;
                for (m.arguments) |arg| {
                    if (arg.* == .SpreadExpression) {
                        found = true;
                        break;
                    }
                }
                break :blk found;
            };

            var expanded_method_args: ?std.ArrayList(ast.Value) = null;
            defer if (expanded_method_args) |*ema| ema.deinit(env.allocator);

            if (has_spread_args) {
                expanded_method_args = try evaluateArgs(m.arguments, env);
            }

            if (!has_spread_args and isFunctionProtoMethod(m.method)) {
                if (functionProtoReceiver(env, m.object)) |recv| {
                    const callable_node: ?*ast.Node = switch (recv) {
                        .function => |f| @ptrCast(@alignCast(f)),
                        .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                        .generator => |g| @ptrCast(@alignCast(g.func_node)),
                        else => null,
                    };
                    const proto_allows = if (callable_node) |proto_node| functionProtoHasMethod(env, proto_node, m.method) else true;
                    if (proto_allows and (recv == .function or recv == .closure or recv == .generator or (recv == .js_object and functionMod.isBoundFunction(recv.js_object)))) {
                        return try evaluateFunctionPrototypeMethod(m.method, recv, m.arguments, env);
                    }
                }
            }

            if (m.object.* == .Identifier) {
                if (env.get(m.object.Identifier.name)) |recv| {
                    if (recv == .regexp) return try callRegExpMethod(recv, m.method, m.arguments, env);
                }
            }

            if (m.object.* == .Identifier) {
                const obj_name = m.object.Identifier.name;

                if (env.get(obj_name) == null) {
                    if (env.getFunctionWithModuleFallback(obj_name)) |fn_node| {
                        if (env.getFunctionProperty(fn_node, m.method)) |method_val| {
                            if (accessorPart(method_val, "get")) |getter| {
                                return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .function = @ptrCast(@alignCast(fn_node)) });
                            }
                            if (isAccessorValue(method_val)) return .{ .void = {} };
                            var fn_decl_args = try evaluateArgs(m.arguments, env);
                            defer fn_decl_args.deinit(env.allocator);
                            return try callFunctionValue(method_val, fn_decl_args.items, env, .{ .function = @ptrCast(@alignCast(fn_node)) });
                        }
                        const recv = ast.Value{ .function = @ptrCast(@alignCast(fn_node)) };
                        if (std.mem.eql(u8, m.method, "hasOwnProperty") or std.mem.eql(u8, m.method, "valueOf") or std.mem.eql(u8, m.method, "propertyIsEnumerable") or std.mem.eql(u8, m.method, "toString") or std.mem.eql(u8, m.method, "isPrototypeOf") or std.mem.eql(u8, m.method, "__defineGetter__") or std.mem.eql(u8, m.method, "__defineSetter__") or std.mem.eql(u8, m.method, "__lookupGetter__") or std.mem.eql(u8, m.method, "__lookupSetter__") or std.mem.eql(u8, m.method, "toLocaleString")) {
                            var op_args = try evaluateArgs(m.arguments, env);
                            defer op_args.deinit(env.allocator);
                            return try dispatchObjectPrototypeMethod(m.method, recv, op_args.items, env);
                        }
                        return .{ .void = {} };
                    }
                }

                if (env.get(obj_name)) |value| {
                    if (value == .object) {
                        const builtin_obj: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(value.object));
                        const method_fn = builtin_obj.getStaticMethod(m.method) orelse {
                            const msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                return error.Thrown;
                            };
                            defer env.allocator.free(msg);
                            _ = throwError(env, "TypeError", .{ .string = msg });
                            return error.Thrown;
                        };
                        var static_args = if (expanded_method_args) |ema| blk: {
                            var list = try std.ArrayList(ast.Value).initCapacity(env.allocator, ema.items.len);
                            try list.appendSlice(env.allocator, ema.items);
                            break :blk list;
                        } else try evaluateArgs(m.arguments, env);
                        defer static_args.deinit(env.allocator);
                        const result = method_fn(static_args.items, env);
                        if (env.throw_hit) return error.Thrown;
                        return switch (result) {
                            .value => |val| val,
                            .void => .{ .void = {} },
                        };
                    }
                    if (value == .array) {
                        if (std.mem.eql(u8, m.method, "hasOwnProperty") or std.mem.eql(u8, m.method, "valueOf") or std.mem.eql(u8, m.method, "propertyIsEnumerable") or std.mem.eql(u8, m.method, "toString") or std.mem.eql(u8, m.method, "isPrototypeOf") or std.mem.eql(u8, m.method, "__defineGetter__") or std.mem.eql(u8, m.method, "__defineSetter__") or std.mem.eql(u8, m.method, "__lookupGetter__") or std.mem.eql(u8, m.method, "__lookupSetter__")) {
                            var op_args = try evaluateArgs(m.arguments, env);
                            defer op_args.deinit(env.allocator);
                            return try dispatchObjectPrototypeMethod(m.method, value, op_args.items, env);
                        }
                        if (expanded_method_args) |ema| {
                            var ma = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + ema.items.len);
                            defer ma.deinit(env.allocator);
                            try ma.append(env.allocator, value);
                            try ma.appendSlice(env.allocator, ema.items);
                            const arr_builtin = env.getBuiltinObject("Array") orelse return error.UndefinedObject;
                            const method_fn = arr_builtin.getMethod(m.method) orelse {
                                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                    return error.Thrown;
                                };
                                defer env.allocator.free(_msg);
                                _ = throwError(env, "TypeError", .{ .string = _msg });
                                return error.Thrown;
                            };
                            const result = method_fn(ma.items, env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result) {
                                .value => |val| val,
                                .void => .void,
                            };
                        }
                        var stack_buf: [16]ast.Value = undefined;
                        stack_buf[0] = value;
                        const total = 1 + m.arguments.len;
                        if (total <= 16) {
                            for (m.arguments, 0..) |arg, idx| {
                                stack_buf[idx + 1] = try evaluate(arg, env);
                            }
                            const arr_builtin = env.getBuiltinObject("Array") orelse return error.UndefinedObject;
                            const method_fn = arr_builtin.getMethod(m.method) orelse {
                                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                    return error.Thrown;
                                };
                                defer env.allocator.free(_msg);
                                _ = throwError(env, "TypeError", .{ .string = _msg });
                                return error.Thrown;
                            };
                            const result = method_fn(stack_buf[0..total], env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result) {
                                .value => |val| val,
                                .void => .void,
                            };
                        }
                        var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, total);
                        defer method_args.deinit(env.allocator);
                        try method_args.append(env.allocator, value);
                        for (m.arguments) |arg| {
                            const val = try evaluate(arg, env);
                            try method_args.append(env.allocator, val);
                        }
                        const arr_builtin2 = env.getBuiltinObject("Array") orelse return error.UndefinedObject;
                        const method_fn2 = arr_builtin2.getMethod(m.method) orelse {
                            const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                return error.Thrown;
                            };
                            defer env.allocator.free(_msg);
                            _ = throwError(env, "TypeError", .{ .string = _msg });
                            return error.Thrown;
                        };
                        const result2 = method_fn2(method_args.items, env);
                        if (env.throw_hit) return error.Thrown;
                        return switch (result2) {
                            .value => |val| val,
                            .void => .void,
                        };
                    } else if (value == .string) {
                        if (expanded_method_args) |ema| {
                            var ma = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + ema.items.len);
                            defer ma.deinit(env.allocator);
                            try ma.append(env.allocator, value);
                            try ma.appendSlice(env.allocator, ema.items);
                            const str_builtin = env.getBuiltinObject("String") orelse return error.UndefinedObject;
                            const method_fn = str_builtin.getMethod(m.method) orelse {
                                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                    return error.Thrown;
                                };
                                defer env.allocator.free(_msg);
                                _ = throwError(env, "TypeError", .{ .string = _msg });
                                return error.Thrown;
                            };
                            const result = method_fn(ma.items, env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result) {
                                .value => |val| val,
                                .void => .void,
                            };
                        }
                        var stack_buf: [16]ast.Value = undefined;
                        stack_buf[0] = value;
                        const total = 1 + m.arguments.len;
                        if (total <= 16) {
                            for (m.arguments, 0..) |arg, idx| {
                                stack_buf[idx + 1] = try evaluate(arg, env);
                            }
                            const str_builtin = env.getBuiltinObject("String") orelse return error.UndefinedObject;
                            const method_fn = str_builtin.getMethod(m.method) orelse {
                                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                    return error.Thrown;
                                };
                                defer env.allocator.free(_msg);
                                _ = throwError(env, "TypeError", .{ .string = _msg });
                                return error.Thrown;
                            };
                            const result = method_fn(stack_buf[0..total], env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result) {
                                .value => |val| val,
                                .void => .void,
                            };
                        }
                        var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, total);
                        defer method_args.deinit(env.allocator);
                        try method_args.append(env.allocator, value);
                        for (m.arguments) |arg| {
                            const val = try evaluate(arg, env);
                            try method_args.append(env.allocator, val);
                        }
                        const str_builtin2 = env.getBuiltinObject("String") orelse return error.UndefinedObject;
                        const method_fn2 = str_builtin2.getMethod(m.method) orelse {
                            const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                return error.Thrown;
                            };
                            defer env.allocator.free(_msg);
                            _ = throwError(env, "TypeError", .{ .string = _msg });
                            return error.Thrown;
                        };
                        const result2 = method_fn2(method_args.items, env);
                        if (env.throw_hit) return error.Thrown;
                        return switch (result2) {
                            .value => |val| val,
                            .void => .void,
                        };
                    } else if (value == .integer or value == .float) {
                        if (expanded_method_args) |ema| {
                            var ma = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + ema.items.len);
                            defer ma.deinit(env.allocator);
                            try ma.append(env.allocator, value);
                            try ma.appendSlice(env.allocator, ema.items);
                            const num_builtin = env.getBuiltinObject("Number") orelse return error.UndefinedObject;
                            const method_fn = num_builtin.getMethod(m.method) orelse {
                                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                    return error.Thrown;
                                };
                                defer env.allocator.free(_msg);
                                _ = throwError(env, "TypeError", .{ .string = _msg });
                                return error.Thrown;
                            };
                            const result = method_fn(ma.items, env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result) {
                                .value => |val| val,
                                .void => .{ .void = {} },
                            };
                        }
                        var stack_buf: [16]ast.Value = undefined;
                        stack_buf[0] = value;
                        const total = 1 + m.arguments.len;
                        if (total <= 16) {
                            for (m.arguments, 0..) |arg, i| {
                                stack_buf[1 + i] = try evaluate(arg, env);
                            }
                            const num_builtin2 = env.getBuiltinObject("Number") orelse return error.UndefinedObject;
                            const method_fn2 = num_builtin2.getMethod(m.method) orelse {
                                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                    return error.Thrown;
                                };
                                defer env.allocator.free(_msg);
                                _ = throwError(env, "TypeError", .{ .string = _msg });
                                return error.Thrown;
                            };
                            const result2 = method_fn2(stack_buf[0..total], env);
                            if (env.throw_hit) return error.Thrown;
                            return switch (result2) {
                                .value => |val| val,
                                .void => .{ .void = {} },
                            };
                        }
                        var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, total);
                        defer method_args.deinit(env.allocator);
                        try method_args.append(env.allocator, value);
                        for (m.arguments) |arg| {
                            const val = try evaluate(arg, env);
                            try method_args.append(env.allocator, val);
                        }
                        const num_builtin3 = env.getBuiltinObject("Number") orelse return error.UndefinedObject;
                        const method_fn3 = num_builtin3.getMethod(m.method) orelse {
                            const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                return error.Thrown;
                            };
                            defer env.allocator.free(_msg);
                            _ = throwError(env, "TypeError", .{ .string = _msg });
                            return error.Thrown;
                        };
                        const result3 = method_fn3(method_args.items, env);
                        if (env.throw_hit) return error.Thrown;
                        return switch (result3) {
                            .value => |val| val,
                            .void => .{ .void = {} },
                        };
                    } else if (value == .boolean or value == .big_int or value == .symbol) {
                        const wrapper_name: []const u8 = switch (value) {
                            .boolean => "Boolean",
                            .big_int => "BigInt",
                            else => "Symbol",
                        };
                        const method_val = try getWrapperProperty(env, value, wrapper_name, m.method);
                        if (method_val == .void) {
                            const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                return error.Thrown;
                            };
                            defer env.allocator.free(_msg);
                            _ = throwError(env, "TypeError", .{ .string = _msg });
                            return error.Thrown;
                        }
                        if (expanded_method_args) |ema| {
                            return try callFunctionValue(method_val, ema.items, env, value);
                        }
                        var pargs = try evaluateArgs(m.arguments, env);
                        defer pargs.deinit(env.allocator);
                        return try callFunctionValue(method_val, pargs.items, env, value);
                    } else if (value == .iterator) {
                        if (std.mem.eql(u8, m.method, "next")) {
                            return value.iterator.next(env.allocator, &env.arrays, &env.objects);
                        }
                        return .{ .void = {} };
                    } else if (value == .generator) {
                        if (std.mem.eql(u8, m.method, "next")) {
                            value.generator.sent = if (m.arguments.len > 0) try evaluate(m.arguments[0], env) else .{ .void = {} };
                            return try evaluateGeneratorNext(value.generator, env);
                        } else if (std.mem.eql(u8, m.method, "return")) {
                            var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                            defer method_args.deinit(env.allocator);
                            for (m.arguments) |arg| {
                                try method_args.append(env.allocator, try evaluate(arg, env));
                            }
                            return try evaluateGeneratorReturn(value.generator, env, method_args.items);
                        } else if (std.mem.eql(u8, m.method, "throw")) {
                            var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                            defer method_args.deinit(env.allocator);
                            for (m.arguments) |arg| {
                                try method_args.append(env.allocator, try evaluate(arg, env));
                            }
                            return try evaluateGeneratorThrow(value.generator, env, method_args.items);
                        }
                        var helper_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                        defer helper_args.deinit(env.allocator);
                        for (m.arguments) |arg| try helper_args.append(env.allocator, try evaluate(arg, env));
                        return try iteratorMod.callMethod(env, value, m.method, helper_args.items);
                    } else if (typedArrayMod.isManaged(value)) {
                        var typed_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                        defer typed_args.deinit(env.allocator);
                        if (expanded_method_args) |ema| {
                            try typed_args.appendSlice(env.allocator, ema.items);
                        } else {
                            for (m.arguments) |arg| try typed_args.append(env.allocator, try evaluate(arg, env));
                        }
                        if (try typedArrayMod.callMethod(value, m.method, typed_args.items, env)) |result| {
                            if (env.throw_hit) return error.Thrown;
                            return result;
                        }
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    } else if (value == .symbol) {
                        return try callSymbolPrototypeMethod(m.method, value, m.arguments, env);
                    } else if (value == .js_object) {
                        if (objectPrototypeMod.isObjectPrototypeMethodStub(value) != null) {
                            if (std.mem.eql(u8, m.method, "call") or std.mem.eql(u8, m.method, "apply")) {
                                var op_args = if (expanded_method_args) |ema| blk: {
                                    var list = try std.ArrayList(ast.Value).initCapacity(env.allocator, ema.items.len);
                                    try list.appendSlice(env.allocator, ema.items);
                                    break :blk list;
                                } else try evaluateArgs(m.arguments, env);
                                defer op_args.deinit(env.allocator);
                                const this_arg: ast.Value = if (op_args.items.len > 0) op_args.items[0] else .{ .void = {} };
                                var rest = std.ArrayList(ast.Value).initCapacity(env.allocator, 0) catch unreachable;
                                defer rest.deinit(env.allocator);
                                if (std.mem.eql(u8, m.method, "call")) {
                                    if (op_args.items.len > 1) try rest.appendSlice(env.allocator, op_args.items[1..]);
                                } else if (op_args.items.len > 1 and op_args.items[1] == .array) {
                                    for (op_args.items[1].array.elements.items) |item| {
                                        try rest.append(env.allocator, if (item == .hole) .{ .void = {} } else item);
                                    }
                                }
                                return try callFunctionValue(value, rest.items, env, this_arg);
                            }
                        }
                        if (objectPrototypeMod.isBuiltinMethod(value) != null and std.mem.eql(u8, m.method, "toString")) {
                            return try evaluateFunctionPrototypeMethod("toString", value, m.arguments, env);
                        }
                        if (isPrivateName(m.method) and brandGet(env, value.js_object, m.method) == null and value.js_object.prototype != null and brandGet(env, value.js_object.prototype.?, m.method) != null) {
                            // resolved below via the chain walk
                        }
                        const brand_method_val: ?ast.Value = blk: {
                            if (!isPrivateName(m.method)) break :blk null;
                            var bcur: ?*ast.ObjectValue = value.js_object;
                            while (bcur) |o| {
                                if (o.private_brands.get(m.method)) |bv| break :blk bv;
                                bcur = o.prototype;
                            }
                            break :blk null;
                        };
                        if (std.mem.eql(u8, m.method, "hasOwnProperty") or std.mem.eql(u8, m.method, "valueOf") or std.mem.eql(u8, m.method, "propertyIsEnumerable") or std.mem.eql(u8, m.method, "toString") or std.mem.eql(u8, m.method, "isPrototypeOf") or std.mem.eql(u8, m.method, "__defineGetter__") or std.mem.eql(u8, m.method, "__defineSetter__") or std.mem.eql(u8, m.method, "__lookupGetter__") or std.mem.eql(u8, m.method, "__lookupSetter__") or std.mem.eql(u8, m.method, "toLocaleString") or std.mem.eql(u8, m.method, "toString")) {
                            if (findPropertyInChain(value.js_object, m.method) == null and brand_method_val == null) {
                                var op_args = if (expanded_method_args) |ema| blk: {
                                    var list = try std.ArrayList(ast.Value).initCapacity(env.allocator, ema.items.len);
                                    try list.appendSlice(env.allocator, ema.items);
                                    break :blk list;
                                } else try evaluateArgs(m.arguments, env);
                                defer op_args.deinit(env.allocator);
                                return try dispatchObjectPrototypeMethod(m.method, value, op_args.items, env);
                            }
                        }
                        if (findPropertyInChain(value.js_object, m.method) orelse brand_method_val) |method_val| {
                            var actual_method = method_val;
                            if (accessorPart(method_val, "get")) |getter| {
                                actual_method = try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                                if (env.throw_hit) return error.Thrown;
                                if (!isCallableValue(actual_method)) return try throwNotAFunction(env, m);
                            } else if (isAccessorValue(method_val)) {
                                if (expanded_method_args == null) {
                                    var discarded = try evaluateArgs(m.arguments, env);
                                    defer discarded.deinit(env.allocator);
                                }
                                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                                    return error.Thrown;
                                };
                                defer env.allocator.free(_msg);
                                _ = throwError(env, "TypeError", .{ .string = _msg });
                                return error.Thrown;
                            }
                            if (expanded_method_args) |ema| {
                                return try callFunctionValue(actual_method, ema.items, env, value);
                            }
                            var js_args = try evaluateArgs(m.arguments, env);
                            defer js_args.deinit(env.allocator);
                            return try callFunctionValue(actual_method, js_args.items, env, value);
                        }
                        
                        if (expanded_method_args == null) {
                            var discarded = try evaluateArgs(m.arguments, env);
                            defer discarded.deinit(env.allocator);
                        }
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    } else if (value == .function or value == .closure) {
                        const fn_node: *ast.Node = switch (value) {
                            .function => @ptrCast(@alignCast(value.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        if (env.getFunctionProperty(fn_node, m.method)) |method_val| {
                            if (accessorPart(method_val, "get")) |getter| {
                                return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                            }
                            if (isAccessorValue(method_val)) return .{ .void = {} };
                            var fn_args = try evaluateArgs(m.arguments, env);
                            defer fn_args.deinit(env.allocator);
                            return try callFunctionValue(method_val, fn_args.items, env, value);
                        }
                        if (std.mem.eql(u8, m.method, "hasOwnProperty") or std.mem.eql(u8, m.method, "valueOf") or std.mem.eql(u8, m.method, "propertyIsEnumerable") or std.mem.eql(u8, m.method, "toString") or std.mem.eql(u8, m.method, "isPrototypeOf") or std.mem.eql(u8, m.method, "__defineGetter__") or std.mem.eql(u8, m.method, "__defineSetter__") or std.mem.eql(u8, m.method, "__lookupGetter__") or std.mem.eql(u8, m.method, "__lookupSetter__")) {
                            var op_args = try evaluateArgs(m.arguments, env);
                            defer op_args.deinit(env.allocator);
                            return try dispatchObjectPrototypeMethod(m.method, value, op_args.items, env);
                        }
                        if (expanded_method_args == null) {
                            var discarded = try evaluateArgs(m.arguments, env);
                            defer discarded.deinit(env.allocator);
                        }
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    }
                }

                const builtin_obj = env.getBuiltinObject(obj_name) orelse {
                    return error.UndefinedObject;
                };
                const method = builtin_obj.getStaticMethod(m.method) orelse {
                    const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                        _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                        return error.Thrown;
                    };
                    defer env.allocator.free(_msg);
                    _ = throwError(env, "TypeError", .{ .string = _msg });
                    return error.Thrown;
                };
                if (expanded_method_args) |ema| {
                    const result = method(ema.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .void,
                    };
                }
                var stack_buf2: [16]ast.Value = undefined;
                const total2 = m.arguments.len;
                if (total2 <= 16) {
                    for (m.arguments, 0..) |arg, idx| {
                        stack_buf2[idx] = try evaluate(arg, env);
                    }
                    const result = method(stack_buf2[0..total2], env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .void,
                    };
                }
                var args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 0);
                defer args.deinit(env.allocator);
                for (m.arguments) |arg| {
                    const val = try evaluate(arg, env);
                    try args.append(env.allocator, val);
                }
                const result = method(args.items, env);
                args.clearAndFree(env.allocator);
                if (env.throw_hit) return error.Thrown;
                return switch (result) {
                    .value => |val| val,
                    .void => .void,
                };
            }

            const value = try evaluate(m.object, env);
            if (value == .void or value == .null) {
                const _msg = std.fmt.allocPrint(env.allocator, "Cannot read properties of {s} (reading '{s}')", .{
                    if (value == .null) "null" else "undefined",
                    m.method,
                }) catch {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot read property of null or undefined" });
                    return error.Thrown;
                };
                defer env.allocator.free(_msg);
                _ = throwError(env, "TypeError", .{ .string = _msg });
                return error.Thrown;
            }
            if (proxyMod.isProxy(value)) {
                const method_val = try proxyGet(env, value, m.method, value);
                if (expanded_method_args) |ema| {
                    return try callFunctionValue(method_val, ema.items, env, value);
                }
                var proxy_method_args = try evaluateArgs(m.arguments, env);
                defer proxy_method_args.deinit(env.allocator);
                return try callFunctionValue(method_val, proxy_method_args.items, env, value);
            }
            if (typedArrayMod.isManaged(value)) {
                var owned_args: ?std.ArrayList(ast.Value) = null;
                defer if (owned_args) |*owned| owned.deinit(env.allocator);
                const call_args: []ast.Value = if (expanded_method_args) |ema| ema.items else blk: {
                    owned_args = try evaluateArgs(m.arguments, env);
                    break :blk owned_args.?.items;
                };
                if (try typedArrayMod.callMethod(value, m.method, call_args, env)) |result| {
                    if (env.throw_hit) return error.Thrown;
                    return result;
                }
                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                    return error.Thrown;
                };
                defer env.allocator.free(_msg);
                _ = throwError(env, "TypeError", .{ .string = _msg });
                return error.Thrown;
            }
            if (value == .array) {
                if (std.mem.eql(u8, m.method, "hasOwnProperty") or std.mem.eql(u8, m.method, "valueOf") or std.mem.eql(u8, m.method, "propertyIsEnumerable") or std.mem.eql(u8, m.method, "toString") or std.mem.eql(u8, m.method, "isPrototypeOf") or std.mem.eql(u8, m.method, "__defineGetter__") or std.mem.eql(u8, m.method, "__defineSetter__") or std.mem.eql(u8, m.method, "__lookupGetter__") or std.mem.eql(u8, m.method, "__lookupSetter__")) {
                    var op_args = try evaluateArgs(m.arguments, env);
                    defer op_args.deinit(env.allocator);
                    return try dispatchObjectPrototypeMethod(m.method, value, op_args.items, env);
                }
                if (expanded_method_args) |ema| {
                    var ma = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + ema.items.len);
                    defer ma.deinit(env.allocator);
                    try ma.append(env.allocator, value);
                    try ma.appendSlice(env.allocator, ema.items);
                    const arr_obj = env.getBuiltinObject("Array") orelse return error.UndefinedObject;
                    const method_fn = arr_obj.getMethod(m.method) orelse {
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    };
                    const result = method_fn(ma.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .void,
                    };
                }
                var stack_buf3: [16]ast.Value = undefined;
                stack_buf3[0] = value;
                const total3 = 1 + m.arguments.len;
                if (total3 <= 16) {
                    for (m.arguments, 0..) |arg, idx| {
                        stack_buf3[idx + 1] = try evaluate(arg, env);
                    }
                    const arr_obj3 = env.getBuiltinObject("Array") orelse return error.UndefinedObject;
                    const method_fn3 = arr_obj3.getMethod(m.method) orelse {
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    };
                    const result3 = method_fn3(stack_buf3[0..total3], env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result3) {
                        .value => |val| val,
                        .void => .void,
                    };
                }
                var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, total3);
                defer method_args.deinit(env.allocator);
                try method_args.append(env.allocator, value);
                for (m.arguments) |arg| {
                    const val = try evaluate(arg, env);
                    try method_args.append(env.allocator, val);
                }
                const arr_obj4 = env.getBuiltinObject("Array") orelse return error.UndefinedObject;
                const method_fn4 = arr_obj4.getMethod(m.method) orelse {
                    const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                        _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                        return error.Thrown;
                    };
                    defer env.allocator.free(_msg);
                    _ = throwError(env, "TypeError", .{ .string = _msg });
                    return error.Thrown;
                };
                const result4 = method_fn4(method_args.items, env);
                if (env.throw_hit) return error.Thrown;
                return switch (result4) {
                    .value => |val| val,
                    .void => .void,
                };
            } else if (value == .iterator) {
                if (std.mem.eql(u8, m.method, "next")) {
                    return value.iterator.next(env.allocator, &env.arrays, &env.objects);
                }
                var helper_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                defer helper_args.deinit(env.allocator);
                for (m.arguments) |arg| try helper_args.append(env.allocator, try evaluate(arg, env));
                return try iteratorMod.callMethod(env, value, m.method, helper_args.items);
            } else if (value == .regexp) {
                return try callRegExpMethod(value, m.method, m.arguments, env);
            } else if (value == .generator) {
                if (std.mem.eql(u8, m.method, "next")) {
                    value.generator.sent = if (m.arguments.len > 0) try evaluate(m.arguments[0], env) else .{ .void = {} };
                    return try evaluateGeneratorNext(value.generator, env);
                } else if (std.mem.eql(u8, m.method, "return")) {
                    var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                    defer method_args.deinit(env.allocator);
                    for (m.arguments) |arg| {
                        try method_args.append(env.allocator, try evaluate(arg, env));
                    }
                    return try evaluateGeneratorReturn(value.generator, env, method_args.items);
                } else if (std.mem.eql(u8, m.method, "throw")) {
                    var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                    defer method_args.deinit(env.allocator);
                    for (m.arguments) |arg| {
                        try method_args.append(env.allocator, try evaluate(arg, env));
                    }
                    return try evaluateGeneratorThrow(value.generator, env, method_args.items);
                }
                var helper_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                defer helper_args.deinit(env.allocator);
                for (m.arguments) |arg| try helper_args.append(env.allocator, try evaluate(arg, env));
                return try iteratorMod.callMethod(env, value, m.method, helper_args.items);
            } else if (value == .symbol) {
                return try callSymbolPrototypeMethod(m.method, value, m.arguments, env);
            } else if (value == .js_object) {
                if (objectPrototypeMod.isObjectPrototypeMethodStub(value) != null) {
                    if (std.mem.eql(u8, m.method, "call") or std.mem.eql(u8, m.method, "apply")) {
                        var op_args = if (expanded_method_args) |ema| blk: {
                            var list = try std.ArrayList(ast.Value).initCapacity(env.allocator, ema.items.len);
                            try list.appendSlice(env.allocator, ema.items);
                            break :blk list;
                        } else try evaluateArgs(m.arguments, env);
                        defer op_args.deinit(env.allocator);
                        const this_arg: ast.Value = if (op_args.items.len > 0) op_args.items[0] else .{ .void = {} };
                        var rest = std.ArrayList(ast.Value).initCapacity(env.allocator, 0) catch unreachable;
                        defer rest.deinit(env.allocator);
                        if (std.mem.eql(u8, m.method, "call")) {
                            if (op_args.items.len > 1) try rest.appendSlice(env.allocator, op_args.items[1..]);
                        } else if (op_args.items.len > 1 and op_args.items[1] == .array) {
                            for (op_args.items[1].array.elements.items) |item| {
                                try rest.append(env.allocator, if (item == .hole) .{ .void = {} } else item);
                            }
                        }
                        return try callFunctionValue(value, rest.items, env, this_arg);
                    }
                }
                if (findPropertyInChain(value.js_object, m.method)) |method_val| {
                    if (accessorPart(method_val, "get")) |getter| {
                        const resolved = try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                        if (env.throw_hit) return error.Thrown;
                        if (!isCallableValue(resolved)) return try throwNotAFunction(env, m);
                        var js_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                        defer js_args.deinit(env.allocator);
                        for (m.arguments) |arg| {
                            try js_args.append(env.allocator, try evaluate(arg, env));
                        }
                        return try callFunctionValue(resolved, js_args.items, env, value);
                    }
                    if (isAccessorValue(method_val)) return .{ .void = {} };
                    var js_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, m.arguments.len);
                    defer js_args.deinit(env.allocator);
                    for (m.arguments) |arg| {
                        try js_args.append(env.allocator, try evaluate(arg, env));
                    }
                    return try callFunctionValue(method_val, js_args.items, env, value);
                }
                return .{ .void = {} };
            } else if (value == .object) {
                const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(value.object));
                const method = bObjPtr.getStaticMethod(m.method) orelse {
                    const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                        _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                        return error.Thrown;
                    };
                    defer env.allocator.free(_msg);
                    _ = throwError(env, "TypeError", .{ .string = _msg });
                    return error.Thrown;
                };
                var stack_buf4: [16]ast.Value = undefined;
                var args4: []ast.Value = &[_]ast.Value{};
                if (m.arguments.len > 0) {
                    if (m.arguments.len <= 16) {
                        for (m.arguments, 0..) |arg, idx| {
                            stack_buf4[idx] = try evaluate(arg, env);
                        }
                        args4 = stack_buf4[0..m.arguments.len];
                    }
                }
                const result4 = method(args4, env);
                if (env.throw_hit) return error.Thrown;
                return switch (result4) {
                    .value => |val| val,
                    .void => .void,
                };
            } else if (value == .integer or value == .float) {
                const num_builtin = env.getBuiltinObject("Number") orelse return error.UndefinedObject;
                const method_fn = num_builtin.getMethod(m.method) orelse {
                    const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                        _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                        return error.Thrown;
                    };
                    defer env.allocator.free(_msg);
                    _ = throwError(env, "TypeError", .{ .string = _msg });
                    return error.Thrown;
                };
                var num_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + m.arguments.len);
                defer num_args.deinit(env.allocator);
                try num_args.append(env.allocator, value);
                if (expanded_method_args) |ema| {
                    try num_args.appendSlice(env.allocator, ema.items);
                } else {
                    for (m.arguments) |arg| try num_args.append(env.allocator, try evaluate(arg, env));
                }
                const num_result = method_fn(num_args.items, env);
                if (env.throw_hit) return error.Thrown;
                return switch (num_result) {
                    .value => |val| val,
                    .void => .{ .void = {} },
                };
            } else if (value == .string) {
                if (expanded_method_args) |ema| {
                    var ma = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + ema.items.len);
                    defer ma.deinit(env.allocator);
                    try ma.append(env.allocator, value);
                    try ma.appendSlice(env.allocator, ema.items);
                    const str_builtin = env.getBuiltinObject("String") orelse return error.UndefinedObject;
                    const method_fn = str_builtin.getMethod(m.method) orelse {
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    };
                    const result = method_fn(ma.items, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |val| val,
                        .void => .void,
                    };
                }
                var stack_buf5: [16]ast.Value = undefined;
                stack_buf5[0] = value;
                const total5 = 1 + m.arguments.len;
                if (total5 <= 16) {
                    for (m.arguments, 0..) |arg, idx| {
                        stack_buf5[idx + 1] = try evaluate(arg, env);
                    }
                    const str_builtin = env.getBuiltinObject("String") orelse return error.UndefinedObject;
                    const method_fn = str_builtin.getMethod(m.method) orelse {
                        const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                            _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                            return error.Thrown;
                        };
                        defer env.allocator.free(_msg);
                        _ = throwError(env, "TypeError", .{ .string = _msg });
                        return error.Thrown;
                    };
                    const result5 = method_fn(stack_buf5[0..total5], env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result5) {
                        .value => |val| val,
                        .void => .void,
                    };
                }
                var method_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, total5);
                defer method_args.deinit(env.allocator);
                try method_args.append(env.allocator, value);
                for (m.arguments) |arg| {
                    const val = try evaluate(arg, env);
                    try method_args.append(env.allocator, val);
                }
                const str_builtin2 = env.getBuiltinObject("String") orelse return error.UndefinedObject;
                const method_fn2 = str_builtin2.getMethod(m.method) orelse {
                    const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                        _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                        return error.Thrown;
                    };
                    defer env.allocator.free(_msg);
                    _ = throwError(env, "TypeError", .{ .string = _msg });
                    return error.Thrown;
                };
                const result5 = method_fn2(method_args.items, env);
                if (env.throw_hit) return error.Thrown;
                return switch (result5) {
                    .value => |val| val,
                    .void => .void,
                };
            } else if (value == .closure or value == .function) {
                // Method call on a function value: look the method up as
                // an own property of the function first (e.g.
                // `assert.deepEqual._compare(...)`), then
                // Function.prototype methods. The receiver itself is
                // never the method.
                const fn_node: *ast.Node = switch (value) {
                    .function => @ptrCast(@alignCast(value.function)),
                    .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                    else => unreachable,
                };
                if (env.getFunctionProperty(fn_node, m.method)) |method_val| {
                    if (accessorPart(method_val, "get")) |getter| {
                        const actual = try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                        if (env.throw_hit) return error.Thrown;
                        if (!isCallableValue(actual)) return try throwNotAFunction(env, m);
                        var getter_args = if (expanded_method_args) |ema| ema else try evaluateArgs(m.arguments, env);
                        defer if (expanded_method_args == null) getter_args.deinit(env.allocator);
                        return try callFunctionValue(actual, getter_args.items, env, value);
                    }
                    if (isAccessorValue(method_val)) return try throwNotAFunction(env, m);
                    var own_args = if (expanded_method_args) |ema| ema else try evaluateArgs(m.arguments, env);
                    defer if (expanded_method_args == null) own_args.deinit(env.allocator);
                    return try callFunctionValue(method_val, own_args.items, env, value);
                }
                if (isFunctionProtoMethod(m.method)) {
                    if (functionProtoHasMethod(env, fn_node, m.method)) {
                        return try evaluateFunctionPrototypeMethod(m.method, value, m.arguments, env);
                    }
                }
                return try throwNotAFunction(env, m);
            } else {
                if (expanded_method_args == null) {
                    var discarded = try evaluateArgs(m.arguments, env);
                    defer discarded.deinit(env.allocator);
                }
                const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
                    _ = throwError(env, "TypeError", .{ .string = "is not a function" });
                    return error.Thrown;
                };
                defer env.allocator.free(_msg);
                _ = throwError(env, "TypeError", .{ .string = _msg });
                return error.Thrown;
            }
        },
        .ImportStatement => |i| {
            const cache_key = loadModule(env, i.module_path) catch {
                const message = try std.fmt.allocPrint(env.allocator, "Cannot find module '{s}'", .{i.module_path});
                defer env.allocator.free(message);
                _ = throwError(env, "Error", .{ .string = message });
                return error.Thrown;
            };
            const root = env.root();
            const entry = root.module_cache.get(cache_key) orelse {
                _ = throwError(env, "Error", .{ .string = "Module failed to load" });
                return error.Thrown;
            };

            if (i.namespace) |namespace_name| {
                const namespace = try buildModuleNamespace(env, &entry.exports);
                try env.setVar(namespace_name, namespace);
            }

            if (i.named_bindings) |bindings| {
                for (bindings) |binding| {
                    const export_name = binding.name;
                    const local_name = binding.alias orelse binding.name;
                    const val = entry.exports.get(export_name) orelse {
                        const message = try std.fmt.allocPrint(env.allocator, "The requested module '{s}' does not provide an export named '{s}'", .{ i.module_path, export_name });
                        defer env.allocator.free(message);
                        _ = throwError(env, "SyntaxError", .{ .string = message });
                        return error.Thrown;
                    };
                    try env.setVar(local_name, val);
                    if (entry.functions.get(export_name)) |func_node| {
                        try env.setFunction(local_name, func_node);
                    }
                }
            }

            if (i.default_binding) |db| {
                const val = entry.exports.get("default") orelse {
                    const message = try std.fmt.allocPrint(env.allocator, "The requested module '{s}' does not provide a default export", .{i.module_path});
                    defer env.allocator.free(message);
                    _ = throwError(env, "SyntaxError", .{ .string = message });
                    return error.Thrown;
                };
                try env.setVar(db, val);
                if (entry.functions.get("default")) |func_node| {
                    try env.setFunction(db, func_node);
                }
            }

            return .{ .float = 0.0 };
        },
        .ExportStatement => |e| {
            if (e.from_module) |specifier| {
                const cache_key = loadModule(env, specifier) catch {
                    const message = try std.fmt.allocPrint(env.allocator, "Cannot find module '{s}'", .{specifier});
                    defer env.allocator.free(message);
                    _ = throwError(env, "Error", .{ .string = message });
                    return error.Thrown;
                };
                const entry = env.root().module_cache.get(cache_key) orelse return error.ModuleNotFound;
                if (e.export_all) {
                    var it = entry.exports.iterator();
                    while (it.next()) |item| {
                        if (std.mem.eql(u8, item.key_ptr.*, "default")) continue;
                        try env.exports.put(item.key_ptr.*, item.value_ptr.*);
                    }
                }
                if (e.namespace_export) |namespace_name| {
                    const namespace = try buildModuleNamespace(env, &entry.exports);
                    try env.exports.put(namespace_name, namespace);
                }
                if (e.named_exports) |names| {
                    for (names) |name| {
                        const value = entry.exports.get(name.local) orelse {
                            const message = try std.fmt.allocPrint(env.allocator, "The requested module '{s}' does not provide an export named '{s}'", .{ specifier, name.local });
                            defer env.allocator.free(message);
                            _ = throwError(env, "SyntaxError", .{ .string = message });
                            return error.Thrown;
                        };
                        try env.exports.put(name.exported, value);
                    }
                }
                return .{ .void = {} };
            }

            if (e.named_exports) |names| {
                for (names) |name| {
                    var value = env.get(name.local);
                    if (value == null) {
                        if (env.getFunction(name.local)) |function_node| value = .{ .function = @ptrCast(function_node) };
                    }
                    if (value) |v| {
                        try env.exports.put(name.exported, v);
                    } else {
                        const message = try std.fmt.allocPrint(env.allocator, "Exported binding '{s}' is not defined", .{name.local});
                        defer env.allocator.free(message);
                        _ = throwError(env, "ReferenceError", .{ .string = message });
                        return error.Thrown;
                    }
                }
                return .{ .void = {} };
            }

            const result = try evaluate(e.declaration, env);
            const decl_name: ?[]const u8 = switch (e.declaration.*) {
                .ConstantDeclaration => |c| c.name,
                .VariableDeclaration => |v| v.name,
                .LetDeclaration => |v| v.name,
                .FunctionDeclaration => |f| f.name,
                else => null,
            };

            if (e.is_default) {
                if (decl_name) |n| {
                    if (env.get(n)) |v| {
                        try env.exports.put("default", v);
                    } else {
                        try env.exports.put("default", result);
                    }
                } else {
                    try env.exports.put("default", result);
                }
            }

            if (!e.is_default) {
                if (decl_name) |n| {
                    if (env.get(n)) |v| {
                        try env.exports.put(n, v);
                    } else if (env.getFunction(n)) |_| {
                        try env.exports.put(n, result);
                    } else {
                        return error.ExportNotFound;
                    }
                }
            }

            return result;
        },
        .SpreadExpression => {
            // SpreadExpression should only appear inside array/object literals and function call arguments.
            // It should never be evaluated as a standalone expression.
            return error.UnexpectedSpreadExpression;
        },
        .Elision => {
            // Elision should only appear inside array literals.
            return error.UnexpectedElision;
        },
        .CommaExpression => |c| {
            var result: ast.Value = .{ .float = 0.0 };
            for (c.expressions) |e| {
                result = try evaluate(e, env);
                // Debug: log intermediate results
                // std.debug.print("comma expr: {}\n", .{result});
            }
            return result;
        },
    }
}

// ============================================================================
// Tests
// ============================================================================

const Lexer = @import("lexer.zig").Lexer;
const Parser = @import("parser.zig").Parser;

fn callRegExpMethod(recv: ast.Value, method: []const u8, arg_nodes: []*ast.Node, env: *Environment) anyerror!ast.Value {
    // Own properties shadow prototype methods (including a user
    // `exec`): GetMethod semantics.
    if (regexpMod.hasOwn(recv.regexp, method)) {
        const mv_opt = try regexpMod.getOwnPropertyEnv(env, recv.regexp, method);
        const mv: ast.Value = mv_opt orelse .{ .void = {} };
        if (!isCallableValue(mv)) {
            _ = throwError(env, "TypeError", .{ .string = "RegExp method is not callable" });
            return error.Thrown;
        }
        var own_args = try evaluateArgs(arg_nodes, env);
        defer own_args.deinit(env.allocator);
        return try callFunctionValue(mv, own_args.items, env, recv);
    }
    // Object.prototype helpers resolve through the prototype chain.
    if (std.mem.eql(u8, method, "hasOwnProperty") or std.mem.eql(u8, method, "propertyIsEnumerable") or
        std.mem.eql(u8, method, "isPrototypeOf") or std.mem.eql(u8, method, "valueOf") or std.mem.eql(u8, method, "toString") or
        std.mem.eql(u8, method, "__defineGetter__") or std.mem.eql(u8, method, "__defineSetter__") or
        std.mem.eql(u8, method, "__lookupGetter__") or std.mem.eql(u8, method, "__lookupSetter__") or std.mem.eql(u8, method, "toLocaleString"))
    {
        var op_args = try evaluateArgs(arg_nodes, env);
        defer op_args.deinit(env.allocator);
        return try dispatchObjectPrototypeMethod(method, recv, op_args.items, env);
    }
    // Prototype-chain methods (including subclass overrides and methods
    // added to RegExp.prototype) shadow the intrinsic table: resolve
    // through [[Get]] first and only dispatch builtin when the resolved
    // value is the intrinsic stub itself.
    const mv = try regexpMod.getPropertyEnv(env, recv.regexp, method);
    if (isCallableValue(mv) and !regexpMod.isBuiltinMethodStub(mv, method)) {
        var pargs = try evaluateArgs(arg_nodes, env);
        defer pargs.deinit(env.allocator);
        return try callFunctionValue(mv, pargs.items, env, recv);
    }
    const builtin_obj = env.getBuiltinObject("RegExp") orelse return .{ .void = {} };
    const method_fn = builtin_obj.getMethod(method) orelse return .{ .void = {} };
    var args = try std.ArrayList(ast.Value).initCapacity(env.allocator, 1 + arg_nodes.len);
    defer args.deinit(env.allocator);
    try args.append(env.allocator, recv);
    for (arg_nodes) |arg| {
        try args.append(env.allocator, try evaluate(arg, env));
    }
    const result = method_fn(args.items, env);
    if (env.throw_hit) return error.Thrown;
    return switch (result) {
        .value => |val| val,
        .void => .{ .void = {} },
    };
}

fn parseAndEvaluate(source: []const u8, env_: *Environment) !ast.Value {
    var lexer = Lexer.init(source);
    var parser = try Parser.init(&lexer, env_.allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();
    return try evaluate(node, env_);
}

fn parseAndEvaluateProgram(source: []const u8, env_: *Environment) !ast.Value {
    var lexer = Lexer.init(source);
    var parser = try Parser.init(&lexer, env_.allocator);
    defer parser.deinit();
    const statements = try parser.parseProgram();
    var result: ast.Value = .{ .float = 0.0 };
    for (statements) |stmt| {
        result = try evaluate(stmt, env_);
    }
    return result;
}

/// Evaluate a whole program and drain Promise reactions before releasing the
/// parser arena, because queued callbacks still reference its AST nodes.
fn parseEvaluateAndDrain(source: []const u8, env_: *Environment) !void {
    var lexer = Lexer.init(source);
    var parser = try Parser.init(&lexer, env_.allocator);
    defer parser.deinit();
    const statements = try parser.parseProgram();
    for (statements) |stmt| {
        _ = try evaluate(stmt, env_);
    }
    drainPromiseJobs(env_);
}

pub fn functionLengthValue(node: *ast.Node) ast.Value {
    var params: []const []const u8 = &.{};
    var defaults: []const ?*ast.Node = &.{};
    switch (node.*) {
        .FunctionDeclaration => |f| {
            params = f.parameters;
            defaults = f.param_defaults;
        },
        .ArrowFunction => |f| {
            params = f.parameters;
            defaults = f.param_defaults;
        },
        .GeneratorDeclaration => |f| {
            params = f.parameters;
            defaults = f.param_defaults;
        },
        else => {},
    }
    var count: usize = 0;
    while (count < params.len) : (count += 1) {
        if (count < defaults.len and defaults[count] != null) break;
    }
    return .{ .integer = @intCast(count) };
}

fn resolveArgumentIn(
    idx: usize,
    args: []ast.Value,
    param_defaults: []?*ast.Node,
    func_env: *Environment,
) anyerror!ast.Value {
    if (idx < args.len and args[idx] != .void) return args[idx];
    if (idx < param_defaults.len) {
        if (param_defaults[idx]) |expr| return try evaluate(expr, func_env);
    }
    return .{ .void = {} };
}

fn setSuperProperty(env: *Environment, key: []const u8, value: ast.Value) anyerror!void {
    const parent = env.get("@@super") orelse {
        _ = throwError(env, "TypeError", .{ .string = "Cannot set super property" });
        return error.Thrown;
    };
    if (parent == .void or parent == .null) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot convert undefined or null to object" });
        return error.Thrown;
    }
    const receiver = env.get("this") orelse parent;
    if (receiver == .js_object) {
        try receiver.js_object.properties.put(key, value);
        return;
    }
    if (receiver == .function or receiver == .closure) {
        const fn_node: *ast.Node = switch (receiver) {
            .function => @ptrCast(@alignCast(receiver.function)),
            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
            else => unreachable,
        };
        try env.setFunctionProperty(fn_node, key, value);
        return;
    }
    _ = throwError(env, "TypeError", .{ .string = "Cannot set super property" });
    return error.Thrown;
}

fn getSuperProperty(env: *Environment, key: []const u8) anyerror!ast.Value {
    const parent = env.get("@@super") orelse return .{ .void = {} };
    const this_val: ast.Value = env.get("this") orelse .{ .void = {} };
    var target = classPrototypeOf(parent) orelse return .{ .void = {} };
    if (this_val == .js_object and this_val.js_object.slotGet("@@class") != null) {
        target = parent.js_object;
    }
    var cur: ?*ast.ObjectValue = target;
    while (cur) |o| {
        if (o.properties.get(key)) |v| {
            if (accessorPart(v, "get")) |getter| {
                return try callFunctionValue(getter, &[_]ast.Value{}, env, this_val);
            }
            if (isAccessorValue(v)) return .{ .void = {} };
            return v;
        }
        cur = o.prototype;
    }
    return .{ .void = {} };
}

fn isPrivateName(name: []const u8) bool {
    return name.len > 1 and name[0] == '#';
}

fn brandGet(env: *Environment, target: *ast.ObjectValue, name: []const u8) ?ast.Value {
    _ = env;
    return target.brandGet(name);
}

fn brandSet(env: *Environment, target: *ast.ObjectValue, name: []const u8, value: ast.Value) !void {
    _ = env;
    try target.brandSet(name, value);
}

fn brandHas(env: *Environment, target: *ast.ObjectValue, name: []const u8) bool {
    _ = env;
    return target.brandHas(name);
}

fn throwNoPrivateBrand(env: *Environment, name: []const u8) bool {
    const parts = [_][]const u8{ "Cannot read private member ", name, " from an object whose class did not declare it" };
    var buf: [256]u8 = undefined;
    var len: usize = 0;
    for (parts) |p| {
        if (len + p.len > buf.len) break;
        @memcpy(buf[len .. len + p.len], p);
        len += p.len;
    }
    _ = throwError(env, "TypeError", .{ .string = buf[0..len] });
    return true;
}

fn findPropertyInChain(obj: *ast.ObjectValue, key: []const u8) ?ast.Value {
    var cur: ?*ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get(key)) |v| return v;
        cur = o.prototype;
    }
    return null;
}

fn classPrototypeOf(class_val: ast.Value) ?*ast.ObjectValue {
    if (class_val != .js_object) return null;
    const proto = class_val.js_object.properties.get("prototype") orelse return null;
    if (proto != .js_object) return null;
    return proto.js_object;
}

fn classPrototypeOfEnv(env: *Environment, class_val: ast.Value) ?*ast.ObjectValue {
    return switch (class_val) {
        .js_object => classPrototypeOf(class_val),
        .object => |obj| blk: {
            const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj));
            break :blk if (env.isExplicitBuiltinPrototype(impl.name)) env.getBuiltinPrototype(impl.name) else null;
        },
        else => null,
    };
}

fn classConstructorOf(class_val: ast.Value) ?ast.Value {
    if (class_val != .js_object) return null;
    return class_val.js_object.slotGet("@@ctor");
}

fn classNodeOf(class_val: ast.Value) ?*ast.Node {
    if (class_val != .js_object) return null;
    const node_val = class_val.js_object.slotGet("@@class_node") orelse return null;
    if (node_val != .function) return null;
    return @ptrCast(@alignCast(node_val.function));
}

fn classScopeOf(class_val: ast.Value) ?*Environment {
    if (class_val != .js_object) return null;
    const scope_val = class_val.js_object.slotGet("@@scope") orelse return null;
    if (scope_val != .function) return null;
    return @ptrCast(@alignCast(scope_val.function));
}

fn initClassFields(env: *Environment, class_val: ast.Value, instance: ast.Value) anyerror!void {
    const node = classNodeOf(class_val) orelse return;
    if (node.* != .ClassDeclaration and node.* != .ClassExpression) return;
    const fields = switch (node.*) {
        .ClassDeclaration => |c| c.fields,
        .ClassExpression => |c| c.fields,
        else => unreachable,
    };
    if (fields.len == 0) return;
    const scope = classScopeOf(class_val) orelse env;
    const field_env = try Environment.initBlockHeap(env.allocator, scope);
    defer if (!field_env.captured) {
        field_env.deinit();
        env.allocator.destroy(field_env);
    };
    field_env.in_field_initializer = true;
    try field_env.set("this", instance);
    for (fields) |field| {
        if (field.is_static) continue;
        const value: ast.Value = if (field.value) |expr| blk: {
            const v = evaluate(expr, field_env) catch |err| {
                if (field_env.throw_hit) {
                    env.throw_hit = true;
                    env.throw_value = field_env.throw_value;
                    field_env.throw_hit = false;
                    field_env.throw_value = .{ .void = {} };
                }
                return err;
            };
            if (field_env.throw_hit) {
                env.throw_hit = true;
                env.throw_value = field_env.throw_value;
                field_env.throw_hit = false;
                field_env.throw_value = .{ .void = {} };
                return error.Thrown;
            }
            break :blk v;
        } else .{ .void = {} };
        const fname: []const u8 = if (field.key_expr) |ke| try ocKeyString(try evaluate(ke, scope), env) else field.name;
        if (isPrivateName(fname)) {
            try brandSet(env, instance.js_object, fname, value);
        } else {
            try instance.js_object.properties.put(fname, value);
        }
    }
}

fn invokeClassConstructor(ctor: ast.Value, args: []ast.Value, env: *Environment, instance: ast.Value) anyerror!ast.Value {
    if (ctor != .closure) return callFunctionValue(ctor, args, env, instance);
    const scope: *Environment = @ptrCast(@alignCast(ctor.closure.env));
    const node: *ast.Node = @ptrCast(@alignCast(ctor.closure.func_node));
    if (node.* != .FunctionDeclaration) return callFunctionValue(ctor, args, env, instance);
    const func = node.FunctionDeclaration;
    const func_env = try Environment.initHeap(env.allocator, scope);
    defer if (!func_env.captured) {
        func_env.deinit();
        env.allocator.destroy(func_env);
    };
    try func_env.set("this", instance);
    for (func.parameters, 0..) |param, idx| {
        try func_env.set(param, try resolveArgumentIn(idx, args, func.param_defaults, func_env));
    }
    try bindRestArguments(func_env, func.parameters, func.rest_param, args);
    try bindArgumentsObject(func_env, func.parameters, func.rest_param, args);
    if (func.body.* == .BlockStatement) predeclareLexicals(func_env, func.body.BlockStatement.statements);
    const result = evaluate(func.body, func_env) catch |err| {
        if (func_env.throw_hit) {
            env.throw_hit = true;
            env.throw_value = func_env.throw_value;
        }
        return err;
    };
    if (!func_env.return_hit) return func_env.get("this") orelse instance;
    return switch (result) {
        .js_object, .array, .function, .closure, .generator, .regexp, .iterator, .array_iterator, .symbol, .object => result,
        else => instance,
    };
}

fn constructClass(env: *Environment, class_val: ast.Value, args: []ast.Value) anyerror!ast.Value {
    const proto = classPrototypeOfEnv(env, class_val) orelse return error.NotAConstructor;
    const instance_obj = try ast.ObjectValue.init(env.allocator);
    instance_obj.prototype = proto;
    try env.objects.append(env.allocator, instance_obj);
    const instance = ast.Value{ .js_object = instance_obj };

    const parent = class_val.js_object.slotGet("@@super");
    if (parent) |parent_val| {
        if (parent_val == .js_object) try initClassFields(env, parent_val, instance);
    }
    try initClassFields(env, class_val, instance);

    if (classConstructorOf(class_val)) |ctor| {
        return try invokeClassConstructor(ctor, args, env, instance);
    }

    if (parent) |parent_val| {
        if (classConstructorOf(parent_val)) |parent_ctor| {
            const result = try callFunctionValue(parent_ctor, args, env, instance);
            if (isObjectValue(result)) return result;
        } else if (parent_val == .object) {
            // Implicit `super(...)` when the base is a builtin constructor:
            // adopt the object it returns (Array → array internals, …).
            const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(parent_val.object));
            // `class X extends Iterator`: the abstract base accepts the
            // derived new.target and returns the instance unchanged.
            if (std.mem.eql(u8, impl.name, "Iterator")) return instance;
            if ((env.getBuiltin(impl.name) orelse impl.getMethod("constructor"))) |builtin_fn| {
                env.throw_hit = false;
                const res = builtin_fn(args, env);
                if (env.throw_hit) return error.Thrown;
                if (res == .value and isObjectValue(res.value)) {
                    const adopted = res.value;
                    switch (adopted) {
                        .array => |arr| {
                            arr.prototype = proto;
                            arr.prototype_set = true;
                        },
                        .js_object => |o| o.prototype = proto,
                        .regexp => |re| {
                            re.prototype = proto;
                            re.prototype_set = true;
                        },
                        else => {},
                    }
                    return adopted;
                }
            }
        }
    }
    return instance;
}

fn putClassAccessor(env: *Environment, target: *ast.ObjectValue, name: []const u8, kind: ast.ClassMethodKind, method: ast.Value) !void {
    var accessor: *ast.ObjectValue = undefined;
    if (target.properties.get(name)) |existing| {
        if (isAccessorValue(existing)) {
            accessor = existing.js_object;
        } else {
            accessor = try ast.ObjectValue.init(env.allocator);
            try env.objects.append(env.allocator, accessor);
            try accessor.slotSet("@@native", .{ .string = "Accessor" });
            try target.properties.put(name, .{ .js_object = accessor });
        }
    } else {
        accessor = try ast.ObjectValue.init(env.allocator);
        try env.objects.append(env.allocator, accessor);
        try accessor.slotSet("@@native", .{ .string = "Accessor" });
        try target.properties.put(name, .{ .js_object = accessor });
    }
    const key = if (kind == .get) "get" else "set";
    try accessor.properties.put(key, method);
}

fn createClassValue(
    env: *Environment,
    node: *ast.Node,
    name: []const u8,
    superclass: ?*ast.Node,
    methods: []ast.ClassMethod,
    fields: []ast.ClassField,
) anyerror!ast.Value {
    var parent_val: ?ast.Value = null;
    if (superclass) |sc| {
        const val = try evaluate(sc, env);
        if (classPrototypeOfEnv(env, val) == null) {
            _ = throwError(env, "TypeError", .{ .string = "Class extends value is not a constructor" });
            return error.Thrown;
        }
        parent_val = val;
    }

    const parent_proto = if (parent_val) |pv| classPrototypeOfEnv(env, pv) else null;
    const proto = try ast.ObjectValue.init(env.allocator);
    proto.prototype = parent_proto;
    try env.objects.append(env.allocator, proto);

    const class_obj = try ast.ObjectValue.init(env.allocator);
    // Class constructors are function objects: with no superclass (or a
    // builtin superclass, whose constructor has no ObjectValue) they inherit
    // Function.prototype; `extends A` inherits from A's constructor object.
    class_obj.prototype = if (parent_val) |pv| switch (pv) {
        .js_object => pv.js_object,
        else => env.functionPrototype() orelse env.objectPrototype(),
    } else env.functionPrototype() orelse env.objectPrototype();
    try env.objects.append(env.allocator, class_obj);
    const class_val = ast.Value{ .js_object = class_obj };
    try class_obj.properties.put("prototype", .{ .js_object = proto });
    try proto.properties.put("constructor", class_val);
    try proto.setDescriptor("constructor", .{ .writable = true, .enumerable = false, .configurable = true });
    if (parent_val) |pv| {
        if (pv == .object) {
            const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(pv.object));
            // Static inheritance from a builtin constructor: the species
            // getter returns the subclass itself.
            if (std.mem.eql(u8, impl.name, "Array")) {
                try class_obj.properties.put("@@species", class_val);
            }
        }
    }
    try class_obj.properties.put("name", .{ .string = name });
    try class_obj.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
    try class_obj.setDescriptor("prototype", .{ .writable = false, .enumerable = false, .configurable = false });
    try class_obj.slotSet("@@class", .{ .boolean = true });
    try class_obj.slotSet("@@class_node", .{ .function = @ptrCast(node) });
    if (parent_val) |pv| try class_obj.slotSet("@@super", pv);

    if (methods.len > 0 or fields.len > 0) {
        const scope = try Environment.initClosureHeap(env.allocator, try env.captureEnv());
        try scope.set("@@class", class_val);
        try scope.set("@@class_node", .{ .function = @ptrCast(node) });
        if (parent_val) |pv| try scope.set("@@super", pv);
        try class_obj.slotSet("@@scope", .{ .function = @ptrCast(scope) });
        if (name.len > 0) try scope.set(name, class_val);

        var ctor_val: ?ast.Value = null;
        for (methods) |method| {
            const closure = ast.Value{ .closure = try ast.ClosureValue.init(env.allocator, @ptrCast(method.function), @ptrCast(scope)) };
            const mname: []const u8 = if (method.key_expr) |ke| try ocKeyString(try evaluate(ke, scope), env) else method.name;
            if (method.kind == .constructor and !method.is_static) {
                ctor_val = closure;
            } else if (method.kind == .get or method.kind == .set) {
                const target = if (method.is_static) class_obj else proto;
                if (isPrivateName(mname)) {
                    const acc_obj = try ast.ObjectValue.init(env.allocator);
                    try env.objects.append(env.allocator, acc_obj);
                    try acc_obj.slotSet("@@native", .{ .string = "Accessor" });
                    try acc_obj.properties.put(if (method.kind == .get) "get" else "set", closure);
                    if (brandGet(env, target, mname)) |existing| {
                        if (isAccessorValue(existing)) {
                            try existing.js_object.properties.put(if (method.kind == .get) "get" else "set", closure);
                        } else {
                            try brandSet(env, target, mname, .{ .js_object = acc_obj });
                        }
                    } else {
                        try brandSet(env, target, mname, .{ .js_object = acc_obj });
                    }
                } else {
                    try putClassAccessor(env, target, mname, method.kind, closure);
                    try target.setDescriptor(mname, .{ .writable = false, .enumerable = false, .configurable = true });
                }
            } else {
                const target = if (method.is_static) class_obj else proto;
                if (isPrivateName(mname)) {
                    try brandSet(env, target, mname, closure);
                } else {
                    try target.properties.put(mname, closure);
                    try target.setDescriptor(mname, .{ .writable = true, .enumerable = false, .configurable = true });
                }
            }
        }
        if (ctor_val) |cv| try class_obj.slotSet("@@ctor", cv);

        for (fields) |field| {
            if (!field.is_static) continue;
            scope.in_field_initializer = true;
            const value: ast.Value = if (field.value) |expr| blk: {
                const v = evaluate(expr, scope) catch |err| {
                    scope.in_field_initializer = false;
                    return err;
                };
                scope.in_field_initializer = false;
                break :blk v;
            } else .{ .void = {} };
            if (!std.mem.startsWith(u8, field.name, "@@static_block")) {
                const fname: []const u8 = if (field.key_expr) |ke| try ocKeyString(try evaluate(ke, scope), env) else field.name;
                if (isPrivateName(fname)) {
                    try brandSet(env, class_obj, fname, value);
                } else {
                    try class_obj.properties.put(fname, value);
                }
            }
        }
    }

    return class_val;
}

fn invokeSuperConstructor(env: *Environment, args: []ast.Value) anyerror!ast.Value {
    const parent = env.get("@@super") orelse return error.NotAConstructor;
    const this_val = env.get("this") orelse return error.NotAConstructor;
    if (parent == .object) {
        const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(parent.object));
        // `super()` in a class extending the abstract `Iterator` returns
        // the derived instance unchanged.
        if (std.mem.eql(u8, impl.name, "Iterator")) return this_val;
        if ((env.getBuiltin(impl.name) orelse impl.getMethod("constructor"))) |builtin_fn| {
            env.throw_hit = false;
            const res = builtin_fn(args, env);
            if (env.throw_hit) return error.Thrown;
            if (res == .value and isObjectValue(res.value)) {
                const new_this = res.value;
                // Keep the derived class in the chain: super() replaces the
                // pre-super `this` but the instance still inherits from the
                // class prototype.
                if (this_val == .js_object) {
                    const derived_proto = this_val.js_object.prototype;
                    switch (new_this) {
                        .array => |arr| {
                            arr.prototype = derived_proto;
                            arr.prototype_set = true;
                        },
                        .js_object => |o| o.prototype = derived_proto,
                        .regexp => |re| {
                            re.prototype = derived_proto;
                            re.prototype_set = true;
                        },
                        else => {},
                    }
                }
                try env.set("this", new_this);
                return new_this;
            }
        }
        return this_val;
    }
    const parent_ctor = classConstructorOf(parent) orelse return error.NotAConstructor;
    try initClassFields(env, parent, this_val);
    const result = try invokeClassConstructor(parent_ctor, args, env, this_val);
    if (isObjectValue(result)) try env.set("this", result);
    return result;
}

fn callSuperMethod(env: *Environment, method: []const u8, args: []ast.Value) anyerror!ast.Value {
    const parent = env.get("@@super") orelse return error.NotAFunction;
    const this_val: ast.Value = env.get("this") orelse .{ .void = {} };
    var cur = if (this_val == .js_object and this_val.js_object.slotGet("@@class") != null)
        parent.js_object
    else
        classPrototypeOf(parent) orelse return error.NotAFunction;
    var found: ?ast.Value = null;
    while (true) {
        if (cur.properties.get(method)) |v| {
            found = v;
            break;
        }
        cur = cur.prototype orelse break;
    }
    const method_val = found orelse return error.NotAFunction;
    if (accessorPart(method_val, "get")) |getter| {
        return try callFunctionValue(getter, &[_]ast.Value{}, env, this_val);
    }
    return try callFunctionValue(method_val, args, env, this_val);
}
/// Create the array-like `arguments` binding for a normal function.
/// Arrow functions do not get their own (they inherit lexically).
pub fn bindArgumentsObject(dest: *Environment, parameters: []const []const u8, rest_param: ?[]const u8, args: []ast.Value) !void {
    for (parameters) |param| {
        if (std.mem.eql(u8, param, "arguments")) return;
    }
    if (rest_param) |rest| {
        if (std.mem.eql(u8, rest, "arguments")) return;
    }
    const arr = try ast.ArrayObject.init(dest.allocator);
    errdefer arr.deinit();
    for (args) |arg| try arr.elements.append(dest.allocator, arg);
    try dest.arrays.append(dest.allocator, arr);
    try dest.setVar("arguments", .{ .array = arr });
}

fn bindRestArguments(dest: *Environment, parameters: []const []const u8, rest_param: ?[]const u8, args: []ast.Value) !void {
    const name = rest_param orelse return;
    const restrict = try ast.ArrayObject.init(dest.allocator);
    var idx = parameters.len;
    while (idx < args.len) : (idx += 1) {
        try restrict.elements.append(dest.allocator, args[idx]);
    }
    try dest.arrays.append(dest.allocator, restrict);
    try dest.set(name, .{ .array = restrict });
}
pub fn isCallableValue(value: ast.Value) bool {
    return switch (value) {
        .function, .closure, .generator => true,
        .js_object => |obj| obj.slotGet("@@callable") != null or
            obj.slotGet("@@class") != null or
            objectPrototypeMod.isObjectPrototypeMethodStub(value) != null,
        else => false,
    };
}

/// True for the runtime representations of ECMAScript Objects;
/// ToPrimitive must throw when a coercion method returns one of these.
fn isObjectValue(value: ast.Value) bool {
    return switch (value) {
        .js_object, .array, .function, .closure, .object, .regexp, .generator, .iterator, .array_iterator => true,
        else => false,
    };
}

/// ToPrimitive for the `+` operator. Objects get one chance at
/// `Symbol.toPrimitive`, then OrdinaryToPrimitive (valueOf, toString).
/// Symbol results are left for the caller, which rejects them.
pub fn toPrimitiveForAddition(value: ast.Value, env: *Environment) anyerror!ast.Value {
    return toPrimitiveHint(value, env, "default");
}

/// ToPrimitive with the string hint (used by `String()` and array join):
/// `Symbol.toPrimitive`, then OrdinaryToPrimitive (toString, valueOf).
pub fn toPrimitiveStringHint(value: ast.Value, env: *Environment) anyerror!ast.Value {
    return toPrimitiveHint(value, env, "string");
}

/// `Symbol.toPrimitive` with the "number" hint, then OrdinaryToPrimitive
/// (valueOf, toString).
pub fn toPrimitiveNumberHint(value: ast.Value, env: *Environment) anyerror!ast.Value {
    return toPrimitiveHint(value, env, "number");
}

fn toPrimitiveHint(value: ast.Value, env: *Environment, hint: []const u8) anyerror!ast.Value {
    const string_hint = std.mem.eql(u8, hint, "string");
    if (value == .function or value == .closure) {
        const fn_node: *ast.Node = switch (value) {
            .function => @ptrCast(@alignCast(value.function)),
            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
            else => unreachable,
        };
        const native_source: ast.Value = .{ .string = "function () { [native code] }" };
        if (env.getFunctionProperty(fn_node, "@@toPrimitive")) |exotic| {
            if (exotic != .void and exotic != .null) {
                if (!isCallableValue(exotic)) {
                    _ = throwError(env, "TypeError", .{ .string = "Symbol.toPrimitive is not a function" });
                    return error.Thrown;
                }
                var hint_arg = [_]ast.Value{.{ .string = hint }};
                const result = try callFunctionValue(exotic, &hint_arg, env, value);
                if (env.throw_hit) return error.Thrown;
                if (isObjectValue(result)) {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot convert object to primitive value" });
                    return error.Thrown;
                }
                return result;
            }
        }
        const order: []const []const u8 = if (string_hint) &.{ "toString", "valueOf" } else &.{ "valueOf", "toString" };
        for (order) |name| {
            const method = env.getFunctionProperty(fn_node, name) orelse continue;
            if (!isCallableValue(method)) continue;
            const result = try callFunctionValue(method, &[_]ast.Value{}, env, value);
            if (env.throw_hit) return error.Thrown;
            if (result != .js_object) return result;
        }
        var source_arg = [_]ast.Value{value};
        const source_res = functionObjectMod.toStringValue(&source_arg, env);
        return switch (source_res) {
            .value => |v| v,
            .void => native_source,
        };
    }
    if (value == .generator) {
        return .{ .string = "function () { [native code] }" };
    }
    if (value == .array) {
        // Array join semantics: null/undefined/holes are empty, every
        // other element goes through ToString (string hint).
        var buf = std.ArrayList(u8).initCapacity(env.allocator, 16) catch return error.OutOfMemory;
        defer buf.deinit(env.allocator);
        for (value.array.elements.items, 0..) |element, idx| {
            if (idx > 0) buf.append(env.allocator, ',') catch return error.OutOfMemory;
            if (element == .null or element == .void or element == .hole) continue;
            const prim = try toPrimitiveHint(element, env, "string");
            if (prim == .symbol) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
                return error.Thrown;
            }
            coercion.appendToString(env.allocator, &buf, prim) catch return error.OutOfMemory;
        }
        const owned = try env.allocator.dupe(u8, buf.items);
        env.owned_strings.append(env.allocator, owned) catch {};
        return .{ .string = owned };
    }
    if (value != .js_object) return value;
    const obj = value.js_object;

    if (findPropertyInChain(obj, "@@toPrimitive")) |prop| {
        var exotic = prop;
        if (accessorPart(prop, "get")) |getter| {
            exotic = try callFunctionValue(getter, &[_]ast.Value{}, env, value);
            if (env.throw_hit) return error.Thrown;
        } else if (isAccessorValue(prop)) {
            exotic = .{ .void = {} };
        }
        // GetMethod treats both undefined and null as "not present".
        if (exotic != .void and exotic != .null) {
            if (!isCallableValue(exotic)) {
                _ = throwError(env, "TypeError", .{ .string = "Symbol.toPrimitive is not a function" });
                return error.Thrown;
            }
            var hint_arg = [_]ast.Value{.{ .string = hint }};
            const result = try callFunctionValue(exotic, &hint_arg, env, value);
            if (env.throw_hit) return error.Thrown;
            if (isObjectValue(result)) {
                _ = throwError(env, "TypeError", .{ .string = "Cannot convert object to primitive value" });
                return error.Thrown;
            }
            return result;
        }
    }

    // Boxed primitives (`new Boolean`, `new Number`, `new String`) keep
    // their primitive value in `@@primitive`; ToPrimitive unwraps it.
    if (obj.slotGet("@@primitive")) |prim| {
        switch (prim) {
            .string, .integer, .float, .boolean, .big_int, .null, .void => return prim,
            else => {},
        }
    }
    const is_date = if (obj.slotGet("@@type")) |tag|
        tag == .string and std.mem.eql(u8, tag.string, "Date")
    else
        false;
    if (is_date) {
        // Date uses the string hint for `+`; its prototype is not yet linked
        // into the object chain, so call the builtin formatter directly.
        var formatted_args = [_]ast.Value{value};
        const formatted = dateMethods.DateToString(&formatted_args, env);
        switch (formatted) {
            .value => |v| return v,
            .void => {},
        }
    }
    const order: []const []const u8 = if (is_date or string_hint)
        &[_][]const u8{ "toString", "valueOf" }
    else
        &[_][]const u8{ "valueOf", "toString" };
    var present = false;
    for (order) |name| {
        const method = findPropertyInChain(obj, name) orelse continue;
        present = true;
        if (isAccessorValue(method)) continue;
        if (!isCallableValue(method)) continue;
        const result = try callFunctionValue(method, &[_]ast.Value{}, env, value);
        if (env.throw_hit) return error.Thrown;
        if (result != .js_object) return result;
    }

    // Plain objects inherit Object.prototype.toString even when the
    // prototype chain is not materialized; tagged builtins keep throwing.
    if (!present and obj.slotGet("@@type") == null) return .{ .string = "[object Object]" };
    _ = throwError(env, "TypeError", .{ .string = "Cannot convert object to primitive value" });
    return error.Thrown;
}

fn valueTruthy(value: ast.Value) bool {
    return switch (value) {
        .void, .null => false,
        .boolean => |b| b,
        .integer => |i| i != 0,
        .float => |f| f != 0 and !std.math.isNan(f),
        .string => |s| s.len > 0,
        else => true,
    };
}

fn proxyMakeArgsArray(env: *Environment, args: []const ast.Value) anyerror!ast.Value {
    const arr = try ast.ArrayObject.init(env.allocator);
    errdefer arr.deinit();
    for (args) |arg| try arr.elements.append(env.allocator, arg);
    try env.arrays.append(env.allocator, arr);
    return .{ .array = arr };
}

/// Property key as passed to Proxy traps: well-known symbol keys
/// ("@@iterator" etc.) become the actual Symbol value, other keys stay
/// strings.
pub fn trapKeyValue(env: *Environment, key: []const u8) ast.Value {
    if (std.mem.startsWith(u8, key, "@@")) {
        const fragment = key[2..];
        for (env.root().symbols.items) |sym| {
            if (std.mem.eql(u8, sym.property_key, fragment)) return .{ .symbol = sym };
        }
    }
    return .{ .string = key };
}

pub fn proxyTrap(env: *Environment, proxy: ast.Value, name: []const u8, args: []ast.Value) anyerror!?ast.Value {
    if (proxyMod.isRevokedProxy(proxy)) {
        const msg = std.fmt.allocPrint(env.allocator, "Cannot perform '{s}' on a proxy that has been revoked", .{name}) catch {
            _ = throwError(env, "TypeError", .{ .string = "Cannot perform operation on a proxy that has been revoked" });
            return error.Thrown;
        };
        env.owned_strings.append(env.allocator, msg) catch {};
        _ = throwError(env, "TypeError", .{ .string = msg });
        return error.Thrown;
    }
    const handler = proxyMod.getHandler(proxy) orelse return null;
    const trap = try ocMember(handler, name, env);
    if (trap == .void) return null;
    if (!isCallableValue(trap)) {
        _ = throwError(env, "TypeError", .{ .string = "Proxy handler trap is not a function" });
        return error.Thrown;
    }
    return try callFunctionValue(trap, args, env, handler);
}

fn proxyGetFallback(env: *Environment, target: ast.Value, key: []const u8, receiver: ast.Value) anyerror!ast.Value {
    if (proxyMod.isProxy(target)) return proxyGet(env, target, key, receiver);
    return switch (target) {
        .js_object => |obj| blk: {
            var cur: ?*ast.ObjectValue = obj;
            while (cur) |o| {
                if (o.properties.get(key)) |v| {
                    if (accessorPart(v, "get")) |getter| {
                        break :blk try callFunctionValue(getter, &[_]ast.Value{}, env, receiver);
                    }
                    if (isAccessorValue(v)) break :blk .{ .void = {} };
                    break :blk v;
                }
                cur = o.prototype;
            }
            break :blk .{ .void = {} };
        },
        .array => |arr| blk: {
            if (std.mem.eql(u8, key, "length")) break :blk .{ .integer = @intCast(arr.elements.items.len) };
            if (std.fmt.parseInt(usize, key, 10)) |index| {
                if (index < arr.elements.items.len and arr.elements.items[index] != .hole) {
                    break :blk arr.elements.items[index];
                }
                break :blk .{ .void = {} };
            } else |_| {}
            break :blk try ocMember(target, key, env);
        },
        .regexp, .object => try ocMember(target, key, env),
        else => .{ .void = {} },
    };
}

fn proxyGet(env: *Environment, proxy: ast.Value, key: []const u8, receiver: ast.Value) anyerror!ast.Value {
    const target = proxyMod.getTarget(proxy) orelse return .{ .void = {} };
    const key_val = trapKeyValue(env, key);
    var trap_args = [_]ast.Value{ target, key_val, receiver };
    if (try proxyTrap(env, proxy, "get", trap_args[0..])) |result| return result;
    return try proxyGetFallback(env, target, key, receiver);
}

/// ECMAScript ArraySetLength: truncate/extend `arr` to ToUint32(value),
/// throwing RangeError when the value is not a valid array length and
/// TypeError for BigInt/Symbol values.
pub fn arraySetLength(env: *Environment, arr: *ast.ArrayObject, value: ast.Value) anyerror!void {
    var num: f64 = undefined;
    switch (value) {
        .integer => |i| num = @floatFromInt(i),
        .float => |f| num = f,
        .string => |s| num = coercion.stringToNumber(s),
        .boolean => |b| num = if (b) 1.0 else 0.0,
        .null => num = 0.0,
        .void, .hole => num = std.math.nan(f64),
        .big_int => {
            _ = throwError(env, "TypeError", .{ .string = "Cannot convert a BigInt value to a number" });
            return error.Thrown;
        },
        .symbol => {
            _ = throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a number" });
            return error.Thrown;
        },
        else => {
            const prim = try toPrimitiveForAddition(value, env);
            return arraySetLength(env, arr, prim);
        },
    }
    // NaN fails the trunc comparison (NaN != NaN) and lands here too:
    // ToUint32(undefined/NaN) is 0, which != the original number, so
    // the spec throws RangeError for both.
    if (std.math.isInf(num) or @trunc(num) != num or num < 0 or num > 4294967295.0) {
        _ = throwError(env, "RangeError", .{ .string = "Invalid array length" });
        return error.Thrown;
    }
    const new_len: usize = @intFromFloat(num);
    if (new_len < arr.elements.items.len) {
        arr.elements.shrinkRetainingCapacity(new_len);
    } else {
        while (arr.elements.items.len < new_len) try arr.elements.append(env.allocator, .{ .hole = {} });
    }
}

fn proxySetFallback(env: *Environment, target: ast.Value, key: []const u8, value: ast.Value, receiver: ast.Value) anyerror!void {
    if (proxyMod.isProxy(target)) return proxySet(env, target, key, value, receiver);
    switch (target) {
        .js_object => |obj| {
            if (findAccessorValue(obj, key)) |acc| {
                if (acc.js_object.properties.get("set")) |setter| {
                    var setter_args = [_]ast.Value{value};
                    _ = try callFunctionValue(setter, setter_args[0..], env, receiver);
                }
                return;
            }
            try obj.properties.put(key, value);
        },
        .array => |arr| {
            if (std.mem.eql(u8, key, "length")) {
                const len = switch (value) {
                    .integer => |i| if (i >= 0) @as(usize, @intCast(i)) else return,
                    else => return,
                };
                if (len < arr.elements.items.len) {
                    arr.elements.shrinkRetainingCapacity(len);
                } else {
                    while (arr.elements.items.len < len) try arr.elements.append(env.allocator, .{ .hole = {} });
                }
                return;
            }
            const index = std.fmt.parseInt(usize, key, 10) catch return;
            try arr.set(index, value);
        },
        .regexp => |re| _ = try regexpMod.setPropertyEnv(env, re, key, value),
        else => {},
    }
}

fn proxySet(env: *Environment, proxy: ast.Value, key: []const u8, value: ast.Value, receiver: ast.Value) anyerror!void {
    const target = proxyMod.getTarget(proxy) orelse return;
    const key_val = trapKeyValue(env, key);
    var trap_args = [_]ast.Value{ target, key_val, value, receiver };
    if (try proxyTrap(env, proxy, "set", trap_args[0..])) |result| {
        if (!valueTruthy(result)) return;
        return;
    }
    try proxySetFallback(env, target, key, value, receiver);
}

fn proxyHasFallback(env: *Environment, target: ast.Value, key: []const u8) anyerror!bool {
    if (proxyMod.isProxy(target)) return proxyHas(env, target, key);
    return switch (target) {
        .js_object => |obj| blk: {
            var cur: ?*ast.ObjectValue = obj;
            while (cur) |o| {
                if (o.properties.contains(key)) break :blk true;
                cur = o.prototype;
            }
            break :blk false;
        },
        .array => |arr| blk: {
            if (std.mem.eql(u8, key, "length")) break :blk true;
            const index = std.fmt.parseInt(usize, key, 10) catch break :blk false;
            break :blk index < arr.elements.items.len and arr.elements.items[index] != .hole;
        },
        .regexp, .object => (try ocMember(target, key, env)) != .void,
        else => false,
    };
}

/// A `var` initializer inside a `with` block assigns through the with
/// object when it has the property (the var binding itself is created
/// in the enclosing variable environment by hoisting). Returns true
/// when the with object handled the assignment.
fn assignVarWithWith(env: *Environment, name: []const u8, value: ast.Value) !bool {
    // Only a `with` between the current scope and the enclosing
    // variable environment intercepts a var initializer; crossing a
    // function boundary means the initializer initializes the nested
    // function's own var binding instead.
    var w: ?*ast.ObjectValue = null;
    const had_throw_aw = env.throw_hit;
    var cur: ?*Environment = env;
    while (cur) |e| {
        if (e.scope_kind == .function) break;
        if (e.with_object) |obj| {
            if (withHasHook(env, obj, name)) {
                if (!had_throw_aw and env.throw_hit) return error.Thrown;
                if (!Environment.withUnscopablesBlocked(env, e, obj, name)) {
                    w = obj;
                    break;
                }
                if (!had_throw_aw and env.throw_hit) return error.Thrown;
            }
        }
        cur = e.outer;
    }
    const with_obj = w orelse return false;
    if (try assignAccessorProperty(env, with_obj, name, value)) return true;
    if (!canPutProperty(with_obj, name)) {
        if (env.isStrict()) {
            _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
            return error.Thrown;
        }
        return true;
    }
    if (!try setAccessorProperty(env, with_obj, name, value)) {
        try with_obj.properties.put(name, value);
    }
    return true;
}

fn withHasHook(env: *Environment, obj: *ast.ObjectValue, key: []const u8) bool {
    const value = ast.Value{ .js_object = obj };
    if (!proxyMod.isProxy(value)) return obj.hasPropertyInChain(key);
    return proxyHas(env, value, key) catch false;
}

/// [[Get]] for a with binding object: Proxy get trap or ordinary get
/// (getters invoked with the object as receiver). Null only on throw.
fn withGetHook(env: *Environment, obj: *ast.ObjectValue, name: []const u8) ?ast.Value {
    const value = ast.Value{ .js_object = obj };
    if (proxyMod.isProxy(value)) {
        return proxyGet(env, value, name, value) catch return null;
    }
    const r = getObjectProperty(env, obj, name) catch return null;
    return r orelse .{ .void = {} };
}

/// [[Set]] for a with binding object: Proxy set trap or ordinary set
/// (setter invocation, writability rules). False with throw_hit set
/// means a thrown error; false without means silent failure.
fn withSetHook(env: *Environment, obj: *ast.ObjectValue, name: []const u8, value: ast.Value) bool {
    const v = ast.Value{ .js_object = obj };
    if (proxyMod.isProxy(v)) {
        proxySet(env, v, name, value, v) catch return false;
        return !env.throw_hit;
    }
    if (assignAccessorProperty(env, obj, name, value) catch return false) return true;
    if (!canPutProperty(obj, name)) {
        if (env.isStrict()) {
            _ = throwError(env, "TypeError", .{ .string = "Cannot assign to read only property" });
            return false;
        }
        return true;
    }
    if (setAccessorProperty(env, obj, name, value) catch return false) return true;
    obj.properties.put(name, value) catch return false;
    return true;
}

/// ToObject for `with (expr)`: plain objects are used as-is; primitives
/// are boxed (strings gain `length`/index properties) and other object
/// kinds get a property snapshot so reads inside the block resolve.
fn toObjectForWith(value: ast.Value, env: *Environment) !*ast.ObjectValue {
    if (value == .js_object) return value.js_object;
    const alloc = env.allocator;
    const obj = try ast.ObjectValue.init(alloc);
    errdefer obj.deinit();
    try env.objects.append(alloc, obj);
    switch (value) {
        .string => |s| {
            try obj.properties.put("length", .{ .integer = @as(i64, @intCast(builtinsTypes.utf16Length(s))) });
            for (s, 0..) |ch, idx| {
                const key = try std.fmt.allocPrint(alloc, "{d}", .{idx});
                try env.owned_strings.append(alloc, key);
                try obj.properties.put(key, .{ .string = s[idx .. idx + 1] });
                _ = ch;
            }
            try obj.slotSet("@@primitive", value);
            try obj.slotSet("@@type", .{ .string = "String" });
        },
        .integer, .float => {
            try obj.slotSet("@@primitive", value);
            try obj.slotSet("@@type", .{ .string = "Number" });
        },
        .boolean => {
            try obj.slotSet("@@primitive", value);
            try obj.slotSet("@@type", .{ .string = "Boolean" });
        },
        .big_int => {
            try obj.slotSet("@@primitive", value);
            try obj.slotSet("@@type", .{ .string = "BigInt" });
        },
        .symbol => {
            try obj.slotSet("@@primitive", value);
            try obj.slotSet("@@type", .{ .string = "Symbol" });
        },
        .array => |arr| {
            try obj.properties.put("length", .{ .integer = @as(i64, @intCast(arr.elements.items.len)) });
            for (arr.elements.items, 0..) |elem, idx| {
                if (elem == .hole) continue;
                const key = try std.fmt.allocPrint(alloc, "{d}", .{idx});
                try env.owned_strings.append(alloc, key);
                try obj.properties.put(key, elem);
            }
        },
        .function, .closure => {
            const fn_node: *ast.Node = switch (value) {
                .function => @ptrCast(@alignCast(value.function)),
                .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                else => unreachable,
            };
            for ([_][]const u8{ "name", "length", "prototype" }) |prop| {
                if (env.getFunctionProperty(fn_node, prop)) |v| try obj.properties.put(prop, v);
            }
        },
        .regexp => |re| {
            for ([_][]const u8{ "source", "flags", "global", "ignoreCase", "multiline", "dotAll", "unicode", "unicodeSets", "sticky", "hasIndices", "lastIndex" }) |prop| {
                const v = regexpMod.getProperty(re, prop);
                if (v != .void) try obj.properties.put(prop, v);
            }
            // Own properties shadow the slots in the snapshot.
            if (re.extras) |extras| {
                var kit = extras.properties.map.iterator();
                while (kit.next()) |entry| {
                    const key = entry.key_ptr.*;
                    const v = (try regexpMod.getOwnPropertyEnv(env, re, key)) orelse continue;
                    try obj.properties.put(key, v);
                }
            }
        },
        else => {},
    }
    return obj;
}

fn proxyHas(env: *Environment, proxy: ast.Value, key: []const u8) anyerror!bool {
    const target = proxyMod.getTarget(proxy) orelse return false;
    const key_val = trapKeyValue(env, key);
    var trap_args = [_]ast.Value{ target, key_val };
    if (try proxyTrap(env, proxy, "has", trap_args[0..])) |result| return valueTruthy(result);
    return try proxyHasFallback(env, target, key);
}

fn proxyDeleteFallback(env: *Environment, target: ast.Value, key: []const u8) anyerror!bool {
    if (proxyMod.isProxy(target)) return proxyDelete(env, target, key);
    return switch (target) {
        .js_object => |obj| blk: {
            _ = obj.properties.remove(key);
            break :blk true;
        },
        .array => |arr| blk: {
            if (std.mem.eql(u8, key, "length")) break :blk false;
            const index = std.fmt.parseInt(usize, key, 10) catch break :blk false;
            if (index >= arr.elements.items.len) break :blk true;
            arr.elements.items[index] = .{ .hole = {} };
            break :blk true;
        },
        else => false,
    };
}

fn proxyDelete(env: *Environment, proxy: ast.Value, key: []const u8) anyerror!bool {
    const target = proxyMod.getTarget(proxy) orelse return true;
    const key_val = trapKeyValue(env, key);
    var trap_args = [_]ast.Value{ target, key_val };
    if (try proxyTrap(env, proxy, "deleteProperty", trap_args[0..])) |result| return valueTruthy(result);
    return try proxyDeleteFallback(env, target, key);
}

fn proxyApply(env: *Environment, proxy: ast.Value, args: []ast.Value, this_val: ?ast.Value) anyerror!ast.Value {
    const target = proxyMod.getTarget(proxy) orelse return error.NotAFunction;
    const this_arg = this_val orelse ast.Value{ .void = {} };
    const args_array = try proxyMakeArgsArray(env, args);
    var trap_args = [_]ast.Value{ target, this_arg, args_array };
    if (try proxyTrap(env, proxy, "apply", trap_args[0..])) |result| return result;
    if (!isCallableValue(target)) {
        _ = throwError(env, "TypeError", .{ .string = "proxy target is not a function" });
        return error.Thrown;
    }
    return try callFunctionValue(target, args, env, this_val);
}

fn constructProxyTarget(env: *Environment, target: ast.Value, args: []ast.Value) anyerror!ast.Value {
    if (proxyMod.isProxy(target)) return proxyConstruct(env, target, args);
    if (target == .js_object and target.js_object.slotGet("@@class") != null) {
        return try constructClass(env, target, args);
    }
    if (target == .function or target == .closure or (target == .js_object and isCallableValue(target))) {
        const new_obj = try ast.ObjectValue.init(env.allocator);
        errdefer new_obj.deinit();
        try env.objects.append(env.allocator, new_obj);
        const result = try callFunctionValue(target, args, env, .{ .js_object = new_obj });
        return switch (result) {
            .js_object, .array, .object, .regexp, .function, .closure, .generator => result,
            else => .{ .js_object = new_obj },
        };
    }
    _ = throwError(env, "TypeError", .{ .string = "proxy target is not a constructor" });
    return error.Thrown;
}

fn proxyConstruct(env: *Environment, proxy: ast.Value, args: []ast.Value) anyerror!ast.Value {
    const target = proxyMod.getTarget(proxy) orelse return error.NotAConstructor;
    const args_array = try proxyMakeArgsArray(env, args);
    var trap_args = [_]ast.Value{ target, args_array, proxy };
    if (try proxyTrap(env, proxy, "construct", trap_args[0..])) |result| {
        return switch (result) {
            .js_object, .array, .object, .regexp, .function, .closure, .generator => result,
            else => {
                _ = throwError(env, "TypeError", .{ .string = "construct trap must return an object" });
                return error.Thrown;
            },
        };
    }
    return try constructProxyTarget(env, target, args);
}

fn constructPromise(env: *Environment, args: []ast.Value) anyerror!ast.Value {
    const pending = promiseMod.createPending(env);
    if (pending != .js_object) return pending;

    if (args.len == 0 or !isCallableValue(args[0])) {
        _ = throwError(env, "TypeError", .{ .string = "Promise resolver is not a function" });
        const reason = if (env.throw_hit) env.throw_value else ast.Value{ .string = "TypeError" };
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
        promiseMod.rejectPromise(pending.js_object, reason);
        return pending;
    }

    const resolve_fn = promiseMod.makeResolver(env, pending, false);
    const reject_fn = promiseMod.makeResolver(env, pending, true);
    var call_args = [2]ast.Value{ resolve_fn, reject_fn };
    _ = callFunctionValue(args[0], call_args[0..], env, .{ .void = {} }) catch {
        const reason = if (env.throw_hit) env.throw_value else ast.Value{ .string = "Error" };
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
        promiseMod.rejectPromise(pending.js_object, reason);
        return pending;
    };
    if (env.throw_hit) {
        const reason = env.throw_value;
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
        promiseMod.rejectPromise(pending.js_object, reason);
    }
    return pending;
}

fn awaitValue(env: *Environment, value: ast.Value) anyerror!ast.Value {
    if (!promiseMod.isPromise(value)) return value;
    if (value == .js_object) value.js_object.slotSet("@@handled", .{ .boolean = true }) catch {};
    var state = promiseMod.promiseState(value);
    if (std.mem.eql(u8, state, "pending")) {
        drainPromiseJobs(env);
        state = promiseMod.promiseState(value);
    }
    if (std.mem.eql(u8, state, "pending")) {
        // The promise may settle from a timer/poll callback: drive the
        // event loop synchronously until it settles (bounded reentrancy).
        const event_loop = @import("event_loop.zig");
        const Ctx = struct {
            target: ast.Value,
            fn done(self: @This(), e: *Environment) bool {
                _ = e;
                const s = promiseMod.promiseState(self.target);
                return !std.mem.eql(u8, s, "pending");
            }
        };
        _ = event_loop.runTimersUntil(env, Ctx, .{ .target = value }, Ctx.done);
        state = promiseMod.promiseState(value);
    }
    if (std.mem.eql(u8, state, "fulfilled")) return promiseMod.promiseValue(value);
    if (std.mem.eql(u8, state, "rejected")) {
        env.throw_hit = true;
        env.throw_value = promiseMod.promiseValue(value);
        return error.Thrown;
    }
    return .{ .void = {} };
}

fn invokeAsyncFunctionNode(func_node: *ast.Node, args: []ast.Value, env: *Environment, this_val: ?ast.Value) anyerror!ast.Value {
    const pending = promiseMod.createPending(env);
    if (pending != .js_object) return pending;

    const func_env = try Environment.initHeap(env.allocator, env);
    defer if (!func_env.captured) {
        func_env.deinit();
        env.allocator.destroy(func_env);
    };

    var body: *ast.Node = undefined;
    if (func_node.* == .FunctionDeclaration) {
        const func = func_node.FunctionDeclaration;
        if (this_val) |tv| {
            const bound_this: ast.Value = switch (tv) {
                .null, .void => if (env.globalObject()) |g| ast.Value{ .js_object = g } else tv,
                else => tv,
            };
            try func_env.set("this", bound_this);
        }
        for (func.parameters, 0..) |param, idx| {
            try func_env.set(param, try resolveArgumentIn(idx, args, func.param_defaults, func_env));
        }
        try bindRestArguments(func_env, func.parameters, func.rest_param, args);
        try bindArgumentsObject(func_env, func.parameters, func.rest_param, args);
        body = func.body;
    } else if (func_node.* == .ArrowFunction) {
        const func = func_node.ArrowFunction;
        const lexical_this = env.get("this") orelse ast.Value{ .void = {} };
        try func_env.set("this", lexical_this);
        for (func.parameters, 0..) |param, idx| {
            try func_env.set(param, try resolveArgumentIn(idx, args, func.param_defaults, func_env));
        }
        try bindRestArguments(func_env, func.parameters, func.rest_param, args);
        body = func.body;
    } else {
        return error.NotAFunction;
    }

    if (body.* == .BlockStatement) predeclareLexicals(func_env, body.BlockStatement.statements);
    const expression_body = body.* != .BlockStatement;
    const result = evaluate(body, func_env) catch {
        const reason = if (func_env.throw_hit) func_env.throw_value else ast.Value{ .string = "Error" };
        promiseMod.rejectPromise(pending.js_object, reason);
        return pending;
    };
    if (func_env.throw_hit) {
        const reason = func_env.throw_value;
        func_env.throw_hit = false;
        func_env.throw_value = .{ .void = {} };
        promiseMod.rejectPromise(pending.js_object, reason);
        return pending;
    }
    const settled = if (!expression_body and !func_env.return_hit) ast.Value{ .void = {} } else result;
    promiseMod.resolvePromise(env, pending.js_object, settled);
    return pending;
}

fn settleReactionChild(env: *Environment, child: ast.Value, state: []const u8, value: ast.Value) void {
    if (child != .js_object) return;
    if (std.mem.eql(u8, state, "fulfilled")) {
        promiseMod.resolvePromise(env, child.js_object, value);
    } else {
        promiseMod.rejectPromise(child.js_object, value);
    }
}

fn processAggregateReaction(env: *Environment, reaction: *ast.ObjectValue) bool {
    const parent = reaction.properties.get("parent") orelse return true;
    const result = reaction.slotGet("@@result") orelse return true;
    if (!promiseMod.isPromise(parent) or !promiseMod.isPromise(result)) return true;
    if (!promiseMod.isPending(result)) return true;

    const state = promiseMod.promiseState(parent);
    if (std.mem.eql(u8, state, "pending")) return false;
    const parent_value = promiseMod.promiseValue(parent);
    const kind_val = reaction.slotGet("@@kind") orelse return true;
    const kind = if (kind_val == .string) kind_val.string else "";
    const index_val = reaction.slotGet("@@index") orelse return true;
    const index: usize = if (index_val == .integer and index_val.integer >= 0) @intCast(index_val.integer) else 0;
    const slots_val = reaction.slotGet("@@values") orelse ast.Value{ .void = {} };
    const remaining_val = result.js_object.slotGet("@@remaining") orelse ast.Value{ .integer = 0 };
    const rejected_val = result.js_object.slotGet("@@rejected") orelse ast.Value{ .integer = 0 };
    var remaining: usize = if (remaining_val == .integer and remaining_val.integer > 0) @intCast(remaining_val.integer) else 0;
    var rejected: usize = if (rejected_val == .integer and rejected_val.integer > 0) @intCast(rejected_val.integer) else 0;

    if (std.mem.eql(u8, kind, "all")) {
        if (std.mem.eql(u8, state, "rejected")) {
            settleReactionChild(env, result, "rejected", parent_value);
            return true;
        }
        if (slots_val == .array) slots_val.array.set(index, parent_value) catch {};
        if (remaining > 0) remaining -= 1;
        if (remaining == 0) settleReactionChild(env, result, "fulfilled", slots_val);
        result.js_object.slotSet("@@remaining", .{ .integer = @intCast(remaining) }) catch {};
        return true;
    }

    if (std.mem.eql(u8, kind, "allSettled")) {
        const record = ast.ObjectValue.init(env.allocator) catch return true;
        env.objects.append(env.allocator, record) catch {};
        if (std.mem.eql(u8, state, "rejected")) {
            record.properties.put("status", .{ .string = "rejected" }) catch {};
            record.properties.put("reason", parent_value) catch {};
        } else {
            record.properties.put("status", .{ .string = "fulfilled" }) catch {};
            record.properties.put("value", parent_value) catch {};
        }
        if (slots_val == .array) slots_val.array.set(index, .{ .js_object = record }) catch {};
        if (remaining > 0) remaining -= 1;
        if (remaining == 0) settleReactionChild(env, result, "fulfilled", slots_val);
        result.js_object.slotSet("@@remaining", .{ .integer = @intCast(remaining) }) catch {};
        return true;
    }

    if (std.mem.eql(u8, kind, "race")) {
        settleReactionChild(env, result, state, parent_value);
        return true;
    }

    if (std.mem.eql(u8, kind, "any")) {
        if (std.mem.eql(u8, state, "fulfilled")) {
            settleReactionChild(env, result, "fulfilled", parent_value);
        } else {
            rejected += 1;
            result.js_object.slotSet("@@rejected", .{ .integer = @intCast(rejected) }) catch {};
            if (remaining > 0 and rejected >= remaining) {
                settleReactionChild(env, result, "rejected", .{ .string = "AggregateError: All promises were rejected" });
            }
        }
        return true;
    }

    return true;
}
fn processPromiseReaction(env: *Environment, job: ast.Value) bool {
    if (job != .js_object) return true;
    const reaction = job.js_object;
    if (reaction.slotGet("@@aggregate")) |agg_flag| {
        if (agg_flag == .boolean and agg_flag.boolean) return processAggregateReaction(env, reaction);
    }
    const parent = reaction.properties.get("parent") orelse return true;
    const child = reaction.properties.get("child") orelse return true;
    if (!promiseMod.isPromise(parent) or !promiseMod.isPromise(child)) return true;
    if (!promiseMod.isPending(child)) return true;

    const state = promiseMod.promiseState(parent);
    if (std.mem.eql(u8, state, "pending")) return false;
    const parent_value = promiseMod.promiseValue(parent);

    if (reaction.properties.get("onFinally")) |on_finally| {
        if (isCallableValue(on_finally)) {
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
            _ = callFunctionValue(on_finally, &[_]ast.Value{}, env, .{ .void = {} }) catch {
                const reason = if (env.throw_hit) env.throw_value else ast.Value{ .string = "Error" };
                env.throw_hit = false;
                env.throw_value = .{ .void = {} };
                promiseMod.rejectPromise(child.js_object, reason);
                return true;
            };
            if (env.throw_hit) {
                const reason = env.throw_value;
                env.throw_hit = false;
                env.throw_value = .{ .void = {} };
                promiseMod.rejectPromise(child.js_object, reason);
                return true;
            }
        }
        settleReactionChild(env, child, state, parent_value);
        return true;
    }

    const handler = if (std.mem.eql(u8, state, "fulfilled"))
        reaction.properties.get("onFulfilled")
    else
        reaction.properties.get("onRejected");

    if (handler == null or !isCallableValue(handler.?)) {
        settleReactionChild(env, child, state, parent_value);
        return true;
    }

    env.throw_hit = false;
    env.throw_value = .{ .void = {} };
    var call_args = [1]ast.Value{parent_value};
    const result = callFunctionValue(handler.?, call_args[0..], env, .{ .void = {} }) catch {
        const reason = if (env.throw_hit) env.throw_value else ast.Value{ .string = "Error" };
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
        promiseMod.rejectPromise(child.js_object, reason);
        return true;
    };
    if (env.throw_hit) {
        const reason = env.throw_value;
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
        promiseMod.rejectPromise(child.js_object, reason);
        return true;
    }
    promiseMod.resolvePromise(env, child.js_object, result);
    return true;
}

pub fn drainPromiseJobs(env: *Environment) void {
    const root = env.root();
    var progress = true;
    while (progress) {
        progress = false;
        while (root.next_tick_jobs.items.len > 0) {
            const job = root.next_tick_jobs.orderedRemove(0);
            progress = true;
            var callback = job;
            var tick_args: []ast.Value = &[_]ast.Value{};
            if (job == .js_object) {
                if (job.js_object.slotGet("@@native")) |native| {
                    if (native == .string and std.mem.eql(u8, native.string, "NextTick")) {
                        callback = job.js_object.properties.get("callback") orelse ast.Value{ .void = {} };
                        const args_value = job.js_object.properties.get("args") orelse ast.Value{ .void = {} };
                        if (args_value == .array) tick_args = args_value.array.elements.items;
                    }
                }
            }
            _ = callFunctionValue(callback, tick_args, env, null) catch {};
            if (env.throw_hit) {
                env.throw_hit = false;
                env.throw_value = .{ .void = {} };
                std.debug.print("Uncaught exception in process.nextTick\n", .{});
                root.exit_code = 1;
                return;
            }
        }
        var i: usize = 0;
        while (i < root.promise_jobs.items.len) {
            const job = root.promise_jobs.items[i];
            if (job == .js_object) {
                if (job.js_object.slotGet("@@native")) |native| {
                    if (native == .string and std.mem.eql(u8, native.string, "Microtask")) {
                        const callback = job.js_object.properties.get("callback") orelse ast.Value{ .void = {} };
                        _ = root.promise_jobs.orderedRemove(i);
                        progress = true;
                        _ = callFunctionValue(callback, &[_]ast.Value{}, env, null) catch {};
                        if (env.throw_hit) {
                            env.throw_hit = false;
                            env.throw_value = .{ .void = {} };
                            std.debug.print("Uncaught exception in microtask\n", .{});
                            root.exit_code = 1;
                        }
                        continue;
                    }
                }
            }
            if (processPromiseReaction(env, root.promise_jobs.items[i])) {
                _ = root.promise_jobs.orderedRemove(i);
                progress = true;
            } else {
                i += 1;
            }
        }
    }
}
fn invokeFunctionNode(func_node: *ast.Node, args: []ast.Value, env: *Environment, this_val: ?ast.Value) anyerror!ast.Value {
    return invokeFunctionNodeWithTarget(func_node, args, env, this_val, null);
}

/// `Construct(ctor, args)` for use by builtins (RegExp species
/// constructors in @@split/@@matchAll): JS functions get a fresh
/// `this` from their .prototype and new.target set; builtin-object
/// constructors dispatch to their constructor method.
pub fn constructFunctionValue(env: *Environment, ctor_val: ast.Value, args: []ast.Value) anyerror!ast.Value {
    if (proxyMod.isProxy(ctor_val)) return try proxyConstruct(env, ctor_val, args);
    if (ctor_val == .js_object and ctor_val.js_object.slotGet("@@class") != null) {
        return try constructClass(env, ctor_val, args);
    }
    if (ctor_val == .function or ctor_val == .closure) {
        const fn_node: *ast.Node = switch (ctor_val) {
            .function => @ptrCast(@alignCast(ctor_val.function)),
            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
            else => unreachable,
        };
        const new_proto: ?*ast.ObjectValue = try env.getFunctionPrototype(fn_node);
        const new_obj = try ast.ObjectValue.initWithProto(env.allocator, new_proto);
        try env.objects.append(env.allocator, new_obj);
        const ne_this = ast.Value{ .js_object = new_obj };
        const result = try invokeFunctionNodeWithTarget(fn_node, args, env, ne_this, ctor_val);
        return switch (result) {
            .void, .null, .boolean, .integer, .float, .string => ne_this,
            else => result,
        };
    }
    if (ctor_val == .object) {
        const ctor_impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(ctor_val.object));
        if (ctor_impl.getMethod("constructor")) |ctor| {
            const result = ctor(args, env);
            if (env.throw_hit) return error.Thrown;
            return switch (result) {
                .value => |val| val,
                .void => .{ .void = {} },
            };
        }
    }
    return try callFunctionValue(ctor_val, args, env, .{ .void = {} });
}

fn invokeFunctionNodeWithTarget(func_node: *ast.Node, args: []ast.Value, env: *Environment, this_val: ?ast.Value, new_target: ?ast.Value) anyerror!ast.Value {
    if (!env.enterCall()) {
        _ = throwError(env, "RangeError", .{ .string = "Maximum call stack size exceeded" });
        return error.Thrown;
    }
    defer env.exitCall();
    if (func_node.* == .GeneratorDeclaration) {
        const gen_decl = func_node.GeneratorDeclaration;
        const gen_obj = try GeneratorObject.init(env.allocator, @ptrCast(func_node), gen_decl.parameters);
        errdefer gen_obj.deinit();
        gen_obj.is_async = gen_decl.is_async;
        var gen_env = try Environment.init(env.allocator, env);
        errdefer gen_env.deinit();
        if (this_val) |tv| {
            try gen_env.set("this", tv);
        }
        for (gen_decl.parameters, 0..) |param, idx| {
            try gen_env.set(param, try resolveArgumentIn(idx, args, gen_decl.param_defaults, &gen_env));
        }
        try bindRestArguments(&gen_env, gen_decl.parameters, gen_decl.rest_param, args);
        try bindArgumentsObject(&gen_env, gen_decl.parameters, gen_decl.rest_param, args);
        env.has_registered_children = true;
        gen_obj.gen_env = @ptrCast(try env.allocator.create(Environment));
        const stored_env: *Environment = @ptrCast(@alignCast(gen_obj.gen_env.?));
        stored_env.* = gen_env;
        try env.generators.append(env.allocator, gen_obj);
        return .{ .generator = gen_obj };
    }
    const traced = func_node.* == .FunctionDeclaration or func_node.* == .ArrowFunction;
    if (traced) {
        const frame_name: []const u8 = switch (func_node.*) {
            .FunctionDeclaration => |f| if (f.name.len > 0) f.name else "<anonymous>",
            else => "<anonymous>",
        };
        env.pushTraceFrame(frame_name, env.root().current_call_line);
    }
    defer if (traced) env.popTraceFrame();
    if (func_node.* == .FunctionDeclaration and func_node.FunctionDeclaration.is_async) {
        return try invokeAsyncFunctionNode(func_node, args, env, this_val);
    }
    if (func_node.* == .ArrowFunction and func_node.ArrowFunction.is_async) {
        return try invokeAsyncFunctionNode(func_node, args, env, this_val);
    }
    if (func_node.* == .FunctionDeclaration) {
        const func = func_node.FunctionDeclaration;
        var call_args = args;
        var call_this = this_val;
        var owned_args: ?*std.ArrayList(ast.Value) = null;
        // Heap-owned so closures created in the body can adopt it; freed
        // right away unless one of them actually captured it. Reused
        // across self tail calls so the trampoline stays allocation-free.
        const func_env = try Environment.initHeap(env.allocator, env);
        defer if (!func_env.captured) {
            func_env.deinit();
            env.allocator.destroy(func_env);
        };
        errdefer if (func_env.throw_hit) {
            env.throw_hit = true;
            env.throw_value = func_env.throw_value;
        };
        func_env.tail_func_node = func_node;
        if (func.body.* == .BlockStatement and bodyHasUseStrict(func.body)) {
            func_env.strict = true;
        }
        var has_param_expressions = false;
        for (func.param_defaults) |default_expr| {
            if (default_expr != null) {
                has_param_expressions = true;
                break;
            }
        }
        func_env.is_parameter_scope = has_param_expressions;
        if (has_param_expressions and !func_env.captured) {
            func_env.captured = true;
            env.has_registered_children = true;
            try env.root().closure_envs.append(env.allocator, func_env);
        }
        while (true) {
            func_env.resetCall();
            errdefer if (owned_args) |owned| {
                owned.deinit(env.allocator);
                env.allocator.destroy(owned);
                owned_args = null;
            };
            try func_env.set("@@new_target", new_target orelse ast.Value{ .void = {} });
            if (func.is_expression and func.name.len > 0 and !func_env.constants.contains(func.name)) {
                try func_env.setConstant(func.name, .{ .function = @ptrCast(func_node) });
                try func_env.sloppy_constants.put(func.name, {});
            }
            for (func.parameters) |param| try func_env.set(param, .{ .hole = {} });
            if (func.rest_param) |rest_name| try func_env.set(rest_name, .{ .hole = {} });
            // Every non-arrow function has an `arguments` binding, whether
            // or not the body mentions it (direct eval can observe it).
            try bindArgumentsObject(func_env, func.parameters, func.rest_param, call_args);
            if (call_this) |tv| {
                // Sloppy-mode `this` coercion: null/undefined become the global
                // object. Strict functions keep the original null/undefined.
                const bound_this: ast.Value = switch (tv) {
                    .null, .void => if (func_env.isStrict()) tv else if (env.globalObject()) |g| ast.Value{ .js_object = g } else tv,
                    else => tv,
                };
                try func_env.set("this", bound_this);
            } else {
                // Plain call: strict functions see `undefined`, sloppy ones the
                // global object (ES 10.2.1.2, OrdinaryCallBindThis).
                const this_arg: ast.Value = .{ .void = {} };
                const bound_this: ast.Value = if (func_env.isStrict())
                    this_arg
                else if (env.globalObject()) |g| .{ .js_object = g } else this_arg;
                try func_env.set("this", bound_this);
            }
            for (func.parameters, 0..) |param, idx| {
                try func_env.set(param, try resolveArgumentIn(idx, call_args, func.param_defaults, func_env));
            }
            try bindRestArguments(func_env, func.parameters, func.rest_param, call_args);
            if (owned_args) |owned| {
                owned.deinit(env.allocator);
                env.allocator.destroy(owned);
                owned_args = null;
            }
            var body_env: ?*Environment = null;
            defer if (body_env) |be| {
                if (!be.captured) {
                    be.deinit();
                    env.allocator.destroy(be);
                }
            };
            const execute_env: *Environment = if (has_param_expressions) blk: {
                const be = try Environment.initHeap(env.allocator, func_env);
                body_env = be;
                break :blk be;
            } else func_env;
            if (func.body.* == .BlockStatement) predeclareLexicals(execute_env, func.body.BlockStatement.statements);
            const result = evaluate(func.body, execute_env) catch |err| {
                if (func_env.throw_hit) {
                    env.throw_hit = true;
                    env.throw_value = func_env.throw_value;
                }
                return err;
            };
            if (execute_env != func_env) {
                if (execute_env.return_hit) func_env.return_hit = true;
                if (execute_env.tail_hit) func_env.tail_hit = true;
                if (execute_env.yield_hit) {
                    func_env.yield_hit = true;
                    func_env.yield_value = execute_env.yield_value;
                }
            }
            if (func_env.throw_hit) {
                env.throw_hit = true;
                env.throw_value = func_env.throw_value;
                return error.Thrown;
            }
            if (func_env.tail_hit) {
                const target = func_env.tail_target;
                const tail_this = func_env.tail_this;
                const pending = func_env.tail_args orelse return .{ .void = {} };
                func_env.tail_hit = false;
                func_env.tail_args = null;
                if (tailTargetMatches(target, func_node)) {
                    call_args = pending.items;
                    call_this = tail_this;
                    owned_args = pending;
                    continue;
                }
                const tail_result = callFunctionValue(target, pending.items, env, tail_this) catch |err| {
                    pending.deinit(env.allocator);
                    env.allocator.destroy(pending);
                    return err;
                };
                pending.deinit(env.allocator);
                env.allocator.destroy(pending);
                return tail_result;
            }
            // A function body falls off the end with `undefined`, not with
            // the completion value of its last statement.
            if (func.body.* == .BlockStatement and !func_env.return_hit) return .{ .void = {} };
            return result;
        }
    }
    if (func_node.* == .ArrowFunction) {
        const func = func_node.ArrowFunction;
        const func_env = try Environment.initHeap(env.allocator, env);
        defer if (!func_env.captured) {
            func_env.deinit();
            env.allocator.destroy(func_env);
        };
        if (func.body.* == .BlockStatement and bodyHasUseStrict(func.body)) {
            func_env.strict = true;
        }
        // Inherit this and new.target from the outer lexical environment
        const lexical_this = env.get("this") orelse (ast.Value){ .void = {} };
        try func_env.set("this", lexical_this);
        const lexical_new_target = if (new_target) |nt| nt else env.get("@@new_target") orelse ast.Value{ .void = {} };
        try func_env.set("@@new_target", lexical_new_target);
        for (func.parameters, 0..) |param, idx| {
            try func_env.set(param, try resolveArgumentIn(idx, args, func.param_defaults, func_env));
        }
        try bindRestArguments(func_env, func.parameters, func.rest_param, args);
        if (func.body.* == .BlockStatement) predeclareLexicals(func_env, func.body.BlockStatement.statements);
        const result = evaluate(func.body, func_env) catch |err| {
            if (func_env.throw_hit) {
                env.throw_hit = true;
                env.throw_value = func_env.throw_value;
            }
            return err;
        };
        if (func_env.throw_hit) {
            env.throw_hit = true;
            env.throw_value = func_env.throw_value;
            return error.Thrown;
        }
        if (func.body.* == .BlockStatement and !func_env.return_hit) return .{ .void = {} };
        return result;
    }
    return error.NotAFunction;
}

fn isAccessorValue(val: ast.Value) bool {
    if (val != .js_object) return false;
    const tag = val.js_object.slotGet("@@native") orelse return false;
    return tag == .string and std.mem.eql(u8, tag.string, "Accessor");
}

fn accessorPart(val: ast.Value, part: []const u8) ?ast.Value {
    if (!isAccessorValue(val)) return null;
    return val.js_object.properties.get(part);
}

/// CopyDataProperties for object spread / rest: own enumerable string and
/// symbol properties, with accessors invoked and their result stored.
fn copyOwnEnumerableProperties(env: *Environment, dest: *ast.ObjectValue, source: *ast.ObjectValue) anyerror!void {
    const keys = try source.getForInKeys(env.allocator, &env.arrays);
    for (keys.elements.items) |key_val| {
        if (key_val != .string) continue;
        const key = key_val.string;
        const value = (try getObjectProperty(env, source, key)) orelse ast.Value{ .void = {} };
        try dest.properties.put(key, value);
    }
    for (env.root().symbols.items) |sym| {
        const key = try ast.symbolPropertyName(env.allocator, sym.property_key);
        env.owned_strings.append(env.allocator, key) catch {};
        if (!source.properties.contains(key)) continue;
        if (!source.descriptorOf(key).enumerable) continue;
        const value = (try getObjectProperty(env, source, key)) orelse ast.Value{ .void = {} };
        try dest.properties.put(key, value);
    }
}

/// Ordinary [[Get]] on a plain object, following the prototype chain and
/// invoking accessors with the original receiver.
pub fn getObjectProperty(env: *Environment, obj: *ast.ObjectValue, key: []const u8) anyerror!?ast.Value {
    var cur: ?*ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get(key)) |v| {
            if (accessorPart(v, "get")) |getter| {
                return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = obj });
            }
            if (isAccessorValue(v)) return null;
            return v;
        }
        if (isPrivateName(key)) {
            if (o.private_brands.get(key)) |v| {
                if (accessorPart(v, "get")) |getter| {
                    return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = obj });
                }
                if (isAccessorValue(v)) return null;
                return v;
            }
        }
        cur = o.prototype;
    }
    return null;
}

/// Append the values produced by the iteration protocol for `iterable`.
const NumericRestKey = struct { index: u32, key: []const u8 };

fn lessNumericRestKey(_: void, a: NumericRestKey, b: NumericRestKey) bool {
    return a.index < b.index;
}

fn isSymbolPropertyKey(env: *Environment, key: []const u8) bool {
    if (!std.mem.startsWith(u8, key, "@@")) return false;
    const fragment = key[2..];
    for (env.root().symbols.items) |sym| {
        if (std.mem.eql(u8, sym.property_key, fragment)) return true;
    }
    return false;
}

fn arrayIndexKey(key: []const u8) ?u32 {
    if (key.len == 0) return null;
    if (key.len > 1 and key[0] == '0') return null;
    for (key) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(u32, key, 10) catch null;
}

fn putRestProperty(env: *Environment, rest_obj: *ast.ObjectValue, source: *ast.ObjectValue, key: []const u8) anyerror!void {
    var rest_val = source.properties.get(key) orelse return;
    if (accessorPart(rest_val, "get")) |getter| {
        rest_val = try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = source });
    } else if (isAccessorValue(rest_val)) {
        rest_val = .{ .void = {} };
    }
    try rest_obj.properties.put(key, rest_val);
}

fn appendIterableValues(env: *Environment, dest: *std.ArrayList(ast.Value), iterable: ast.Value) anyerror!void {
    if (iterable != .js_object) {
        _ = throwError(env, "TypeError", .{ .string = "Spread value is not iterable" });
        return error.Thrown;
    }
    const obj = iterable.js_object;
    const method = (try getObjectProperty(env, obj, "@@iterator")) orelse {
        _ = throwError(env, "TypeError", .{ .string = "Spread value is not iterable" });
        return error.Thrown;
    };
    if (method == .null or method == .void) {
        _ = throwError(env, "TypeError", .{ .string = "Iterator method returned null" });
        return error.Thrown;
    }
    const iterator_val = try callFunctionValue(method, &[_]ast.Value{}, env, iterable);
    // Native iterators (ArrayIterator and friends) return protocol result
    // objects from `next()`.
    if (iterator_val == .iterator) {
        while (true) {
            const next_res = iterator_val.iterator.next(env.allocator, &env.arrays, &env.objects);
            if (next_res != .js_object) break;
            const done_val = next_res.js_object.properties.get("done") orelse ast.Value{ .void = {} };
            if (done_val == .boolean and done_val.boolean) break;
            const item = next_res.js_object.properties.get("value") orelse ast.Value{ .void = {} };
            try dest.append(env.allocator, item);
        }
        return;
    }
    if (iterator_val != .js_object) {
        _ = throwError(env, "TypeError", .{ .string = "Iterator result is not an object" });
        return error.Thrown;
    }
    const iterator = iterator_val.js_object;
    while (true) {
        const next_fn = (try getObjectProperty(env, iterator, "next")) orelse {
            _ = throwError(env, "TypeError", .{ .string = "Iterator has no next method" });
            return error.Thrown;
        };
        const next_res = try callFunctionValue(next_fn, &[_]ast.Value{}, env, iterator_val);
        if (next_res != .js_object) {
            _ = throwError(env, "TypeError", .{ .string = "Iterator result is not an object" });
            return error.Thrown;
        }
        const done_val = (try getObjectProperty(env, next_res.js_object, "done")) orelse ast.Value{ .void = {} };
        const done = switch (done_val) {
            .boolean => |b| b,
            .null, .void => false,
            else => true,
        };
        if (done) break;
        const value = (try getObjectProperty(env, next_res.js_object, "value")) orelse ast.Value{ .void = {} };
        try dest.append(env.allocator, value);
    }
}

fn findAccessorValue(obj: *ast.ObjectValue, key: []const u8) ?ast.Value {
    var cur: ?*ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get(key)) |v| {
            return if (isAccessorValue(v)) v else null;
        }
        cur = o.prototype;
    }
    return null;
}

fn findBrandAccessorValue(env: *Environment, obj: *ast.ObjectValue, key: []const u8) ?ast.Value {
    var cur: ?*ast.ObjectValue = obj;
    while (cur) |o| {
        if (brandGet(env, o, key)) |v| {
            return if (isAccessorValue(v)) v else null;
        }
        cur = o.prototype;
    }
    return null;
}

fn setAccessorProperty(env: *Environment, obj: *ast.ObjectValue, key: []const u8, val: ast.Value) !bool {
    const acc = findAccessorValue(obj, key) orelse return false;
    if (acc.js_object.properties.get("set")) |setter| {
        var setter_args = [_]ast.Value{val};
        _ = try callFunctionValue(setter, &setter_args, env, .{ .js_object = obj });
    }
    return true;
}

/// [[CanPut]] must consult an inherited data property before creating an
/// own property on the receiver.
pub fn canPutProperty(obj: *ast.ObjectValue, key: []const u8) bool {
    var cur: ?*ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get(key)) |v| {
            if (isAccessorValue(v)) return true;
            return o.descriptorOf(key).writable;
        }
        cur = o.prototype;
    }
    return true;
}

/// Accessor assignment ignores the (absent) writable attribute. A missing
/// setter is a no-op in sloppy mode and a TypeError in strict mode.
fn assignAccessorProperty(env: *Environment, obj: *ast.ObjectValue, key: []const u8, val: ast.Value) !bool {
    const acc = findAccessorValue(obj, key) orelse findBrandAccessorValue(env, obj, key) orelse return false;
    if (acc.js_object.properties.get("set")) |setter| {
        var setter_args = [_]ast.Value{val};
        _ = try callFunctionValue(setter, &setter_args, env, .{ .js_object = obj });
    } else if (env.isStrict()) {
        _ = throwError(env, "TypeError", .{ .string = "Cannot set property which has only a getter" });
        return error.Thrown;
    }
    return true;
}

/// Resolve a property on a primitive through its wrapper prototype chain
/// (`"x".constructor === String`, `(1).toFixed`, `true.valueOf`, …).
fn getWrapperProperty(env: *Environment, receiver: ast.Value, wrapper_name: []const u8, prop: []const u8) anyerror!ast.Value {
    if (env.getBuiltinPrototype(wrapper_name)) |proto| {
        var cur: ?*ast.ObjectValue = proto;
        while (cur) |o| {
            if (o.properties.get(prop)) |v| {
                if (accessorPart(v, "get")) |getter| {
                    return try callFunctionValue(getter, &[_]ast.Value{}, env, receiver);
                }
                if (isAccessorValue(v)) return .{ .void = {} };
                return v;
            }
            cur = o.prototype;
        }
    }
    return .{ .void = {} };
}

/// `new Boolean(v)` / `new Number(v)` must produce a wrapper object instead
/// of the primitive returned by the plain constructor call.
fn wrapNewPrimitive(env: *Environment, func_name: []const u8, val: ast.Value) !ast.Value {
    if (std.mem.eql(u8, func_name, "Boolean")) {
        return (try booleanMod.makeBooleanWrapper(env, val)) orelse val;
    }
    if (std.mem.eql(u8, func_name, "Number")) {
        return (try numberMod.makeNumberWrapper(env, val)) orelse val;
    }
    if (std.mem.eql(u8, func_name, "String")) {
        return (try stringMod.makeStringWrapper(env, val)) orelse val;
    }
    return val;
}

fn isReadonlyArrayMethod(method: []const u8) bool {
    const names = [_][]const u8{
        "at",         "concat",     "entries",   "every",     "filter",
        "find",       "findIndex",  "findLast",  "findLastIndex", "flat",
        "flatMap",    "forEach",    "includes",  "indexOf",   "join",
        "keys",       "lastIndexOf", "map",       "reduce",    "reduceRight",
        "slice",      "some",       "toReversed", "toSorted",  "toSpliced",
        "toString",   "values",     "with",
    };
    for (names) |name| {
        if (std.mem.eql(u8, name, method)) return true;
    }
    return false;
}

fn isFunctionProtoMethod(method: []const u8) bool {
    return std.mem.eql(u8, method, "call") or std.mem.eql(u8, method, "apply") or
        std.mem.eql(u8, method, "bind") or std.mem.eql(u8, method, "toString");
}

/// True when `method` is actually reachable through the callable's current
/// [[Prototype]] chain. `Object.setPrototypeOf(fn, null)` must make
/// `fn.call` undefined instead of falling back to Function.prototype.
fn functionProtoHasMethod(env: *Environment, fn_node: *ast.Node, method: []const u8) bool {
    // Without an explicit [[Prototype]] override, keep the built-in
    // Function.prototype behavior (also in minimal environments that do not
    // bootstrap prototypes, such as unit tests).
    if (!env.hasCustomFunctionObjectPrototype(fn_node)) return true;
    const proto = env.getFunctionObjectPrototype(fn_node) orelse return false;
    return findPropertyInChain(proto, method) != null;
}

fn throwNotAFunction(env: *Environment, m: anytype) anyerror!ast.Value {
    const _msg = std.fmt.allocPrint(env.allocator, "{s} is not a function", .{m.method}) catch {
        _ = throwError(env, "TypeError", .{ .string = "is not a function" });
        return error.Thrown;
    };
    defer env.allocator.free(_msg);
    _ = throwError(env, "TypeError", .{ .string = _msg });
    return error.Thrown;
}

fn functionProtoReceiver(env: *Environment, node: *ast.Node) ?ast.Value {
    if (node.* != .Identifier) return null;
    const name = node.Identifier.name;
    if (env.get(name)) |v| return v;
    if (env.getFunction(name)) |fn_node| return .{ .function = @ptrCast(@alignCast(fn_node)) };
    return null;
}

/// Invokes a bound-function wrapper: concatenates the wrapper's bound
/// arguments with the call arguments and unwraps nested bound wrappers until
/// a real function is reached.
pub fn invokeBoundFunction(obj: *ast.ObjectValue, extra_args: []const ast.Value, env: *Environment) anyerror!ast.Value {
    const info = functionMod.extractBoundFunction(obj) orelse return error.NotAFunction;
    var merged = try std.ArrayList(ast.Value).initCapacity(env.allocator, info.bound_args.len + extra_args.len);
    defer merged.deinit(env.allocator);
    try merged.appendSlice(env.allocator, info.bound_args);
    try merged.appendSlice(env.allocator, extra_args);
    if (info.target == .js_object and functionMod.isBoundFunction(info.target.js_object)) {
        return try invokeBoundFunction(info.target.js_object, merged.items, env);
    }
    return try callFunctionValue(info.target, merged.items, env, info.bound_this);
}

/// Invoke a placeholder produced by addMethodStubs. The receiver, when
/// present, is passed first, matching BuiltinObjectImpl method ABI.
fn invokeFunctionHelper(helper: []const u8, args: []const ast.Value, target: ?ast.Value, env: *Environment) anyerror!ast.Value {
    const receiver = target orelse return error.NotAFunction;
    if (std.mem.eql(u8, helper, "bind")) {
        const this_arg: ast.Value = if (args.len > 0) args[0] else .{ .void = {} };
        const bound_args: []const ast.Value = if (args.len > 1) args[1..] else &[_]ast.Value{};
        return .{ .js_object = functionMod.makeBoundFunction(env, receiver, this_arg, bound_args) };
    }

    const this_arg: ast.Value = if (args.len > 0) args[0] else .{ .void = {} };
    var call_args = std.ArrayList(ast.Value).initCapacity(env.allocator, if (args.len > 1) args.len - 1 else 0) catch return error.OutOfMemory;
    defer call_args.deinit(env.allocator);
    if (std.mem.eql(u8, helper, "call")) {
        if (args.len > 1) call_args.appendSlice(env.allocator, args[1..]) catch return error.OutOfMemory;
    } else if (std.mem.eql(u8, helper, "apply")) {
        if (args.len > 1 and args[1] == .array) {
            call_args.appendSlice(env.allocator, args[1].array.elements.items) catch return error.OutOfMemory;
        }
    } else return error.NotAFunction;
    return try callFunctionValue(receiver, call_args.items, env, this_arg);
}

fn dispatchObjectPrototypeMethod(stub_name: []const u8, this_val: ast.Value, args: []const ast.Value, env: *Environment) anyerror!ast.Value {
    if (std.mem.eql(u8, stub_name, "toString")) {
        if (this_val == .js_object) {
            var tag_cur: ?*ast.ObjectValue = this_val.js_object;
            while (tag_cur) |o| {
                if (o.properties.get("@@toStringTag") orelse o.slotGet("@@toStringTag")) |tag| {
                    if (tag == .string) {
                        const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{tag.string});
                        env.owned_strings.append(env.allocator, text) catch {};
                        return .{ .string = text };
                    }
                }
                tag_cur = o.prototype;
            }
            if (this_val.js_object.slotGet("@@type")) |tag| {
                if (tag == .string) {
                    // Typed arrays report their concrete constructor name
                    // (stored as @@proto_name on the prototype), not the
                    // shared "TypedArray" internal tag.
                    if (std.mem.eql(u8, tag.string, "TypedArray")) {
                        var cur: ?*ast.ObjectValue = this_val.js_object.prototype;
                        while (cur) |o| {
                            if (o.slotGet("@@proto_name")) |pn| {
                                if (pn == .string) {
                                    const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{pn.string});
                                    env.owned_strings.append(env.allocator, text) catch {};
                                    return .{ .string = text };
                                }
                            }
                            cur = o.prototype;
                        }
                    }
                    const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{tag.string});
                    env.owned_strings.append(env.allocator, text) catch {};
                    return .{ .string = text };
                }
            }
        }
        if (this_val == .array) return .{ .string = "[object Array]" };
        if (this_val == .function or this_val == .closure) return .{ .string = "[object Function]" };
        if (this_val == .regexp) return .{ .string = "[object RegExp]" };
        if (this_val == .null) return .{ .string = "[object Null]" };
        if (this_val == .void) return .{ .string = "[object Undefined]" };
        if (this_val == .symbol) return .{ .string = "[object Symbol]" };
        if (this_val == .string) return .{ .string = "[object String]" };
        if (this_val == .integer or this_val == .float) return .{ .string = "[object Number]" };
        if (this_val == .boolean) return .{ .string = "[object Boolean]" };
        if (this_val == .big_int) return .{ .string = "[object BigInt]" };
        if (this_val == .object) {
            // Namespace objects (Intl, Math, JSON, ...) report their own
            // name; constructors report as functions.
            const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(this_val.object));
            if (std.mem.eql(u8, impl.name, "Intl") or std.mem.eql(u8, impl.name, "Math") or
                std.mem.eql(u8, impl.name, "JSON") or std.mem.eql(u8, impl.name, "Reflect") or
                std.mem.eql(u8, impl.name, "Temporal"))
            {
                const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{impl.name});
                env.owned_strings.append(env.allocator, text) catch {};
                return .{ .string = text };
            }
            return .{ .string = "[object Function]" };
        }
        return .{ .string = "[object Object]" };
    }
    if (std.mem.eql(u8, stub_name, "valueOf")) return this_val;
    if (std.mem.eql(u8, stub_name, "propertyIsEnumerable")) {
        const key = if (args.len > 0) try ocKeyString(args[0], env) else return .{ .boolean = false };
        if (this_val == .js_object) {
            if (!this_val.js_object.properties.contains(key)) return .{ .boolean = false };
            if (this_val.js_object.slotGet("@@class") != null and
                (std.mem.eql(u8, key, "name") or std.mem.eql(u8, key, "length")))
            {
                return .{ .boolean = false };
            }
            return .{ .boolean = this_val.js_object.descriptorOf(key).enumerable };
        }
        if (this_val == .array) {
            if (std.fmt.parseInt(usize, key, 10) catch null) |index| {
                var num_buf: [32]u8 = undefined;
                const canonical = std.fmt.bufPrint(&num_buf, "{d}", .{index}) catch "_";
                if (std.mem.eql(u8, key, canonical) and index < this_val.array.elements.items.len) {
                    return .{ .boolean = this_val.array.elements.items[index] != .hole };
                }
            }
            if (this_val.array.extras) |extras| {
                if (extras.properties.contains(key)) return .{ .boolean = extras.descriptorOf(key).enumerable };
            }
            return .{ .boolean = false };
        }
        if (this_val == .regexp) {
            if (this_val.regexp.extras) |extras| {
                if (extras.properties.contains(key)) return .{ .boolean = extras.descriptorOf(key).enumerable };
            }
            return .{ .boolean = false };
        }
        return .{ .boolean = false };
    }
    if (std.mem.eql(u8, stub_name, "hasOwnProperty")) {
        const key = if (args.len > 0) try ocKeyString(args[0], env) else return .{ .boolean = false };
        if (this_val == .regexp) return .{ .boolean = regexpMod.hasOwn(this_val.regexp, key) };
        if (this_val == .js_object) return .{ .boolean = this_val.js_object.properties.contains(key) };
        if (this_val == .function or this_val == .closure) {
            const fn_node: *ast.Node = switch (this_val) {
                .function => @ptrCast(@alignCast(this_val.function)),
                .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                else => unreachable,
            };
            if (env.isFunctionPropertyDeleted(fn_node, key)) return .{ .boolean = false };
            if (env.getFunctionProperty(fn_node, key) != null) return .{ .boolean = true };
            if (std.mem.eql(u8, key, "name") or std.mem.eql(u8, key, "length")) return .{ .boolean = true };
            if (std.mem.eql(u8, key, "prototype") and fn_node.* == .FunctionDeclaration) return .{ .boolean = true };
            return .{ .boolean = false };
        }
        if (this_val == .array) {
            if (std.mem.eql(u8, key, "length")) return .{ .boolean = true };
            if (this_val.array.extras) |extras| {
                if (extras.properties.contains(key)) return .{ .boolean = true };
            }
            if (std.fmt.parseInt(usize, key, 10) catch null) |index| {
                if (index < this_val.array.elements.items.len) {
                    return .{ .boolean = this_val.array.elements.items[index] != .hole };
                }
                return .{ .boolean = false };
            }
            return .{ .boolean = false };
        }
        return .{ .boolean = false };
    }
    if (std.mem.eql(u8, stub_name, "isPrototypeOf")) {
        if (this_val == .null or this_val == .void) {
            _ = throwError(env, "TypeError", .{ .string = "Object.prototype.isPrototypeOf called on null or undefined" });
            return error.Thrown;
        }
        if (args.len == 0 or this_val != .js_object) return .{ .boolean = false };
        var cur = objectProtoChainHead(env, args[0]);
        while (cur) |o| {
            if (o == this_val.js_object) return .{ .boolean = true };
            cur = o.prototype;
        }
        return .{ .boolean = false };
    }
    if (std.mem.eql(u8, stub_name, "__defineGetter__") or std.mem.eql(u8, stub_name, "__defineSetter__")) {
        const is_getter = std.mem.eql(u8, stub_name, "__defineGetter__");
        if (this_val == .null or this_val == .void) {
            _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__defineGetter__ called on null or undefined" });
            return error.Thrown;
        }
        if (this_val != .js_object) return .{ .void = {} };
        if (args.len < 2) {
            _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__defineGetter__ requires a getter function" });
            return error.Thrown;
        }
        if (!isCallableValue(args[1])) {
            _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__defineGetter__: getter must be a function" });
            return error.Thrown;
        }
        const key = try ocKeyString(args[0], env);
        const obj = this_val.js_object;
        var accessor: *ast.ObjectValue = undefined;
        if (obj.properties.get(key)) |existing| {
            if (isAccessorValue(existing)) {
                accessor = existing.js_object;
            } else {
                if (!obj.descriptorOf(key).configurable) {
                    _ = throwError(env, "TypeError", .{ .string = "Cannot redefine property" });
                    return error.Thrown;
                }
                accessor = try ast.ObjectValue.init(env.allocator);
                errdefer accessor.deinit();
                try env.objects.append(env.allocator, accessor);
                try accessor.slotSet("@@native", .{ .string = "Accessor" });
                try accessor.properties.put("get", .{ .void = {} });
                try accessor.properties.put("set", .{ .void = {} });
            }
        } else {
            accessor = try ast.ObjectValue.init(env.allocator);
            errdefer accessor.deinit();
            try env.objects.append(env.allocator, accessor);
            try accessor.slotSet("@@native", .{ .string = "Accessor" });
            try accessor.properties.put("get", .{ .void = {} });
            try accessor.properties.put("set", .{ .void = {} });
        }
        try accessor.properties.put(if (is_getter) "get" else "set", args[1]);
        try obj.properties.put(key, .{ .js_object = accessor });
        try obj.setDescriptor(key, .{ .writable = false, .enumerable = true, .configurable = true });
        return .{ .void = {} };
    }
    if (std.mem.eql(u8, stub_name, "__lookupGetter__") or std.mem.eql(u8, stub_name, "__lookupSetter__")) {
        const part = if (std.mem.eql(u8, stub_name, "__lookupGetter__")) "get" else "set";
        if (this_val == .null or this_val == .void) {
            _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__lookupGetter__ called on null or undefined" });
            return error.Thrown;
        }
        if (args.len == 0 or this_val != .js_object) return .{ .void = {} };
        const key = try ocKeyString(args[0], env);
        var cur: ?*ast.ObjectValue = this_val.js_object;
        while (cur) |o| {
            if (o.properties.get(key)) |v| {
                if (accessorPart(v, part)) |f| {
                    if (f == .void) return .{ .void = {} };
                    return f;
                }
                return .{ .void = {} };
            }
            cur = o.prototype;
        }
        return .{ .void = {} };
    }
    if (std.mem.eql(u8, stub_name, "toLocaleString")) {
        if (this_val == .null or this_val == .void) {
            _ = throwError(env, "TypeError", .{ .string = "Object.prototype.toLocaleString called on null or undefined" });
            return error.Thrown;
        }
        if (this_val == .js_object) {
            var cur: ?*ast.ObjectValue = this_val.js_object;
            while (cur) |o| {
                if (o.properties.get("toString")) |f| {
                    if (objectPrototypeMod.isObjectPrototypeMethodStub(f)) |n| {
                        if (std.mem.eql(u8, n, "toString")) {
                            return try dispatchObjectPrototypeMethod("toString", this_val, args, env);
                        }
                    }
                    const call_args = try env.allocator.alloc(ast.Value, args.len);
                    @memcpy(call_args, args);
                    const r = try callFunctionValue(f, call_args, env, this_val);
                    if (r == .string) return r;
                    if (coercion.toStringValue(env.allocator, r)) |s| {
                        env.owned_strings.append(env.allocator, s) catch {};
                        return .{ .string = s };
                    }
                    return try dispatchObjectPrototypeMethod("toString", this_val, args, env);
                }
                cur = o.prototype;
            }
        }
        return try dispatchObjectPrototypeMethod("toString", this_val, args, env);
    }
    return .{ .void = {} };
}

/// First link of `value`'s prototype chain (the object `[[Prototype]]`
/// reads would return), for `Object.prototype.isPrototypeOf`.
fn objectProtoChainHead(env: *Environment, value: ast.Value) ?*ast.ObjectValue {
    const object_proto = env.objectPrototype();
    return switch (value) {
        .js_object => |o| o.prototype,
        .array => |arr| if (arr.prototype_set) arr.prototype else env.arrayPrototype(),
        .function => |f| env.getFunctionObjectPrototype(@ptrCast(@alignCast(f))),
        .closure => |cl| env.getFunctionObjectPrototype(@ptrCast(@alignCast(cl.func_node))),
        .generator => |g| env.getFunctionObjectPrototype(@ptrCast(@alignCast(g.func_node))),
        .object => env.functionPrototype() orelse object_proto,
        .regexp => |re| regexpMod.effectivePrototype(env, re) orelse object_proto,
        .symbol => env.getBuiltinPrototype("Symbol") orelse object_proto,
        .big_int => env.getBuiltinPrototype("BigInt") orelse object_proto,
        .string => env.getBuiltinPrototype("String") orelse object_proto,
        .integer, .float => env.getBuiltinPrototype("Number") orelse object_proto,
        .boolean => env.getBuiltinPrototype("Boolean") orelse object_proto,
        else => null,
    };
}

pub fn createBuiltinFunctionStub(env: *Environment, builtin_name: []const u8) !ast.Value {
    const root = env.root();
    if (root.builtin_stub_cache == null) {
        root.builtin_stub_cache = std.StringHashMap(ast.Value).init(root.allocator);
    }
    if (root.builtin_stub_cache) |*cache| {
        if (cache.get(builtin_name)) |cached| return cached;
    }
    const stub = try ast.ObjectValue.init(env.allocator);
    errdefer stub.deinit();
    try env.objects.append(env.allocator, stub);
    if (env.functionPrototype()) |fp| stub.prototype = fp;
    try stub.slotSet("@@native", .{ .string = "BuiltinFunction" });
    try stub.slotSet("@@callable", .{ .boolean = true });
    try stub.slotSet("@@builtin", .{ .string = builtin_name });
    const short_name = if (std.mem.lastIndexOfScalar(u8, builtin_name, '.')) |dot| builtin_name[dot + 1 ..] else builtin_name;
    try stub.properties.put("name", .{ .string = short_name });
    try stub.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
    const declared_length: i64 = builtinsTypes.builtinFunctionLength(builtin_name) orelse 0;
    try stub.properties.put("length", .{ .integer = declared_length });
    try stub.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
    const value: ast.Value = .{ .js_object = stub };
    if (root.builtin_stub_cache) |*cache| cache.put(builtin_name, value) catch {};
    return value;
}

pub fn createBuiltinMethodStub(env: *Environment, builtin_name: []const u8, method_name: []const u8) !ast.Value {
    const stub = try ast.ObjectValue.init(env.allocator);
    errdefer stub.deinit();
    try env.objects.append(env.allocator, stub);
    if (env.functionPrototype()) |fp| stub.prototype = fp;
    try stub.slotSet("@@native", .{ .string = "BuiltinMethod" });
    try stub.slotSet("@@callable", .{ .boolean = true });
    try stub.slotSet("@@builtin", .{ .string = builtin_name });
    try stub.slotSet("@@method", .{ .string = method_name });
    try stub.slotSet("@@static", .{ .boolean = true });
    // Function-object metadata: `name` always, `length` always (the
    // declared length, the central builtin table, or 0).
    try stub.properties.put("name", .{ .string = builtinsTypes.builtinMethodDisplayName(builtin_name, method_name) });
    try stub.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
    var declared_length: i64 = 0;
    if (env.getBuiltinObject(builtin_name)) |impl| {
        if (impl.getMethodEntry(method_name)) |entry| {
            if (entry.length) |declared| declared_length = declared;
        }
    }
    if (declared_length == 0) {
        if (builtinsTypes.builtinMethodLength(builtin_name, method_name)) |known| declared_length = known;
    }
    try stub.properties.put("length", .{ .integer = declared_length });
    try stub.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
    // Namespace constructors (`Intl.NumberFormat`, `Temporal.PlainDate`):
    // the method itself is a constructor with an explicit prototype.
    // Resolve the prototype by method name, or by `builtin.method` for
    // dotted registrations, and expose it as `.prototype`.
    var proto_found: ?*ast.ObjectValue = null;
    if (env.isExplicitBuiltinPrototype(method_name)) {
        proto_found = env.getBuiltinPrototype(method_name);
    } else if (env.getBuiltinObject(method_name) != null) {
        proto_found = env.getBuiltinPrototype(method_name);
    }
    if (proto_found == null) {
        const dotted = std.fmt.allocPrint(env.allocator, "{s}.{s}", .{ builtin_name, method_name }) catch null;
        if (dotted) |candidate| {
            defer env.allocator.free(candidate);
            if (env.isExplicitBuiltinPrototype(candidate) or env.getBuiltinObject(candidate) != null) {
                proto_found = env.getBuiltinPrototype(candidate);
            }
        }
    }
    if (proto_found) |proto_obj| {
        try stub.properties.put("prototype", .{ .js_object = proto_obj });
        try stub.setDescriptor("prototype", .{ .writable = true, .enumerable = false, .configurable = false });
    }
    // Namespace constructors also carry their own statics
    // (`Intl.NumberFormat.supportedLocalesOf`): attach a stub per
    // registered static of the constructor's impl.
    if (env.getBuiltinObject(method_name)) |ctor_impl| {
        for (ctor_impl.statics) |entry| {
            const static_stub = try createBuiltinMethodStub(env, ctor_impl.name, entry.name);
            try stub.properties.put(entry.name, static_stub);
            try stub.setDescriptor(entry.name, .{ .writable = true, .enumerable = false, .configurable = true });
        }
    }
    return .{ .js_object = stub };
}

pub fn createBuiltinInstanceMethodStub(env: *Environment, builtin_name: []const u8, method_name: []const u8) !ast.Value {
    const stub = try createBuiltinMethodStub(env, builtin_name, method_name);
    try stub.js_object.slotSet("@@static", .{ .boolean = false });
    return stub;
}

pub fn invokeBuiltinMethodStub(stub: *ast.ObjectValue, args: []const ast.Value, receiver: ?ast.Value, env: *Environment) anyerror!ast.Value {
    const builtin_name = switch (stub.slotGet("@@builtin") orelse return error.NotAFunction) {
        .string => |s| s,
        else => return error.NotAFunction,
    };
    const method_name = switch (stub.slotGet("@@method") orelse return error.NotAFunction) {
        .string => |s| s,
        else => return error.NotAFunction,
    };
    if (std.mem.eql(u8, builtin_name, "Function")) {
        const target = receiver orelse return error.NotAFunction;
        const this_arg: ast.Value = if (args.len > 0) args[0] else .{ .void = {} };
        if (std.mem.eql(u8, method_name, "call")) {
            const call_args: []ast.Value = if (args.len > 1) @constCast(args[1..]) else &[_]ast.Value{};
            return try callFunctionValue(target, call_args, env, this_arg);
        }
        if (std.mem.eql(u8, method_name, "apply")) {
            var call_args = std.ArrayList(ast.Value).initCapacity(env.allocator, if (args.len > 1 and args[1] == .array) args[1].array.elements.items.len else 0) catch return error.OutOfMemory;
            defer call_args.deinit(env.allocator);
            if (args.len > 1) {
                if (args[1] == .array) {
                    try call_args.appendSlice(env.allocator, args[1].array.elements.items);
                } else if (args[1] != .void and args[1] != .null) {
                    _ = throwError(env, "TypeError", .{ .string = "Function.prototype.apply: arguments list must be an array" });
                    return error.Thrown;
                }
            }
            return try callFunctionValue(target, call_args.items, env, this_arg);
        }
        if (std.mem.eql(u8, method_name, "bind")) {
            const bound_args: []const ast.Value = if (args.len > 1) args[1..] else &[_]ast.Value{};
            return .{ .js_object = functionMod.makeBoundFunction(env, target, this_arg, bound_args) };
        }
    }
    const builtin = env.getBuiltinObject(builtin_name) orelse return error.NotAFunction;
    const is_static = if (stub.slotGet("@@static")) |flag| flag == .boolean and flag.boolean else false;
    const method = if (is_static)
        builtin.getStaticMethod(method_name) orelse return error.NotAFunction
    else
        builtin.getMethod(method_name) orelse return error.NotAFunction;

    // Static stubs never receive `this`; prototype method stubs take an
    // explicit receiver from Function.prototype.call/apply/bind.
    // Primitive wrapper objects (new String/Number/Boolean) are unwrapped so
    // the shared prototype methods receive the primitive they operate on.
    var effective_receiver = receiver;
    if (!is_static) {
        if (receiver) |recv| {
            if (recv == .js_object) {
                if (recv.js_object.slotGet("@@primitive")) |prim| {
                    switch (prim) {
                        .string, .integer, .float, .boolean => effective_receiver = prim,
                        else => {},
                    }
                }
            }
            // Generic Array.prototype methods accept array-likes and strings.
            // Mutating methods are excluded because their writes would be lost.
            // Search methods iterate present indices themselves so huge
            // sparse lengths never densify.
            const is_sparse_search = std.mem.eql(u8, method_name, "indexOf") or std.mem.eql(u8, method_name, "lastIndexOf") or std.mem.eql(u8, method_name, "includes") or std.mem.eql(u8, method_name, "every") or std.mem.eql(u8, method_name, "some") or std.mem.eql(u8, method_name, "reduce") or std.mem.eql(u8, method_name, "reduceRight");
            if (!is_sparse_search and std.mem.eql(u8, builtin_name, "Array") and isReadonlyArrayMethod(method_name)) {
                if (arrayLikeMod.toArray(env, recv)) |arr| effective_receiver = .{ .array = arr };
            }
        }
    }
    var call_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, args.len + @intFromBool(!is_static and effective_receiver != null));
    defer call_args.deinit(env.allocator);
    if (!is_static) if (effective_receiver) |recv| try call_args.append(env.allocator, recv);
    try call_args.appendSlice(env.allocator, args);
    env.throw_hit = false;
    const result = method(call_args.items, env);
    if (env.throw_hit) return error.Thrown;
    return switch (result) {
        .value => |v| v,
        .void => .{ .void = {} },
    };
}

fn callSymbolPrototypeMethod(method: []const u8, receiver: ast.Value, arg_nodes: []*ast.Node, env: *Environment) anyerror!ast.Value {
    const proto = env.getBuiltinPrototype("Symbol") orelse return .{ .void = {} };
    const stub = proto.properties.get(method) orelse return .{ .void = {} };
    var args = try evaluateArgs(arg_nodes, env);
    defer args.deinit(env.allocator);
    return try callFunctionValue(stub, args.items, env, receiver);
}

fn evaluateFunctionPrototypeMethod(method: []const u8, receiver: ast.Value, arg_nodes: []*ast.Node, env: *Environment) anyerror!ast.Value {
    var args = try std.ArrayList(ast.Value).initCapacity(env.allocator, arg_nodes.len);
    defer args.deinit(env.allocator);
    for (arg_nodes) |n| try args.append(env.allocator, try evaluate(n, env));

    const this_arg: ast.Value = if (args.items.len > 0) args.items[0] else .{ .void = {} };
    if (std.mem.eql(u8, method, "toString")) {
        var receiver_arg = [_]ast.Value{receiver};
        const res = functionObjectMod.toStringValue(&receiver_arg, env);
        return switch (res) {
            .value => |v| v,
            .void => .{ .void = {} },
        };
    }
    if (std.mem.eql(u8, method, "bind")) {
        const bound_args: []const ast.Value = if (args.items.len > 1) args.items[1..] else &[_]ast.Value{};
        return .{ .js_object = functionMod.makeBoundFunction(env, receiver, this_arg, bound_args) };
    }

    var call_args = try std.ArrayList(ast.Value).initCapacity(env.allocator, if (args.items.len > 1) args.items.len - 1 else 0);
    defer call_args.deinit(env.allocator);
    if (std.mem.eql(u8, method, "call")) {
        if (args.items.len > 1) try call_args.appendSlice(env.allocator, args.items[1..]);
    } else if (args.items.len > 1 and args.items[1] == .array) {
        try call_args.appendSlice(env.allocator, args.items[1].array.elements.items);
    }

    if (receiver == .js_object) {
        if (objectPrototypeMod.isBuiltinMethod(receiver)) |stub| {
            return try invokeBuiltinMethodStub(stub, call_args.items, this_arg, env);
        }
        if (functionMod.isBoundFunction(receiver.js_object)) {
            return try invokeBoundFunction(receiver.js_object, call_args.items, env);
        }
    }
    return try callFunctionValue(receiver, call_args.items, env, this_arg);
}

fn ocIsNullish(v: ast.Value) bool {
    return v == .void or v == .null;
}

pub fn ocKeyString(value: ast.Value, env: *Environment) anyerror![]const u8 {
    return switch (value) {
        .string => |s| s,
        .integer => |i| blk: {
            var buf: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
            const owned = try env.allocator.dupe(u8, s);
            env.owned_strings.append(env.allocator, owned) catch {};
            break :blk owned;
        },
        .float => |f| blk: {
            var buf: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{f}) catch return error.OutOfMemory;
            const owned = try env.allocator.dupe(u8, s);
            env.owned_strings.append(env.allocator, owned) catch {};
            break :blk owned;
        },
        .symbol => |sym| blk: {
            const prop_name = try ast.symbolPropertyName(env.allocator, sym.property_key);
            env.owned_strings.append(env.allocator, prop_name) catch {};
            break :blk prop_name;
        },
        .boolean => if (value.boolean) "true" else "false",
        .null => "null",
        .void => "undefined",
        .big_int => |big| blk: {
            const s = big.toString(env.allocator) catch return error.OutOfMemory;
            env.owned_strings.append(env.allocator, s) catch {};
            break :blk s;
        },
        else => blk: {
            const prim = try toPrimitiveForAddition(value, env);
            if (std.meta.eql(prim, value)) return error.InvalidIndex;
            break :blk try ocKeyString(prim, env);
        },
    };
}

fn ocMember(value: ast.Value, property: []const u8, env: *Environment) anyerror!ast.Value {
    if (proxyMod.isProxy(value)) return try proxyGet(env, value, property, value);
    if (typedArrayMod.isManaged(value)) {
        if (typedArrayMod.isDetachedAccessor(value, property)) {
            _ = throwError(env, "TypeError", .{ .string = "Cannot perform DataView.prototype accessor on a detached ArrayBuffer" });
            return error.Thrown;
        }
        return typedArrayMod.getMember(value, property);
    }
    if (value == .array) {
        if (std.mem.eql(u8, property, "length")) {
            return .{ .integer = @intCast(value.array.elements.items.len) };
        }
        // Own properties stored in extras (match results: index/input/
        // groups, user-assigned props) shadow Array.prototype methods.
        if (value.array.extras) |extras| {
            if (extras.properties.get(property)) |v| return v;
        }
        const builtin_obj = env.getBuiltinObject("Array") orelse return error.UndefinedObject;
        if (builtin_obj.getMethod(property)) |_| {
            return .{ .object = @ptrCast(builtin_obj) };
        }
        return .{ .void = {} };
    }
    if (value == .iterator) return .{ .void = {} };
    if (value == .string) {
        if (std.mem.eql(u8, property, "length")) {
            return .{ .integer = @as(i64, @intCast(builtinsTypes.utf16Length(value.string))) };
        }
        return try getWrapperProperty(env, value, "String", property);
    }
    if (value == .regexp) return try regexpMod.getPropertyEnv(env, value.regexp, property);
    if (value == .js_object) {
        if (objectPrototypeMod.isBuiltinMethod(value) != null and std.mem.eql(u8, property, "toString")) {
            if (env.getBuiltinPrototype("Function")) |fp| {
                if (fp.properties.get("toString")) |v| return v;
            }
        }
        if (isPrivateName(property)) {
            var cur: ?*ast.ObjectValue = value.js_object;
            while (cur) |o| {
                if (brandGet(env, o, property)) |v| {
                    if (isAccessorValue(v)) {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = value.js_object });
                        }
                        return .{ .void = {} };
                    }
                    return v;
                }
                cur = o.prototype;
            }
            _ = throwNoPrivateBrand(env, property);
            return error.Thrown;
        }
        var cur: ?*ast.ObjectValue = value.js_object;
        while (cur) |o| {
            if (o.properties.get(property)) |v| {
                if (accessorPart(v, "get")) |getter| {
                    return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = value.js_object });
                }
                if (isAccessorValue(v)) return .{ .void = {} };
                return v;
            }
            cur = o.prototype;
        }
        return .{ .void = {} };
    }
    if (value == .object) {
        const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(value.object));
        // `path.posix` is the same namespace object on POSIX hosts.
        if (std.mem.eql(u8, bObjPtr.name, "path") and std.mem.eql(u8, property, "posix")) {
            return value;
        }
        if (std.mem.eql(u8, property, "prototype")) {
            if (std.mem.eql(u8, bObjPtr.name, "Object")) {
                if (env.objectPrototype()) |proto| return .{ .js_object = proto };
            } else if (std.mem.eql(u8, bObjPtr.name, "Array")) {
                if (env.arrayPrototype()) |proto| return .{ .js_object = proto };
            } else if (std.mem.eql(u8, bObjPtr.name, "Function")) {
                if (env.functionPrototype()) |proto| return .{ .js_object = proto };
            }
        }
        if (std.mem.eql(u8, bObjPtr.name, "RegExp") and std.mem.eql(u8, property, "@@species")) {
            const getter = regexpMod.makeSpeciesGetterValue(env);
            if (getter == .js_object) return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
            return value;
        }
        if (eventEmitterMod.staticProperty(env, value, property)) |prop_val| return prop_val;
        if (bObjPtr.getProperty(property)) |prop_val| return prop_val;
        return .{ .void = {} };
    }
    return error.InvalidMemberAccess;
}

/// ES HasProperty for an integer index, evaluated live (own or inherited,
/// dense or extras/accessor). Index methods use this instead of a
/// snapshot so properties added or exposed during iteration are seen.
/// Takes an optional environment: when supplied and the receiver is a
/// dense array without an explicit prototype link, the builtin
/// `Array.prototype` is consulted as the final inherited link (where
/// conformance tests install indexed data properties).
pub fn ocHasIndexEnv(value: ast.Value, index: usize, env: ?*Environment) bool {
    return ocHasIndexInner(value, index, env);
}

pub fn ocHasIndex(value: ast.Value, index: usize) bool {
    return ocHasIndexInner(value, index, null);
}

fn ocHasIndexInner(value: ast.Value, index: usize, env: ?*Environment) bool {
    if (value == .string) {
        // Index by code point, matching sourceLength/getAtPresent.
        var i: usize = 0;
        var n: usize = 0;
        while (i < value.string.len) {
            if (n == index) return true;
            i += std.unicode.utf8ByteSequenceLength(value.string[i]) catch 1;
            n += 1;
        }
        return false;
    }
    if (value == .array) {
        const a = value.array;
        if (a.extras) |extras| {
            var buf: [32]u8 = undefined;
            const k = std.fmt.bufPrint(&buf, "{d}", .{index}) catch return false;
            if (extras.properties.contains(k)) return true;
        }
        if (index < a.elements.items.len and a.elements.items[index] != .hole) return true;
        // Inherited indices (e.g. Array.prototype[1]) still count.
        var cur: ?*ast.ObjectValue = if (a.prototype_set) a.prototype else null;
        while (cur) |o| {
            var buf: [32]u8 = undefined;
            const k = std.fmt.bufPrint(&buf, "{d}", .{index}) catch return false;
            if (o.properties.contains(k)) return true;
            cur = o.prototype;
        }
        if (env) |e| {
            if (e.getBuiltinPrototype("Array")) |proto| {
                var buf: [32]u8 = undefined;
                const k = std.fmt.bufPrint(&buf, "{d}", .{index}) catch return false;
                if (proto.properties.contains(k)) return true;
            }
        }
        return false;
    }
    if (value == .js_object) {
        // String wrapper objects: indices delegate to the primitive.
        const obj = value.js_object;
        if (obj.slotGet("@@type")) |tag| {
            if (tag == .string and std.mem.eql(u8, tag.string, "String")) {
                if (obj.slotGet("@@primitive")) |prim| {
                    if (prim == .string) return ocHasIndex(prim, index);
                }
            }
        }
        var buf: [32]u8 = undefined;
        const k = std.fmt.bufPrint(&buf, "{d}", .{index}) catch return false;
        var cur: ?*ast.ObjectValue = obj;
        while (cur) |o| {
            if (o.properties.contains(k)) return true;
            cur = o.prototype;
        }
        return false;
    }
    if (value == .object) {
        // Builtin objects (e.g. arguments object is js_object; typed
        // arrays go through ocIndex elsewhere). No generic indices.
        return false;
    }
    return false;
}

pub fn ocIndex(value: ast.Value, index_val: ast.Value, env: *Environment) anyerror!ast.Value {
    if (proxyMod.isProxy(value)) {
        const key = try ocKeyString(index_val, env);
        return try proxyGet(env, value, key, value);
    }
    if (typedArrayMod.isTypedArray(value)) {
        return typedArrayMod.getIndex(value, index_val, env);
    }
    if (value == .js_object) {
        const key = try ocKeyString(index_val, env);
        var cur: ?*ast.ObjectValue = value.js_object;
        while (cur) |o| {
            if (o.properties.get(key)) |v| {
                if (accessorPart(v, "get")) |getter| {
                    return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = value.js_object });
                }
                if (isAccessorValue(v)) return .{ .void = {} };
                return v;
            }
            if (isPrivateName(key)) {
                if (brandGet(env, o, key)) |v| {
                    if (isAccessorValue(v)) {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, .{ .js_object = value.js_object });
                        }
                        return .{ .void = {} };
                    }
                    return v;
                }
            }
            cur = o.prototype;
        }
        return .{ .void = {} };
    }
    if (value == .array) {
        if (index_val == .integer and index_val.integer >= 0) {
            const i: usize = @intCast(index_val.integer);
            // Accessors installed via Object.defineProperty live in extras
            // and shadow the dense element (spec [[Get]] order).
            if (value.array.extras) |extras| {
                var buf: [32]u8 = undefined;
                const k = std.fmt.bufPrint(&buf, "{d}", .{i}) catch "";
                if (extras.properties.get(k)) |v| {
                    if (accessorPart(v, "get")) |getter| {
                        return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                    }
                    if (isAccessorValue(v)) return .{ .void = {} };
                    return v;
                }
            }
            if (i < value.array.elements.items.len) {
                const v = value.array.elements.items[i];
                if (v != .hole) return v;
                // Hole falls through to the inherited chain below.
            } else {
                // Out-of-range hole: inherited chain still applies.
            }
            {
                var buf: [32]u8 = undefined;
                const k = std.fmt.bufPrint(&buf, "{d}", .{i}) catch "";
                var cur: ?*ast.ObjectValue = if (value.array.prototype_set) value.array.prototype else env.getBuiltinPrototype("Array");
                while (cur) |o| {
                    if (o.properties.get(k)) |v| {
                        if (accessorPart(v, "get")) |getter| {
                            return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                        }
                        if (isAccessorValue(v)) return .{ .void = {} };
                        return v;
                    }
                    cur = o.prototype;
                }
            }
            return .{ .void = {} };
        }
        if (index_val == .string) {
            if (value.array.extras) |extras| {
                if (extras.properties.get(index_val.string)) |v| {
                    if (accessorPart(v, "get")) |getter| {
                        return try callFunctionValue(getter, &[_]ast.Value{}, env, value);
                    }
                    if (isAccessorValue(v)) return .{ .void = {} };
                    return v;
                }
            }
        }
        return .{ .void = {} };
    }
    if (value == .object) {
        const key = try ocKeyString(index_val, env);
        const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(value.object));
        if (index_val == .symbol and std.mem.eql(u8, key, "@@species") and (std.mem.eql(u8, bObjPtr.name, "RegExp") or std.mem.eql(u8, bObjPtr.name, "Array"))) {
            return value;
        }
        if (bObjPtr.getProperty(key)) |prop_val| return prop_val;
        return .{ .void = {} };
    }
    return .{ .void = {} };
}

fn ocCall(current: ast.Value, receiver: ?ast.Value, args: []ast.Value, env: *Environment, method_name: []const u8) anyerror!ast.Value {
    switch (current) {
        .function, .closure, .generator => return try callFunctionValue(current, args, env, receiver),
        .js_object => return try callFunctionValue(current, args, env, receiver),
        .object => {
            const recv = receiver orelse return error.NotAFunction;
            const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(current.object));
            const md = bObjPtr.getMethod(method_name) orelse return error.NotAFunction;
            var list = try std.ArrayList(ast.Value).initCapacity(env.allocator, args.len + 1);
            defer list.deinit(env.allocator);
            try list.append(env.allocator, recv);
            try list.appendSlice(env.allocator, args);
            env.throw_hit = false;
            const res = md(list.items, env);
            if (env.throw_hit) return error.Thrown;
            return switch (res) {
                .value => |v| v,
                .void => .{ .void = {} },
            };
        },
        else => return error.NotAFunction,
    }
}
fn tailOwner(env: *Environment) ?*Environment {
    var current: ?*Environment = env;
    while (current) |e| {
        if (e.tail_func_node != null) return e;
        current = e.outer;
    }
    return null;
}

fn isTailCallable(value: ast.Value) bool {
    return switch (value) {
        .function, .closure, .object, .js_object => true,
        else => false,
    };
}

fn tailTargetMatches(target: ast.Value, func_node: *ast.Node) bool {
    return switch (target) {
        .function => |fn_ptr| @as(*ast.Node, @ptrCast(@alignCast(fn_ptr))) == func_node,
        .closure => |cl| @as(*ast.Node, @ptrCast(@alignCast(cl.func_node))) == func_node,
        else => false,
    };
}

/// Prepare a return expression for the enclosing function frame when it is
/// an ordinary or direct call. The frame loop turns a matching call into an
/// iteration instead of growing the native stack.
fn tryPrepareTailCall(node: *ast.Node, env: *Environment) anyerror!bool {
    const owner = tailOwner(env) orelse return false;
    if (owner.tail_forbid != 0) return false;

    var target: ast.Value = .{ .void = {} };
    var this_val: ast.Value = .{ .void = {} };
    var found = false;

    switch (node.*) {
        .FunctionCall => |fc| {
            if (env.withBase(fc.name)) |with_obj| {
                if (with_obj.properties.get(fc.name)) |value| {
                    target = value;
                    this_val = .{ .js_object = with_obj };
                    found = true;
                }
            }
            if (!found) {
                if (env.get(fc.name)) |value| {
                    target = value;
                    found = true;
                } else if (env.getFunctionWithModuleFallback(fc.name)) |fn_node| {
                    target = .{ .function = @ptrCast(fn_node) };
                    found = true;
                }
            }
            if (!found or !isTailCallable(target)) return false;

            var evaluated = try evaluateArgs(fc.arguments, env);
            errdefer evaluated.deinit(env.allocator);
            const stored = try env.allocator.create(std.ArrayList(ast.Value));
            stored.* = evaluated;
            owner.tail_hit = true;
            owner.tail_target = target;
            owner.tail_this = this_val;
            owner.tail_args = stored;
            return true;
        },
        .DirectCall => |dc| {
            target = try evaluate(dc.callee, env);
            if (!isTailCallable(target)) return false;
            var evaluated = try evaluateArgs(dc.arguments, env);
            errdefer evaluated.deinit(env.allocator);
            const stored = try env.allocator.create(std.ArrayList(ast.Value));
            stored.* = evaluated;
            owner.tail_hit = true;
            owner.tail_target = target;
            owner.tail_this = .{ .void = {} };
            owner.tail_args = stored;
            return true;
        },
        .ConditionalExpression => |c| {
            const cond_val = try evaluate(c.condition, env);
            const branch = if (valueTruthy(cond_val)) c.consequent else c.alternate;
            return tryPrepareTailCall(branch, env);
        },
        .BinaryExpression => |b| {
            switch (b.operator) {
                .And, .Or, .Nullish => {
                    const left_val = try evaluate(b.left, env);
                    const truthy = valueTruthy(left_val);
                    const short = switch (b.operator) {
                        .And => !truthy,
                        .Or => truthy,
                        else => left_val != .null and left_val != .void,
                    };
                    if (short) return false;
                    return tryPrepareTailCall(b.right, env);
                },
                else => return false,
            }
        },
        else => return false,
    }
}

/// True when a function body's directive prologue contains `"use strict"`.
/// Used by both the AST evaluator and the VM to decide `this` binding.
pub fn bodyHasUseStrict(body: *const ast.Node) bool {
    if (body.* != .BlockStatement) return false;
    for (body.BlockStatement.statements) |stmt| {
        if (stmt.* != .StringLiteral) break;
        // Template literals and parenthesized strings are not directives.
        if (stmt.StringLiteral.from_template or stmt.StringLiteral.parenthesized or stmt.StringLiteral.has_escape) break;
        if (std.mem.eql(u8, stmt.StringLiteral.value, "use strict")) return true;
    }
    return false;
}

pub fn callFunctionValue(val: ast.Value, args: []ast.Value, env: *Environment, this_val: ?ast.Value) anyerror!ast.Value {
    switch (val) {
        .function => |fn_ptr| {
            const func_node: *ast.Node = @ptrCast(@alignCast(fn_ptr));
            return try invokeFunctionNode(func_node, args, env, this_val);
        },
        .closure => |cl| {
            const scope: *Environment = @ptrCast(@alignCast(cl.env));
            const func_node: *ast.Node = @ptrCast(@alignCast(cl.func_node));
            return invokeFunctionNode(func_node, args, scope, this_val) catch |err| {
                // The captured scope is not necessarily the caller frame; make
                // the pending JS throw visible where the call was made.
                if (scope.throw_hit) {
                    if (scope != env) {
                        env.throw_hit = true;
                        env.throw_value = scope.throw_value;
                        // Do not leave a stale pending throw on the captured
                        // scope: the caller owns it now and may catch it.
                        scope.throw_hit = false;
                        scope.throw_value = .{ .void = {} };
                    }
                }
                return err;
            };
        },
        .generator => |gen| {
            return .{ .generator = gen };
        },
        .object => |obj| {
            const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj));
            if ((env.getBuiltin(bObjPtr.name) orelse bObjPtr.getMethod("constructor"))) |builtin_fn| {
                env.throw_hit = false;
                const result = builtin_fn(args, env);
                if (env.throw_hit) return error.Thrown;
                return switch (result) {
                    .value => |v| v,
                    .void => .{ .void = {} },
                };
            }
            _ = throwError(env, "TypeError", .{ .string = "value is not a function" });
            return error.Thrown;
        },
        .js_object => |obj| {
            if (symbolMod.isSymbolNamespace(obj)) {
                const result = symbolMod.SymbolConstructor(args, env);
                if (env.throw_hit) return error.Thrown;
                return switch (result) {
                    .value => |v| v,
                    .void => .{ .void = {} },
                };
            }
            if (obj.slotGet("@@native")) |native| {
                if (native == .string and std.mem.eql(u8, native.string, "BuiltinFunction")) {
                    const builtin_name = switch (obj.slotGet("@@builtin") orelse return error.NotAFunction) {
                        .string => |s| s,
                        else => return error.NotAFunction,
                    };
                    const builtin_fn = env.getBuiltin(builtin_name) orelse return error.NotAFunction;
                    env.throw_hit = false;
                    const prev_indirect = env.eval_indirect;
                    if (std.mem.eql(u8, builtin_name, "eval")) env.eval_indirect = true;
                    defer env.eval_indirect = prev_indirect;
                    const result = builtin_fn(args, env);
                    if (env.throw_hit) return error.Thrown;
                    return switch (result) {
                        .value => |v| v,
                        .void => .{ .void = {} },
                    };
                }
            }
            if (objectPrototypeMod.isObjectPrototypeMethodStub(val)) |stub_name| {
                return try dispatchObjectPrototypeMethod(stub_name, this_val orelse ast.Value{ .void = {} }, args, env);
            }
            if (proxyMod.isProxy(.{ .js_object = obj })) {
                return try proxyApply(env, .{ .js_object = obj }, args, this_val);
            }
            if (promiseMod.isResolver(.{ .js_object = obj })) {
                promiseMod.callResolver(env, obj, args);
                return .{ .void = {} };
            }
            if (functionMod.isBoundFunction(obj)) return try invokeBoundFunction(obj, args, env);
            if (objectPrototypeMod.isFunctionHelper(.{ .js_object = obj })) |helper| {
                return try invokeFunctionHelper(helper, args, this_val, env);
            }
            if (objectPrototypeMod.isBuiltinMethod(.{ .js_object = obj })) |stub| {
                return try invokeBuiltinMethodStub(stub, args, this_val, env);
            }
            if (obj.slotGet("@@native")) |native| {
                if (native == .string and std.mem.eql(u8, native.string, "ProxyRevoke")) {
                    if (obj.slotGet("@@proxy")) |proxy| proxyMod.revokeProxy(proxy);
                    return .{ .void = {} };
                }
            }
            _ = throwError(env, "TypeError", .{ .string = "value is not a function" });
            return error.Thrown;
        },
        else => {
            _ = throwError(env, "TypeError", .{ .string = "value is not a function" });
            return error.Thrown;
        },
    }
}

fn parseProgramNoFree(source: []const u8, env_: *Environment) !struct { statements: []*ast.Node, parser: Parser } {
    var lexer = Lexer.init(source);
    var parser = try Parser.init(&lexer, env_.allocator);
    const statements = try parser.parseProgram();
    return .{ .statements = statements, .parser = parser };
}

fn collectForAwaitValues(env: *Environment, iterable: ast.Value) !*ast.ArrayObject {
    const values = try ast.ArrayObject.init(env.allocator);
    errdefer values.deinit();

    switch (iterable) {
        .array => |arr| {
            for (arr.elements.items) |item| {
                try values.elements.append(env.allocator, try awaitValue(env, item));
            }
        },
        .string => |s| {
            var i: usize = 0;
            while (i < s.len) {
                const cp_len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
                try values.elements.append(env.allocator, .{ .string = s[i .. i + cp_len] });
                i += cp_len;
            }
        },
        .generator => |gen| {
            while (true) {
                const next_raw = try evaluateGeneratorNext(gen, env);
                const next_res = try awaitValue(env, next_raw);
                if (next_res != .js_object) break;
                const done = next_res.js_object.properties.get("done") orelse ast.Value{ .boolean = true };
                if (done == .boolean and done.boolean) break;
                const value = next_res.js_object.properties.get("value") orelse ast.Value{ .void = {} };
                try values.elements.append(env.allocator, try awaitValue(env, value));
            }
        },
        .iterator => |iter| {
            while (true) {
                const next_res = iter.next(env.allocator, &env.arrays, &env.objects);
                if (next_res != .js_object) break;
                const done = next_res.js_object.properties.get("done") orelse ast.Value{ .boolean = true };
                if (done == .boolean and done.boolean) break;
                const value = next_res.js_object.properties.get("value") orelse ast.Value{ .void = {} };
                try values.elements.append(env.allocator, try awaitValue(env, value));
            }
        },
        .js_object => |obj| {
            if (obj.properties.get("@@asyncIterator")) |iter_fn| {
                const iterator = try callFunctionValue(iter_fn, &[_]ast.Value{}, env, .{ .js_object = obj });
                if (iterator != .js_object) return error.TypeError;
                try collectForAwaitIterator(env, values, iterator.js_object);
            } else if (obj.properties.get("@@iterator")) |iter_fn| {
                const iterator = try callFunctionValue(iter_fn, &[_]ast.Value{}, env, .{ .js_object = obj });
                if (iterator != .js_object) return error.TypeError;
                try collectForAwaitIterator(env, values, iterator.js_object);
            } else {
                return error.TypeError;
            }
        },
        else => return error.TypeError,
    }
    try env.arrays.append(env.allocator, values);
    return values;
}

fn collectForAwaitIterator(env: *Environment, values: *ast.ArrayObject, iterator: *ast.ObjectValue) !void {
    while (true) {
        const next_fn = iterator.properties.get("next") orelse break;
        const next_raw = try callFunctionValue(next_fn, &[_]ast.Value{}, env, .{ .js_object = iterator });
        const next_res = try awaitValue(env, next_raw);
        if (next_res != .js_object) break;
        const done = next_res.js_object.properties.get("done") orelse ast.Value{ .boolean = true };
        if (done == .boolean and done.boolean) break;
        const value = next_res.js_object.properties.get("value") orelse ast.Value{ .void = {} };
        try values.elements.append(env.allocator, try awaitValue(env, value));
    }
}

fn wrapAsyncGeneratorResult(gen: *GeneratorObject, env: *Environment, value: ast.Value) !ast.Value {
    if (!gen.is_async) return value;
    return promiseMod.createResolved(env, value);
}

pub fn evaluateGeneratorNext(gen: *GeneratorObject, caller_env: *Environment) anyerror!ast.Value {
    const result = evaluateGeneratorNextSync(gen, caller_env) catch |err| {
        if (!gen.is_async) return err;
        const reason = blk: {
            if (caller_env.throw_hit) {
                const value = caller_env.throw_value;
                caller_env.throw_hit = false;
                caller_env.throw_value = .{ .void = {} };
                break :blk value;
            }
            if (gen.gen_env) |env_ptr| {
                const gen_env: *Environment = @ptrCast(@alignCast(env_ptr));
                if (gen_env.throw_hit) {
                    const value = gen_env.throw_value;
                    gen_env.throw_hit = false;
                    gen_env.throw_value = .{ .void = {} };
                    break :blk value;
                }
            }
            break :blk ast.Value{ .string = "Error" };
        };
        gen.done = true;
        if (gen.gen_env) |done_env_ptr| {
            const done_env: *Environment = @ptrCast(@alignCast(done_env_ptr));
            done_env.deinit();
            gen.allocator.destroy(done_env);
            gen.gen_env = null;
        }
        return promiseMod.createRejected(caller_env, reason);
    };
    return wrapAsyncGeneratorResult(gen, caller_env, result);
}

fn evaluateGeneratorNextSync(gen: *GeneratorObject, caller_env: *Environment) anyerror!ast.Value {
    if (gen.done) {
        // Return {value: undefined, done: true}
        var result = ast.ObjectValue.init(caller_env.allocator) catch return .{ .void = {} };
        errdefer result.deinit();
        result.properties.put("value", .{ .void = {} }) catch {};
        result.properties.put("done", .{ .boolean = true }) catch {};
        caller_env.objects.append(caller_env.allocator, result) catch {
            result.deinit();
            return .{ .void = {} };
        };
        return .{ .js_object = result };
    }

    const gen_node = @as(*ast.Node, @ptrCast(@alignCast(gen.func_node)));
    const gen_decl = gen_node.GeneratorDeclaration;
    const body = gen_decl.body;

    // Get or create the generator's persistent environment
    var gen_env: *Environment = undefined;
    if (gen.gen_env) |existing_env| {
        gen_env = @ptrCast(@alignCast(existing_env));
        gen_env.is_generator = true;
        gen_env.is_async_generator = gen.is_async;
    } else {
        // First call: create and store the environment
        var new_env = try Environment.init(caller_env.allocator, caller_env);
        new_env.is_generator = true;
        new_env.is_async_generator = gen.is_async;
        for (gen_decl.parameters, 0..) |param, idx| {
            _ = idx;
            try new_env.set(param, .{ .void = {} });
        }
        caller_env.has_registered_children = true;
        gen.gen_env = @ptrCast(try caller_env.allocator.create(Environment));
        gen_env = @ptrCast(@alignCast(gen.gen_env.?));
        gen_env.* = new_env;
    }

    // Reset flags for this next() call
    gen_env.return_hit = false;
    gen_env.yield_hit = false;
    if (gen.sent) |sent_value| {
        gen.sent = null;
        if (gen.suspended_assign) |assign_name| {
            gen.suspended_assign = null;
            gen_env.values.put(assign_name, sent_value) catch {};
        }
        if (gen_env.pattern_yield_suspended) {
            if (gen_env.pattern_yield_sent_len < gen_env.pattern_yield_sent.len) {
                gen_env.pattern_yield_sent[gen_env.pattern_yield_sent_len] = sent_value;
                gen_env.pattern_yield_sent_len += 1;
            }
            gen_env.pattern_yield_ordinal = 0;
            gen_env.pattern_yield_suspended = false;
        }
    }
    // yield_star_* are NOT reset here — managed by the yield* handler

    // Get statements from body
    const statements: []const *ast.Node = switch (body.*) {
        .BlockStatement => |b| b.statements,
        else => &[_]*ast.Node{body},
    };

    var result: ast.Value = .{ .void = {} };
    var returned_value = false;

    // Evaluate statements starting from current IP.
    while (gen.ip < statements.len) {
        const stmt = statements[gen.ip];

        if (stmt.* == .ReturnStatement) {
            const ret_stmt = stmt.ReturnStatement;
            if (ret_stmt.value) |val| {
                result = try evaluate(val, gen_env);
            } else {
                result = .{ .void = {} };
            }
            if (gen.is_async) result = try awaitValue(gen_env, result);
            gen.done = true;
            returned_value = true;
            break;
        }

        // Reset loop-caught flag before evaluating — loops that catch yield will set it.
        gen_env.yield_caught_by_loop = false;
        gen_env.pattern_yield_ordinal = 0;
        result = evaluate(stmt, gen_env) catch |err| {
            if (err == error.GeneratorSuspended) {
                const yielded = gen_env.yield_value;
                gen_env.yield_hit = false;
                var suspended = ast.ObjectValue.init(caller_env.allocator) catch return .{ .void = {} };
                suspended.properties.put("value", yielded) catch {};
                suspended.properties.put("done", .{ .boolean = false }) catch {};
                caller_env.objects.append(caller_env.allocator, suspended) catch {
                    suspended.deinit();
                    return .{ .void = {} };
                };
                return .{ .js_object = suspended };
            }
            return err;
        };

        // ThrowStatement reports through the pending-throw protocol; an
        // uncaught throw inside a generator must abort next().
        if (gen_env.throw_hit) {
            caller_env.throw_hit = true;
            caller_env.throw_value = gen_env.throw_value;
            gen_env.throw_hit = false;
            gen_env.throw_value = .{ .void = {} };
            gen.done = true;
            if (gen.gen_env) |done_env_ptr| {
                const done_env: *Environment = @ptrCast(@alignCast(done_env_ptr));
                done_env.deinit();
                gen.allocator.destroy(done_env);
                gen.gen_env = null;
            }
            return error.Thrown;
        }

        // Check if a yield happened. A loop handler may have consumed yield_hit
        // (reset it to false) and set yield_caught_by_loop=true instead, so we
        // save the flag before any resets.
        const yield_caught = gen_env.yield_caught_by_loop;

        if (gen_env.yield_hit or yield_caught) {
            const yielded = gen_env.yield_value;
            gen_env.yield_hit = false;
            gen_env.yield_caught_by_loop = false;

            if (!yield_caught) {
                // Simple yield not inside a loop — advance past this statement.
                gen.ip += 1;
                // `var v = yield e` / `v = yield e`: the statement already
                // ran with the yielded value standing in for the yield
                // expression; remember the binding so the next sent value
                // can replace it on resume.
                gen.suspended_assign = switch (stmt.*) {
                    .VariableDeclaration => |v| if (v.value) |val| (if (val.* == .YieldExpression and !val.YieldExpression.is_star) v.name else null) else null,
                    .LetDeclaration => |v| if (v.value) |val| (if (val.* == .YieldExpression and !val.YieldExpression.is_star) v.name else null) else null,
                    .ConstantDeclaration => |v| if (v.value) |val| (if (val.* == .YieldExpression and !val.YieldExpression.is_star) v.name else null) else null,
                    .Assignment => |a| if (a.value.* == .YieldExpression and !a.value.YieldExpression.is_star) a.name else null,
                    else => null,
                };
            }
            // else: loop caught the yield — gen.ip stays on the same statement
            // so the next next() re-enters the loop.

            var result_obj = ast.ObjectValue.init(caller_env.allocator) catch return .{ .void = {} };
            errdefer result_obj.deinit();
            result_obj.properties.put("value", yielded) catch {};
            result_obj.properties.put("done", .{ .boolean = false }) catch {};
            caller_env.objects.append(caller_env.allocator, result_obj) catch {
                result_obj.deinit();
                return .{ .void = {} };
            };
            return .{ .js_object = result_obj };
        }

        // Statement completed without yielding — check for stale yield_caught_by_loop
        // from nested loops that completed normally, then advance past it.
        gen_env.yield_caught_by_loop = false;
        gen_env.pattern_yield_sent_len = 0;
        gen_env.pattern_yield_ordinal = 0;
        gen.ip += 1;

        if (gen_env.return_hit) {
            // A return occurred inside the generator — generator is done.
            // result holds the return value.
            if (gen.is_async) result = try awaitValue(gen_env, result);
            gen.done = true;
            // Free gen_env immediately when generator completes
            if (gen.gen_env) |done_env_ptr| {
                const done_env: *Environment = @ptrCast(@alignCast(done_env_ptr));
                done_env.deinit();
                gen.allocator.destroy(done_env);
                gen.gen_env = null;
            }
            var done_result = ast.ObjectValue.init(caller_env.allocator) catch return .{ .void = {} };
            errdefer done_result.deinit();
            done_result.properties.put("value", result) catch {};
            done_result.properties.put("done", .{ .boolean = true }) catch {};
            caller_env.objects.append(caller_env.allocator, done_result) catch {
                done_result.deinit();
                return .{ .void = {} };
            };
            return .{ .js_object = done_result };
        }
    }

    // No more statements - generator is done
    if (gen.ip >= statements.len) {
        gen.done = true;
    }

    // Free gen_env immediately when generator completes
    if (gen.gen_env) |done_env_ptr| {
        const done_env: *Environment = @ptrCast(@alignCast(done_env_ptr));
        done_env.deinit();
        gen.allocator.destroy(done_env);
        gen.gen_env = null;
    }

    // Return {value: result, done: true} — result holds the return value if a ReturnStatement was hit
    var done_result = ast.ObjectValue.init(caller_env.allocator) catch return .{ .void = {} };
    errdefer done_result.deinit();
    done_result.properties.put("value", if (returned_value) result else .{ .void = {} }) catch {};
    done_result.properties.put("done", .{ .boolean = true }) catch {};
    caller_env.objects.append(caller_env.allocator, done_result) catch {
        done_result.deinit();
        return .{ .void = {} };
    };
    return .{ .js_object = done_result };
}

fn closePatternRecords(env: *Environment) ?ast.Value {
    const close_fn = env.getBuiltin("@@destructureClose") orelse return null;
    var records: [16]?*ast.ObjectValue = undefined;
    const count = @min(env.pattern_record_count, records.len);
    var i: usize = 0;
    while (i < count) : (i += 1) records[i] = env.pattern_records[i];
    var first_error: ?ast.Value = null;
    // Patterns registered outer-first; an abrupt generator return unwinds
    // innermost-first, and outer closers must observe a throw completion.
    i = count;
    while (i > 0) {
        i -= 1;
        if (records[i]) |rec| {
            if (first_error) |thrown| {
                env.throw_hit = true;
                env.throw_value = thrown;
            }
            var close_args = [_]ast.Value{.{ .js_object = rec }};
            _ = close_fn(&close_args, env);
            if (env.throw_hit) {
                const thrown = env.throw_value;
                env.throw_hit = false;
                env.throw_value = .{ .void = {} };
                if (first_error == null) first_error = thrown;
            }
        }
    }
    if (first_error) |thrown| {
        env.throw_hit = true;
        env.throw_value = thrown;
    }
    return first_error;
}

pub fn evaluateGeneratorReturn(gen: *GeneratorObject, caller_env: *Environment, args: []ast.Value) anyerror!ast.Value {
    const result = try evaluateGeneratorReturnSync(gen, caller_env, args);
    return wrapAsyncGeneratorResult(gen, caller_env, result);
}

fn evaluateGeneratorReturnSync(gen: *GeneratorObject, caller_env: *Environment, args: []ast.Value) anyerror!ast.Value {
    const value = if (args.len > 0) args[0] else @as(ast.Value, .{ .void = {} });

    if (gen.done) {
        var result = ast.ObjectValue.init(caller_env.allocator) catch return .{ .void = {} };
        errdefer result.deinit();
        result.properties.put("value", value) catch {};
        result.properties.put("done", .{ .boolean = true }) catch {};
        caller_env.objects.append(caller_env.allocator, result) catch {
            result.deinit();
            return .{ .void = {} };
        };
        return .{ .js_object = result };
    }

    gen.done = true;
    if (gen.gen_env) |env_ptr| {
        const done_env: *Environment = @ptrCast(@alignCast(env_ptr));
        const close_error = closePatternRecords(done_env);
        done_env.deinit();
        gen.allocator.destroy(done_env);
        gen.gen_env = null;
        if (close_error) |thrown| {
            caller_env.throw_hit = true;
            caller_env.throw_value = thrown;
            return error.Thrown;
        }
    }

    var result = ast.ObjectValue.init(caller_env.allocator) catch return .{ .void = {} };
    errdefer result.deinit();
    result.properties.put("value", value) catch {};
    result.properties.put("done", .{ .boolean = true }) catch {};
    caller_env.objects.append(caller_env.allocator, result) catch {
        result.deinit();
        return .{ .void = {} };
    };
    return .{ .js_object = result };
}

pub fn evaluateGeneratorThrow(gen: *GeneratorObject, caller_env: *Environment, args: []ast.Value) anyerror!ast.Value {
    const result = evaluateGeneratorThrowSync(gen, caller_env, args) catch |err| {
        if (!gen.is_async) return err;
        const reason = if (caller_env.throw_hit)
            caller_env.throw_value
        else if (args.len > 0)
            args[0]
        else
            ast.Value{ .string = "Error" };
        caller_env.throw_hit = false;
        caller_env.throw_value = .{ .void = {} };
        return promiseMod.createRejected(caller_env, reason);
    };
    return wrapAsyncGeneratorResult(gen, caller_env, result);
}

fn evaluateGeneratorThrowSync(gen: *GeneratorObject, caller_env: *Environment, args: []ast.Value) anyerror!ast.Value {
    _ = caller_env;
    _ = args;

    if (gen.done) {
        return error.ExceptionThrown;
    }

    gen.done = true;
    if (gen.gen_env) |env_ptr| {
        const done_env: *Environment = @ptrCast(@alignCast(env_ptr));
        _ = closePatternRecords(done_env);
        done_env.deinit();
        gen.allocator.destroy(done_env);
        gen.gen_env = null;
    }

    return error.ExceptionThrown;
}

/// `eval(code)` — parses and evaluates `code` as Lou source in the current
/// environment. Throws SyntaxError on parse failure.
fn findDisposeMethod(env: *Environment, val: ast.Value, is_async: bool) anyerror!?ast.Value {
    if (val != .js_object) return null;
    const keys: []const []const u8 = if (is_async) &.{ "@@asyncDispose", "@@dispose" } else &.{"@@dispose"};
    var cur: ?*ast.ObjectValue = val.js_object;
    while (cur) |o| {
        for (keys) |k| {
            if (o.properties.get(k)) |p| {
                if (isAccessorValue(p)) {
                    if (accessorPart(p, "get")) |getter| {
                        return try callFunctionValue(getter, &[_]ast.Value{}, env, val);
                    }
                    return null;
                }
                return p;
            }
        }
        cur = o.prototype;
    }
    return null;
}

fn disposeOneEntry(env: *Environment, entry: env_mod.DisposableEntry) ?ast.Value {
    if (entry.method) |m| {
        env.throw_hit = false;
        env.throw_value = .{ .void = {} };
        const res = callFunctionValue(m, &[_]ast.Value{}, env, entry.value) catch {
            if (env.throw_hit) {
                const e = env.throw_value;
                env.throw_hit = false;
                env.throw_value = .{ .void = {} };
                return e;
            }
            return .{ .string = "Error" };
        };
        if (env.throw_hit) {
            const e = env.throw_value;
            env.throw_hit = false;
            env.throw_value = .{ .void = {} };
            return e;
        }
        if (entry.is_async) {
            _ = awaitValue(env, res) catch {
                if (env.throw_hit) {
                    const e = env.throw_value;
                    env.throw_hit = false;
                    env.throw_value = .{ .void = {} };
                    return e;
                }
            };
            if (env.throw_hit) {
                const e = env.throw_value;
                env.throw_hit = false;
                env.throw_value = .{ .void = {} };
                return e;
            }
        }
        return null;
    }
    cleanupMod.disposeValue(env, entry.value);
    return null;
}

fn disposeEnvDisposables(env: *Environment, suppress_errors: bool) void {
    var first_err: ?ast.Value = null;
    while (env.disposables.pop()) |entry| {
        if (disposeOneEntry(env, entry)) |e| {
            if (first_err == null) first_err = e;
        }
    }
    if (!suppress_errors) {
        if (first_err) |fv| {
            env.throw_hit = true;
            env.throw_value = fv;
        }
    }
}

/// Dispose values registered by top-level `using` declarations on `env`.
pub fn disposePendingDisposables(env: *Environment) void {
    disposeEnvDisposables(env, false);
}

pub fn predeclareLexicals(env: *Environment, statements: []*ast.Node) void {
    for (statements) |stmt| {
        switch (stmt.*) {
            .LetDeclaration => |v| env.declareLexical(v.name) catch {},
            .ConstantDeclaration => |c| env.declareLexical(c.name) catch {},
            .UsingDeclaration => |v| env.declareLexical(v.name) catch {},
            else => {},
        }
    }
    // Function and script entry also instantiate every `var` binding in the
    // body before the first statement runs. Nested block entries do not.
    if (env.scope_kind != .block) hoistVars(env, statements);
}

fn hoistedVarTarget(env: *Environment) *Environment {
    var target = env;
    while (target.scope_kind == .block) {
        target = target.outer orelse break;
    }
    return target;
}

fn declareHoistedVar(env: *Environment, name: []const u8) void {
    const target = hoistedVarTarget(env);
    if (target.values.contains(name) or target.constants.contains(name)) return;
    target.setVar(name, .{ .void = {} }) catch {};
}

fn hoistVarsInStatements(env: *Environment, statements: []const *ast.Node, top_level: bool) void {
    for (statements) |stmt| {
        switch (stmt.*) {
            .VariableDeclaration => |v| declareHoistedVar(env, v.name),
            .FunctionDeclaration => |f| if (top_level and f.name.len > 0 and env.getFunction(f.name) == null) {
                env.setFunction(f.name, stmt) catch {};
            },
            .BlockStatement => |b| hoistVarsInStatements(env, b.statements, false),
            .LabeledStatement => |l| hoistVarsInStatements(env, &[_]*ast.Node{l.body}, false),
            .WithStatement => |w| hoistVarsInStatements(env, &[_]*ast.Node{w.body}, false),
            .IfStatement => |i| {
                hoistVarsInStatements(env, &[_]*ast.Node{i.consequence}, false);
                if (i.alternative) |alt| hoistVarsInStatements(env, &[_]*ast.Node{alt}, false);
            },
            .WhileLoop => |w| hoistVarsInStatements(env, &[_]*ast.Node{w.body}, false),
            .DoWhileLoop => |d| hoistVarsInStatements(env, &[_]*ast.Node{d.body}, false),
            .ForLoop => |f| {
                if (f.init) |init| hoistVarsInStatements(env, &[_]*ast.Node{init}, false);
                hoistVarsInStatements(env, &[_]*ast.Node{f.body}, false);
            },
            .ForOfLoop => |f| {
                if (f.kind == .Var) declareHoistedVar(env, f.variable);
                hoistVarsInStatements(env, &[_]*ast.Node{f.body}, false);
            },
            .ForInLoop => |f| {
                if (f.kind == .Var) declareHoistedVar(env, f.variable);
                hoistVarsInStatements(env, &[_]*ast.Node{f.body}, false);
            },
            .SwitchStatement => |s| for (s.cases) |case_node| {
                if (case_node.* == .SwitchCase) hoistVarsInStatements(env, &[_]*ast.Node{case_node.SwitchCase.consequent}, false);
            },
            .TryCatchFinally => |t| {
                hoistVarsInStatements(env, &[_]*ast.Node{t.body}, false);
                if (t.catch_body) |cb| hoistVarsInStatements(env, &[_]*ast.Node{cb}, false);
                if (t.finally_body) |fb| hoistVarsInStatements(env, &[_]*ast.Node{fb}, false);
            },
            else => {},
        }
    }
}

pub fn hoistVars(env: *Environment, statements: []const *ast.Node) void {
    hoistVarsInStatements(env, statements, true);
}

fn throwReferenceError(env: *Environment, name: []const u8) anyerror!ast.Value {
    const allocated = std.fmt.allocPrint(env.allocator, "{s} is not defined", .{name}) catch null;
    if (allocated) |msg| env.owned_strings.append(env.allocator, msg) catch {};
    _ = throwError(env, "ReferenceError", .{ .string = allocated orelse "Identifier is not defined" });
    return error.Thrown;
}

fn throwTdzValue(env: *Environment, name: []const u8) ast.Value {
    const allocated = std.fmt.allocPrint(env.allocator, "Cannot access '{s}' before initialization", .{name}) catch null;
    if (allocated) |msg| env.owned_strings.append(env.allocator, msg) catch {};
    _ = throwError(env, "ReferenceError", .{ .string = allocated orelse "Cannot access variable before initialization" });
    return .{ .void = {} };
}

/// Early error for eval code: `break`/`continue` may only target
/// loops and labels inside the eval program itself.
fn validateEvalBreakContinue(stmts: []const *ast.Node, allocator: std.mem.Allocator) bool {
    const Ctx = struct {
        alloc: std.mem.Allocator,
        loop_depth: usize = 0,
        break_depth: usize = 0,
        break_labels: *std.ArrayList([]const u8),
        loop_labels: *std.ArrayList([]const u8),
    };
    const contains = struct {
        fn in(list: []const []const u8, label: []const u8) bool {
            for (list) |existing| {
                if (std.mem.eql(u8, existing, label)) return true;
            }
            return false;
        }
    }.in;
    var break_labels = std.ArrayList([]const u8).empty;
    defer break_labels.deinit(allocator);
    var loop_labels = std.ArrayList([]const u8).empty;
    defer loop_labels.deinit(allocator);
    const walk: *const fn (*ast.Node, Ctx) bool = struct {
        fn walk(node: *ast.Node, ctx: Ctx) bool {
            return switch (node.*) {
                .BlockStatement => |b| blk: {
                    for (b.statements) |stmt| {
                        if (!walk(stmt, ctx)) break :blk false;
                    }
                    break :blk true;
                },
                .BreakStatement => |b| if (b.label) |label| contains(ctx.break_labels.items, label) else ctx.break_depth > 0,
                .ContinueStatement => |c| if (c.label) |label| contains(ctx.loop_labels.items, label) else ctx.loop_depth > 0,
                .LabeledStatement => |ls| blk: {
                    ctx.break_labels.append(ctx.alloc, ls.label) catch {};
                    const body_is_loop = switch (ls.body.*) {
                        .ForLoop, .WhileLoop, .DoWhileLoop, .ForOfLoop, .ForInLoop => true,
                        else => false,
                    };
                    var added_loop: usize = 0;
                    if (body_is_loop) {
                        ctx.loop_labels.append(ctx.alloc, ls.label) catch {};
                        added_loop += 1;
                    }
                    for (ls.extra_labels) |extra| {
                        ctx.break_labels.append(ctx.alloc, extra) catch {};
                        if (body_is_loop) {
                            ctx.loop_labels.append(ctx.alloc, extra) catch {};
                            added_loop += 1;
                        }
                    }
                    const ok = walk(ls.body, ctx);
                    for (0..added_loop) |_| {
                        _ = ctx.loop_labels.pop();
                    }
                    _ = ctx.break_labels.pop();
                    for (ls.extra_labels) |_| {
                        _ = ctx.break_labels.pop();
                    }
                    break :blk ok;
                },
                .ForLoop => |f| walk(f.body, .{ .alloc = ctx.alloc, .loop_depth = ctx.loop_depth + 1, .break_depth = ctx.break_depth + 1, .break_labels = ctx.break_labels, .loop_labels = ctx.loop_labels }),
                .WhileLoop => |w| walk(w.body, .{ .alloc = ctx.alloc, .loop_depth = ctx.loop_depth + 1, .break_depth = ctx.break_depth + 1, .break_labels = ctx.break_labels, .loop_labels = ctx.loop_labels }),
                .DoWhileLoop => |d| walk(d.body, .{ .alloc = ctx.alloc, .loop_depth = ctx.loop_depth + 1, .break_depth = ctx.break_depth + 1, .break_labels = ctx.break_labels, .loop_labels = ctx.loop_labels }),
                .ForOfLoop => |f| walk(f.body, .{ .alloc = ctx.alloc, .loop_depth = ctx.loop_depth + 1, .break_depth = ctx.break_depth + 1, .break_labels = ctx.break_labels, .loop_labels = ctx.loop_labels }),
                .ForInLoop => |f| walk(f.body, .{ .alloc = ctx.alloc, .loop_depth = ctx.loop_depth + 1, .break_depth = ctx.break_depth + 1, .break_labels = ctx.break_labels, .loop_labels = ctx.loop_labels }),
                .IfStatement => |i| (walk(i.consequence, ctx) and (if (i.alternative) |alt| walk(alt, ctx) else true)),
                .TryCatchFinally => |t| (walk(t.body, ctx) and (if (t.catch_body) |cb| walk(cb, ctx) else true) and (if (t.finally_body) |fb| walk(fb, ctx) else true)),
                .SwitchStatement => |sw| blk: {
                    for (sw.cases) |case_node| {
                        if (case_node.* == .SwitchCase) {
                            if (!walk(case_node.SwitchCase.consequent, .{ .alloc = ctx.alloc, .loop_depth = ctx.loop_depth, .break_depth = ctx.break_depth + 1, .break_labels = ctx.break_labels, .loop_labels = ctx.loop_labels })) break :blk false;
                        }
                    }
                    break :blk true;
                },
                .WithStatement => |w| walk(w.body, ctx),
                else => true,
            };
        }
    }.walk;
    const root_ctx = Ctx{ .alloc = allocator, .break_labels = &break_labels, .loop_labels = &loop_labels };
    for (stmts) |stmt| {
        if (!walk(stmt, root_ctx)) return false;
    }
    return true;
}

fn collectEvalVarNames(statements: []const *ast.Node, names: *std.ArrayList([]const u8), allocator: std.mem.Allocator) anyerror!void {
    for (statements) |stmt| {
        switch (stmt.*) {
            .VariableDeclaration => |v| try names.append(allocator, v.name),
            .BlockStatement => |b| try collectEvalVarNames(b.statements, names, allocator),
            .LabeledStatement => |l| try collectEvalVarNames(&[_]*ast.Node{l.body}, names, allocator),
            .WithStatement => |w| try collectEvalVarNames(&[_]*ast.Node{w.body}, names, allocator),
            .IfStatement => |i| {
                try collectEvalVarNames(&[_]*ast.Node{i.consequence}, names, allocator);
                if (i.alternative) |alt| try collectEvalVarNames(&[_]*ast.Node{alt}, names, allocator);
            },
            .WhileLoop => |w| try collectEvalVarNames(&[_]*ast.Node{w.body}, names, allocator),
            .DoWhileLoop => |d| try collectEvalVarNames(&[_]*ast.Node{d.body}, names, allocator),
            .ForLoop => |f| {
                if (f.init) |init| try collectEvalVarNames(&[_]*ast.Node{init}, names, allocator);
                try collectEvalVarNames(&[_]*ast.Node{f.body}, names, allocator);
            },
            .ForOfLoop => |f| try collectEvalVarNames(&[_]*ast.Node{f.body}, names, allocator),
            .ForInLoop => |f| try collectEvalVarNames(&[_]*ast.Node{f.body}, names, allocator),
            .SwitchStatement => |s| for (s.cases) |case_node| {
                if (case_node.* == .SwitchCase) try collectEvalVarNames(&[_]*ast.Node{case_node.SwitchCase.consequent}, names, allocator);
            },
            .TryCatchFinally => |t| {
                try collectEvalVarNames(&[_]*ast.Node{t.body}, names, allocator);
                if (t.catch_body) |cb| try collectEvalVarNames(&[_]*ast.Node{cb}, names, allocator);
                if (t.finally_body) |fb| try collectEvalVarNames(&[_]*ast.Node{fb}, names, allocator);
            },
            else => {},
        }
    }
}

/// True if the subtree contains `super` property access/call or
/// `new.target`, without crossing function boundaries (PerformEval
/// early-error rules for eval inside class field initializers).
fn containsSuperOrNewTarget(node: *const ast.Node) bool {
    return switch (node.*) {
        .NewTargetExpression => true,
        .MemberAccess => |m| (m.object.* == .Identifier and std.mem.eql(u8, m.object.Identifier.name, "super")) or containsSuperOrNewTarget(m.object),
        .MethodCall => |m| (m.object.* == .Identifier and std.mem.eql(u8, m.object.Identifier.name, "super")) or containsSuperOrNewTarget(m.object),
        .FunctionCall => |f| std.mem.eql(u8, f.name, "super"),
        .FunctionDeclaration, .ArrowFunction, .GeneratorDeclaration => false,
        .BinaryExpression => |b| containsSuperOrNewTarget(b.left) or containsSuperOrNewTarget(b.right),
        .TypeOfExpression => |t| containsSuperOrNewTarget(t.operand),
        .VoidExpression => |v| containsSuperOrNewTarget(v.operand),
        .DeleteExpression => |d| containsSuperOrNewTarget(d.operand),
        .ArrayLiteral => |a| blk: {
            for (a.elements) |e| {
                if (containsSuperOrNewTarget(e)) break :blk true;
            }
            break :blk false;
        },
        .ObjectLiteral => |o| blk: {
            for (o.properties) |prop| {
                if (prop.key_expr) |ke| {
                    if (containsSuperOrNewTarget(ke)) break :blk true;
                }
                if (containsSuperOrNewTarget(prop.value)) break :blk true;
            }
            break :blk false;
        },
        .BlockStatement => |b| blk: {
            for (b.statements) |s| {
                if (containsSuperOrNewTarget(s)) break :blk true;
            }
            break :blk false;
        },
        .ReturnStatement => |r| if (r.value) |v| containsSuperOrNewTarget(v) else false,
        .ThrowStatement => |t| containsSuperOrNewTarget(t.value),
        .Assignment => |a| containsSuperOrNewTarget(a.value),
        .VariableDeclaration => |v| if (v.value) |val| containsSuperOrNewTarget(val) else false,
        .LetDeclaration => |v| if (v.value) |val| containsSuperOrNewTarget(val) else false,
        .ConstantDeclaration => |c| if (c.value) |val| containsSuperOrNewTarget(val) else false,
        else => false,
    };
}

pub fn evalFn(args: []ast.Value, env: *builtinsTypes.Environment) builtinsTypes.BuiltinResult {
    // PerformEval: a non-string argument is returned unchanged.
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    if (args[0] != .string) return .{ .value = args[0] };

    const source = args[0].string;
    const caller = @as(*Environment, @ptrCast(env));
    // A callable `eval` value (rather than the syntactic `eval(...)` form)
    // is an indirect eval: it runs in global scope and does not see the
    // caller's lexical bindings.
    const indirect = caller.eval_indirect;
    caller.eval_indirect = false;
    const scope_caller = if (indirect) caller.root() else caller;
    const trimmed_source = std.mem.trimStart(u8, source, " \t\r\n");
    const source_strict = scope_caller.isStrict() or
        std.mem.startsWith(u8, trimmed_source, "'use strict'") or
        std.mem.startsWith(u8, trimmed_source, "\"use strict\"");

    var lexer = Lexer.init(source);
    var parser = Parser.init(&lexer, env.allocator) catch return .{ .value = .{ .void = {} } };
    parser.strict_mode = source_strict;

    const program = parser.parseProgram() catch {
        parser.deinit();
        _ = throwError(env, "SyntaxError", .{ .string = "eval parse error" });
        return .{ .void = {} };
    };

    if (caller.in_field_initializer) {
        for (program) |stmt| {
            if (containsSuperOrNewTarget(stmt)) {
                parser.deinit();
                _ = throwError(env, "SyntaxError", .{ .string = "eval in class field initializer may not contain super or new.target" });
                return .{ .void = {} };
            }
        }
    }

    if (!validateEvalBreakContinue(program, env.allocator)) {
        parser.deinit();
        _ = throwError(env, "SyntaxError", .{ .string = "Illegal break or continue statement in eval code" });
        return .{ .void = {} };
    }

    // Functions created by eval outlive the call, so the parser arena (and
    // therefore every AST node) must stay alive until the program ends.
    // eval() writes into a throwaway lexical scope: `var` and function
    // declarations hoist to the caller, while `let`/`const` stay local.
    const root_env = caller.root();
    root_env.module_arenas.append(root_env.allocator, parser.arena) catch {};
    var eval_vars: std.ArrayList([]const u8) = .empty;
    defer eval_vars.deinit(env.allocator);
    collectEvalVarNames(program, &eval_vars, env.allocator) catch {};
    // Sloppy direct eval hoists `var`/function declarations into the caller;
    // strict eval gets its own variable environment and must not leak them.
    if (!source_strict) {
        for (eval_vars.items) |name| {
            var scope: *Environment = scope_caller;
            while (true) {
                if (scope.lexical_names.contains(name) or
                    (scope.is_parameter_scope and scope.values.contains(name)))
                {
                    _ = throwError(caller, "SyntaxError", .{ .string = "Identifier has already been declared" });
                    return .{ .void = {} };
                }
                if (scope.scope_kind == .function) break;
                scope = scope.outer orelse break;
            }
        }
    }
    if (source_strict) {
        for (program) |stmt| {
            switch (stmt.*) {
                .WithStatement => {
                    _ = throwError(caller, "SyntaxError", .{ .string = "Strict mode code may not include a with statement" });
                    return .{ .void = {} };
                },
                else => {},
            }
        }
    }
    // Heap eval env only when the evaluated code creates closures
    // (they must share eval/caller bindings after eval returns);
    // otherwise a stack env keeps tight eval loops fast.
    var eval_contains_closure = false;
    for (program) |stmt| {
        if (ast.containsClosure(stmt)) {
            eval_contains_closure = true;
            break;
        }
    }
    var eval_env_buf: Environment = undefined;
    var heap_eval_env: ?*Environment = null;
    const eval_env: *Environment = if (eval_contains_closure) blk: {
        const he = Environment.initBlockHeap(caller.allocator, scope_caller) catch {
            return .{ .value = .{ .void = {} } };
        };
        heap_eval_env = he;
        break :blk he;
    } else blk: {
        eval_env_buf = Environment.initBlock(caller.allocator, scope_caller) catch {
            return .{ .value = .{ .void = {} } };
        };
        break :blk &eval_env_buf;
    };
    defer {
        if (heap_eval_env) |he| {
            if (!he.captured) {
                he.deinit();
                caller.allocator.destroy(he);
            }
        } else {
            eval_env_buf.deinit();
        }
    }
    // A strict eval is a variable-environment boundary: its `var` bindings
    // stay inside the eval instead of hoisting to the caller.
    if (source_strict) eval_env.scope_kind = .function;
    eval_env.strict = source_strict;

    // `var` bindings created by sloppy eval on the global object are
    // configurable (deletable), unlike script-level vars. Remember which
    // eval var names already existed as globals before this eval ran.
    var pre_existing_global_vars: std.ArrayList([]const u8) = .empty;
    defer pre_existing_global_vars.deinit(env.allocator);
    if (!source_strict) {
        if (root_env.global_this) |g| {
            for (eval_vars.items) |name| {
                if (g.properties.contains(name)) pre_existing_global_vars.append(env.allocator, name) catch {};
            }
        }
    }

    var result: ast.Value = .{ .void = {} };
    @setEvalBranchQuota(2000);
    for (program) |stmt| {
        // Declaration statements have an empty completion value: they do
        // not replace the running result (eval("1; var q = 2;") === 1).
        const is_declaration = switch (stmt.*) {
            .VariableDeclaration, .LetDeclaration, .ConstantDeclaration, .ClassDeclaration => true,
            .FunctionDeclaration => |f| !f.is_expression,
            .GeneratorDeclaration => |g| !g.is_expression,
            else => false,
        };
        const stmt_result = evaluate(stmt, eval_env) catch |err| {
            if (eval_env.throw_hit) {
                caller.throw_hit = true;
                caller.throw_value = eval_env.throw_value;
                eval_env.throw_hit = false;
            } else if (err == error.UndefinedVariable and source_strict) {
                _ = throwError(caller, "ReferenceError", .{ .string = "Assignment to undeclared variable" });
            }
            return .{ .value = .{ .void = {} } };
        };
        // Sloppy eval function declarations create var-scope bindings in
        // the caller (Annex B); strict eval keeps them inside the eval.
        if (!source_strict) {
            const fn_name: ?[]const u8 = switch (stmt.*) {
                .FunctionDeclaration => |f| if (f.name.len > 0 and !f.is_expression) f.name else null,
                .GeneratorDeclaration => |g| if (g.name.len > 0 and !g.is_expression) g.name else null,
                else => null,
            };
            if (fn_name) |name| {
                var var_scope = scope_caller;
                while (var_scope.scope_kind == .block) {
                    var_scope = var_scope.outer orelse break;
                }
                var_scope.setFunction(name, stmt) catch {};
                var_scope.setVar(name, stmt_result) catch {};
            }
        }
        // Empty completions (`.hole` from blocks/loops/ifs that produced
        // no value) do not replace the running result.
        if (!is_declaration and stmt_result != .hole) result = stmt_result;
        if (eval_env.throw_hit) break;
    }
    if (!source_strict) {
        if (root_env.global_this) |g| {
            for (eval_vars.items) |name| {
                var existed = false;
                for (pre_existing_global_vars.items) |existing| {
                    if (std.mem.eql(u8, existing, name)) existed = true;
                }
                if (!existed and g.properties.contains(name)) {
                    g.setDescriptor(name, .{ .writable = true, .enumerable = true, .configurable = true }) catch {};
                }
            }
        }
    }
    if (eval_env.throw_hit) {
        caller.throw_hit = true;
        caller.throw_value = eval_env.throw_value;
        eval_env.throw_hit = false;
    }
    // A direct eval in a function body with non-simple parameters declares
    // vars in the body environment. Parameter-default closures capture the
    // sibling parameter environment, so mirror the bindings there. Strict
    // eval keeps its own environment, so there is nothing to mirror.
    if (!source_strict) {
        if (scope_caller.outer) |outer| {
            if (outer.is_parameter_scope) {
                for (eval_vars.items) |name| {
                    if (caller.values.get(name)) |value| outer.setVar(name, value) catch {};
                }
            }
        }
    }

    return .{ .value = result };
}

test "let binding stays in TDZ until initialized" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try env_.declareLexical("x");
    try std.testing.expect(env_.isUninitialized("x"));
    try std.testing.expectError(error.Thrown, parseAndEvaluate("x", &env_));
    try std.testing.expect(env_.throw_hit);
    try std.testing.expectEqualStrings("ReferenceError", env_.throw_value.js_object.slotGet("@@subtype").?.string);
    env_.throw_hit = false;

    try env_.setLet("x", .{ .integer = 5 });
    try std.testing.expect(!env_.isUninitialized("x"));
    const value = try parseAndEvaluate("x", &env_);
    try std.testing.expectEqual(@as(i64, 5), value.integer);
}

test "constant binding can initialize a predeclared slot" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try env_.declareLexical("c");
    try env_.setConstant("c", .{ .integer = 7 });
    try std.testing.expect(!env_.isUninitialized("c"));
    try std.testing.expect(env_.isConstant("c"));
    try std.testing.expectEqual(@as(i64, 7), env_.get("c").?.integer);
}

test "evalFn scopes let but keeps var in caller" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    var args = [_]ast.Value{.{ .string = "var a = 1; let b = 2; b" }};
    const result = evalFn(&args, &env_);
    try std.testing.expect(result == .value);
    try std.testing.expectEqual(@as(i64, 2), result.value.integer);
    try std.testing.expect(env_.get("a") != null);
    try std.testing.expect(env_.get("b") == null);
}

test "evalFn propagates thrown errors" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    var args = [_]ast.Value{.{ .string = "throw new Error(\"boom\")" }};
    _ = evalFn(&args, &env_);
    try std.testing.expect(env_.throw_hit);
    try std.testing.expect(env_.throw_value == .js_object);
}

// --- Environment tests ---

test "Environment - set and get" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try env_.set("x", .{ .integer = 42 });
    const val = env_.get("x");
    try std.testing.expect(val != null);
    try std.testing.expectEqual(@as(i64, 42), val.?.integer);
}

test "Environment - get returns null for undefined" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const val = env_.get("undefined_var");
    try std.testing.expect(val == null);
}

test "Environment - outer scope lookup" {
    const allocator = std.testing.allocator;
    var outer = try Environment.init(allocator, null);
    defer outer.deinit();
    try outer.set("x", .{ .integer = 10 });

    var inner = try Environment.init(allocator, &outer);
    defer inner.deinit();

    const val = inner.get("x");
    try std.testing.expect(val != null);
    try std.testing.expectEqual(@as(i64, 10), val.?.integer);
}

test "Environment - setConstant" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try env_.setConstant("PI", .{ .float = 3.14 });
    const val = env_.get("PI");
    try std.testing.expect(val != null);
    try std.testing.expectApproxEqAbs(@as(f64, 3.14), val.?.float, 0.001);
}

test "Environment - constant reassignment fails" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try env_.setConstant("PI", .{ .float = 3.14 });
    const result = env_.set("PI", .{ .float = 3.14159 });
    try std.testing.expectError(error.ConstantReassignment, result);
}

test "Environment - isConstant" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try std.testing.expect(!env_.isConstant("x"));
    try env_.setConstant("x", .{ .integer = 1 });
    try std.testing.expect(env_.isConstant("x"));
}

// --- Literal evaluation tests ---

test "evaluate integer literal" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("42", &env_);
    try std.testing.expectEqual(@as(i64, 42), result.integer);
}

test "evaluate float literal" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("3.14", &env_);
    try std.testing.expectApproxEqAbs(@as(f64, 3.14), result.float, 0.001);
}

test "evaluate string literal" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("'hello'", &env_);
    try std.testing.expectEqualStrings("hello", result.string);
}

test "evaluate boolean true" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("true", &env_);
    try std.testing.expect(result.boolean);
}

test "evaluate boolean false" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("false", &env_);
    try std.testing.expect(!result.boolean);
}

// --- Binary expression arithmetic tests ---

test "evaluate integer addition" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("3 + 4", &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 7), result.integer);
}

test "evaluate integer subtraction" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("10 - 3", &env_);
    try std.testing.expectEqual(@as(i64, 7), result.integer);
}

test "evaluate integer multiplication" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("6 * 7", &env_);
    try std.testing.expectEqual(@as(i64, 42), result.integer);
}

test "evaluate integer division" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("10 / 2", &env_);
    try std.testing.expect(result == .float);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), result.float, 0.001);
}

test "evaluate integer modulo" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("5 % 2", &env_);
    try std.testing.expectEqual(@as(i64, 1), result.integer);
}

test "evaluate float arithmetic" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("1.5 + 2.5", &env_);
    try std.testing.expect(result == .float);
    try std.testing.expectApproxEqAbs(@as(f64, 4.0), result.float, 0.001);
}

test "evaluate operator precedence" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("2 + 3 * 4", &env_);
    try std.testing.expectEqual(@as(i64, 14), result.integer);
}

// --- Comparison operator tests ---

test "evaluate less than" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("3 < 5", &env_);
    try std.testing.expect(result == .boolean);
    try std.testing.expect(result.boolean);
}

test "evaluate greater than or equal" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("5 >= 5", &env_);
    try std.testing.expect(result.boolean);
}

test "evaluate equality" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("42 == 42", &env_);
    try std.testing.expect(result.boolean);
}

test "evaluate not equal" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("1 != 2", &env_);
    try std.testing.expect(result.boolean);
}

// --- Logical operator tests ---

test "evaluate logical and - true" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("true && true", &env_);
    try std.testing.expect(result == .boolean);
    try std.testing.expect(result.boolean);
}

test "evaluate logical and - false" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("true && false", &env_);
    try std.testing.expect(!result.boolean);
}

test "evaluate logical or - true" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("false || true", &env_);
    try std.testing.expect(result.boolean);
}

test "evaluate logical or - false" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("false || false", &env_);
    try std.testing.expect(!result.boolean);
}

test "evaluate logical not" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("!true", &env_);
    try std.testing.expect(!result.boolean);
}

// --- Bitwise operator tests ---

test "evaluate bitwise and" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("5 & 3", &env_);
    try std.testing.expectEqual(@as(i64, 1), result.integer);
}

test "evaluate bitwise or" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("5 | 3", &env_);
    try std.testing.expectEqual(@as(i64, 7), result.integer);
}

test "evaluate bitwise xor" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("5 ^ 3", &env_);
    try std.testing.expectEqual(@as(i64, 6), result.integer);
}

test "evaluate bitwise not" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("~5", &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, -6), result.integer);
}

test "evaluate left shift" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("1 << 3", &env_);
    try std.testing.expectEqual(@as(i64, 8), result.integer);
}

test "evaluate right shift" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("8 >> 1", &env_);
    try std.testing.expectEqual(@as(i64, 4), result.integer);
}

// --- Assignment tests ---

test "evaluate variable declaration and identifier" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 10", &env_);
    const result = try parseAndEvaluate("x", &env_);
    try std.testing.expectEqual(@as(i64, 10), result.integer);
}

test "evaluate constant declaration" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("const PI = 3.14", &env_);
    const result = try parseAndEvaluate("PI", &env_);
    try std.testing.expectApproxEqAbs(@as(f64, 3.14), result.float, 0.001);
}

test "evaluate reassignment" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 1", &env_);
    _ = try parseAndEvaluateProgram("x = 5", &env_);
    const result = try parseAndEvaluate("x", &env_);
    try std.testing.expectEqual(@as(i64, 5), result.integer);
}

// --- Compound assignment tests ---

test "evaluate plus assign" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 10", &env_);
    const result = try parseAndEvaluateProgram("x += 5", &env_);
    try std.testing.expectEqual(@as(i64, 15), result.integer);
}

test "evaluate minus assign" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 10", &env_);
    const result = try parseAndEvaluateProgram("x -= 3", &env_);
    try std.testing.expectEqual(@as(i64, 7), result.integer);
}

test "evaluate multiply assign" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 4", &env_);
    const result = try parseAndEvaluateProgram("x *= 3", &env_);
    try std.testing.expectEqual(@as(i64, 12), result.integer);
}

test "evaluate modulo assign" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 10", &env_);
    const result = try parseAndEvaluateProgram("x %= 3", &env_);
    try std.testing.expectEqual(@as(i64, 1), result.integer);
}

// --- Nullish coalescing tests ---

test "evaluate nullish coalescing - nullish triggers fallback" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try env_.set("x", .{ .void = {} });
    const result = try parseAndEvaluate("x ?? 42", &env_);
    try std.testing.expectEqual(@as(i64, 42), result.integer);
}

test "evaluate nullish coalescing - non-nullish keeps left" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("0 ?? 99", &env_);
    try std.testing.expectEqual(@as(i64, 0), result.integer);
}

test "evaluate nullish coalescing - zero integer keeps left" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("10 ?? 42", &env_);
    try std.testing.expectEqual(@as(i64, 10), result.integer);
}

// --- valuesEqual tests ---

test "valuesEqual - integer equality" {
    const left = ast.Value{ .integer = 42 };
    const right = ast.Value{ .integer = 42 };
    try std.testing.expect(valuesEqual(left, right));
}

test "valuesEqual - integer inequality" {
    const left = ast.Value{ .integer = 42 };
    const right = ast.Value{ .integer = 99 };
    try std.testing.expect(!valuesEqual(left, right));
}

test "valuesEqual - integer float cross comparison" {
    const left = ast.Value{ .integer = 42 };
    const right = ast.Value{ .float = 42.0 };
    try std.testing.expect(valuesEqual(left, right));
}

test "valuesEqual - string equality" {
    const left = ast.Value{ .string = "hello" };
    const right = ast.Value{ .string = "hello" };
    try std.testing.expect(valuesEqual(left, right));
}

test "valuesEqual - string inequality" {
    const left = ast.Value{ .string = "hello" };
    const right = ast.Value{ .string = "world" };
    try std.testing.expect(!valuesEqual(left, right));
}

test "valuesEqual - boolean equality" {
    try std.testing.expect(valuesEqual(.{ .boolean = true }, .{ .boolean = true }));
    try std.testing.expect(!valuesEqual(.{ .boolean = true }, .{ .boolean = false }));
}

test "valuesEqual - void equality" {
    try std.testing.expect(valuesEqual(.{ .void = {} }, .{ .void = {} }));
}

test "valuesEqual - different types" {
    try std.testing.expect(!valuesEqual(.{ .integer = 42 }, .{ .string = "42" }));
    try std.testing.expect(!valuesEqual(.{ .float = 42.0 }, .{ .boolean = true }));
}

// --- Block statement tests ---

test "evaluate block statement" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram("{ 42 }", &env_);
    try std.testing.expectEqual(@as(i64, 42), result.integer);
}

// --- If statement tests ---

test "evaluate if statement - true branch" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const if_result = try parseAndEvaluateProgram("if (true) { 100 }", &env_);
    try std.testing.expectEqual(@as(i64, 100), if_result.integer);
}

test "evaluate if else statement - false branch" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram("if (false) { 100 } else { 200 }", &env_);
    try std.testing.expectEqual(@as(i64, 200), result.integer);
}

test "evaluate if statement - no else returns empty completion" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram("if (false) { 100 }", &env_);
    try std.testing.expect(result == .hole);
}

// --- While loop tests ---

test "evaluate while loop" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var i = 0", &env_);
    _ = try parseAndEvaluateProgram("var sum = 0", &env_);
    _ = try parseAndEvaluateProgram("while (i < 5) { sum += i; i += 1 }", &env_);
    const result = try parseAndEvaluate("sum", &env_);
    const result_f: f64 = switch (result) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), result_f, 0.001);
}

test "evaluate do while loop" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var i = 0", &env_);
    _ = try parseAndEvaluateProgram("var sum = 0", &env_);
    _ = try parseAndEvaluateProgram("do { sum += i; i += 1 } while (i < 5)", &env_);
    const result = try parseAndEvaluate("sum", &env_);
    const result_f: f64 = switch (result) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), result_f, 0.001);
}

test "evaluate do while loop - executes at least once" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var ran = false", &env_);
    _ = try parseAndEvaluateProgram("do { ran = true } while (false)", &env_);
    const result = try parseAndEvaluate("ran", &env_);
    try std.testing.expect(result == .boolean);
    try std.testing.expect(result.boolean);
}

// --- For loop tests ---

test "evaluate for loop - simple" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var sum = 0", &env_);
    _ = try parseAndEvaluateProgram("for (var j = 1; j < 6; j = j + 1) { sum = sum + j }", &env_);
    const result = try parseAndEvaluate("sum", &env_);
    try std.testing.expectApproxEqAbs(@as(f64, 15.0), result.float, 0.001);
}

test "evaluate for in loop" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var obj = { a: 1, b: 2, c: 3 }", &env_);
    _ = try parseAndEvaluateProgram("var keys = []", &env_);
    _ = try parseAndEvaluateProgram("for (var k in obj) { keys.push(k) }", &env_);
    const result = try parseAndEvaluate("keys", &env_);

    try std.testing.expect(result == .array);
    try std.testing.expectEqual(@as(usize, 3), result.array.elements.items.len);
    try std.testing.expectEqualStrings("a", result.array.elements.items[0].string);
    try std.testing.expectEqualStrings("b", result.array.elements.items[1].string);
    try std.testing.expectEqualStrings("c", result.array.elements.items[2].string);
}

test "evaluate for in loop with const" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var obj = { x: 10, y: 20 }", &env_);
    _ = try parseAndEvaluateProgram("var keys = []", &env_);
    _ = try parseAndEvaluateProgram("for (const k in obj) { keys.push(k) }", &env_);
    const result = try parseAndEvaluate("keys", &env_);

    try std.testing.expect(result == .array);
    try std.testing.expectEqual(@as(usize, 2), result.array.elements.items.len);
    try std.testing.expectEqualStrings("x", result.array.elements.items[0].string);
    try std.testing.expectEqualStrings("y", result.array.elements.items[1].string);
}

test "evaluate for in loop on array" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var arr = [10, 20, 30]", &env_);
    _ = try parseAndEvaluateProgram("var indices = []", &env_);
    _ = try parseAndEvaluateProgram("for (var idx in arr) { indices.push(idx) }", &env_);
    const result = try parseAndEvaluate("indices", &env_);

    try std.testing.expect(result == .array);
    try std.testing.expectEqual(@as(usize, 3), result.array.elements.items.len);
    try std.testing.expectEqualStrings("0", result.array.elements.items[0].string);
    try std.testing.expectEqualStrings("1", result.array.elements.items[1].string);
    try std.testing.expectEqualStrings("2", result.array.elements.items[2].string);
}

// --- Function tests ---

test "evaluate function declaration and call" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result_struct = try parseProgramNoFree("function add(a, b) { return a + b }", &env_);
    var parser = result_struct.parser;
    defer parser.deinit();
    _ = try evaluate(result_struct.statements[0], &env_);
    const result = try parseAndEvaluate("add(3, 4)", &env_);
    try std.testing.expectEqual(@as(i64, 7), result.integer);
}

test "evaluate arrow function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result_struct = try parseProgramNoFree("const double = (x) => x * 2", &env_);
    var parser = result_struct.parser;
    defer parser.deinit();
    _ = try evaluate(result_struct.statements[0], &env_);
    const result = try parseAndEvaluate("double(5)", &env_);
    try std.testing.expectEqual(@as(i64, 10), result.integer);
}

// --- Array tests ---

test "evaluate array literal" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("[1, 2, 3]", &env_);
    try std.testing.expect(result == .array);
    try std.testing.expectEqual(@as(usize, 3), result.array.elements.items.len);
}

test "evaluate array index" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var arr = [10, 20, 30]", &env_);
    const result = try parseAndEvaluate("arr[1]", &env_);
    try std.testing.expectEqual(@as(i64, 20), result.integer);
}

// --- let vs var block scoping tests ---

test "let is block-scoped - not visible outside block" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("{ let x = 42 }", &env_);
    const result = env_.get("x");
    try std.testing.expect(result == null);
}

test "var leaks out of block" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("{ var x = 42 }", &env_);
    const result = env_.get("x");
    try std.testing.expect(result != null);
    try std.testing.expectEqual(@as(i64, 42), result.?.integer);
}

test "let shadows var in block" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 1", &env_);
    const result = try parseAndEvaluateProgram("{ let x = 2; x }", &env_);
    try std.testing.expectEqual(@as(i64, 2), result.integer);

    const outer = env_.get("x");
    try std.testing.expect(outer != null);
    try std.testing.expectEqual(@as(i64, 1), outer.?.integer);
}

test "var reassignment inside block updates outer" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 1", &env_);
    _ = try parseAndEvaluateProgram("{ x = 99 }", &env_);
    const result = env_.get("x");
    try std.testing.expect(result != null);
    try std.testing.expectEqual(@as(i64, 99), result.?.integer);
}

test "let re-declaration in same block fails" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = parseAndEvaluateProgram("{ let x = 1; let x = 2 }", &env_);
    try std.testing.expectError(error.LetRedeclaration, result);
}

test "let in nested blocks" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("let x = 1", &env_);
    const result = try parseAndEvaluateProgram("{ let x = 2; { let x = 3; x } }", &env_);
    try std.testing.expectEqual(@as(i64, 3), result.integer);

    const outer = env_.get("x");
    try std.testing.expect(outer != null);
    try std.testing.expectEqual(@as(i64, 1), outer.?.integer);
}

test "var in nested block updates function scope" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram("var x = 1", &env_);
    _ = try parseAndEvaluateProgram("{ { var x = 99 } }", &env_);
    const result = env_.get("x");
    try std.testing.expect(result != null);
    try std.testing.expectEqual(@as(i64, 99), result.?.integer);
}

test "findIndex with inline arrow function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [5, 12, 8, 130, 44];
        \\arr.findIndex((x) => x > 13)
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 3), result.integer);
}

test "findIndex with inline function - no match" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [1, 2, 3];
        \\arr.findIndex((x) => x > 100)
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, -1), result.integer);
}

test "filter with inline arrow function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [3, -1, 1, 4];
        \\arr.filter((num) => num > 0)
    , &env_);
    try std.testing.expect(result == .array);
    try std.testing.expectEqual(@as(usize, 3), result.array.elements.items.len);
    try std.testing.expectEqual(@as(i64, 3), result.array.elements.items[0].integer);
}

test "findIndex with arr param" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [3, 1, 4];
        \\arr.findIndex((num, idx, a) => num > a[1])
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 0), result.integer);
}

test "findIndex with arr.length" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [3, 1, 4];
        \\arr.findIndex((num, idx, a) => idx < a.length - 1)
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 0), result.integer);
}

test "findIndex with block body return" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [1, 3, 2];
        \\arr.findIndex((x) => {
        \\  return x > 2;
        \\})
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 1), result.integer);
}

test "findIndex with if return block" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [1, 3, 2];
        \\arr.findIndex((x) => {
        \\  if (x > 2) return true;
        \\  return false;
        \\})
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 1), result.integer);
}

test "findIndex simple trough" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const arr = [3, 1, 4];
        \\arr.findIndex((num, idx, a) => {
        \\  if (idx > 0 && num >= a[idx - 1]) return false;
        \\  if (idx < a.length - 1 && num >= a[idx + 1]) return false;
        \\  return true;
        \\})
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 1), result.integer);
}

test "filter + findIndex chained with inline arrow functions" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluateProgram(
        \\const numbers = [3, -1, 1, 4, 1, 5, 9, 2, 6];
        \\numbers
        \\  .filter((num) => num > 0)
        \\  .findIndex((num, idx, arr) => {
        \\    if (idx > 0 && num >= arr[idx - 1]) return false;
        \\    if (idx < arr.length - 1 && num >= arr[idx + 1]) return false;
        \\    return true;
        \\  })
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 1), result.integer);
}

test "TypeError thrown when calling Map.size as function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try std.testing.expectError(error.Thrown, parseAndEvaluateProgram(
        \\const m = new Map();
        \\m.set("a", 1);
        \\m.size();
    , &env_));
}

test "TypeError thrown when calling Set.size as function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try std.testing.expectError(error.Thrown, parseAndEvaluateProgram(
        \\const s = new Set();
        \\s.add(1);
        \\s.size();
    , &env_));
}

test "TypeError thrown when calling Array.length as function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try std.testing.expectError(error.Thrown, parseAndEvaluateProgram(
        \\const arr = [1, 2, 3];
        \\arr.length();
    , &env_));
}

test "TypeError thrown when calling String.length as function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try std.testing.expectError(error.Thrown, parseAndEvaluateProgram(
        \\const str = "hi";
        \\str.length();
    , &env_));
}

test "looseValuesEqual - number/string/bool coercion" {
    const allocator = std.testing.allocator;
    var bigints = std.ArrayList(*ast.BigIntValue).initCapacity(allocator, 0) catch unreachable;
    defer bigints.deinit(allocator);

    try std.testing.expect(looseValuesEqual(allocator, &bigints, .{ .integer = 0 }, .{ .string = "" }));
    try std.testing.expect(looseValuesEqual(allocator, &bigints, .{ .integer = 0 }, .{ .string = "0" }));
    try std.testing.expect(looseValuesEqual(allocator, &bigints, .{ .boolean = false }, .{ .string = "" }));
    try std.testing.expect(looseValuesEqual(allocator, &bigints, .{ .integer = 1 }, .{ .float = 1.0 }));
    try std.testing.expect(!looseValuesEqual(allocator, &bigints, .{ .integer = 1 }, .{ .string = "2" }));
    try std.testing.expect(!looseValuesEqual(allocator, &bigints, .{ .null = {} }, .{ .integer = 0 }));
}

/// Canonical array index key: decimal digits only, no leading zeros ("0" is valid).
fn arrayKeyIndex(key: []const u8) ?usize {
    if (key.len == 0) return null;
    if (key.len > 1 and key[0] == '0') return null;
    for (key) |ch| {
        if (ch < '0' or ch > '9') return null;
    }
    return std.fmt.parseInt(usize, key, 10) catch null;
}

test "in operator - own properties, arrays and holes" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try std.testing.expect((try parseAndEvaluate("'a' in { a: 1 }", &env_)).boolean);
    try std.testing.expect(!(try parseAndEvaluate("'z' in { a: 1 }", &env_)).boolean);
    try std.testing.expect((try parseAndEvaluate("0 in [10, 20]", &env_)).boolean);
    try std.testing.expect(!(try parseAndEvaluate("2 in [10, 20]", &env_)).boolean);
    try std.testing.expect(!(try parseAndEvaluate("0 in [, 1]", &env_)).boolean);
    try std.testing.expect((try parseAndEvaluate("1 in [, 1]", &env_)).boolean);
    try std.testing.expect(!(try parseAndEvaluate("'01' in [1, 2]", &env_)).boolean);
    try std.testing.expect((try parseAndEvaluate("'length' in [1, 2]", &env_)).boolean);
}

test "instanceof operator - builtins and primitives" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try std.testing.expect((try parseAndEvaluate("[] instanceof Array", &env_)).boolean);
    try std.testing.expect((try parseAndEvaluate("[] instanceof Object", &env_)).boolean);
    try std.testing.expect((try parseAndEvaluate("({}) instanceof Object", &env_)).boolean);
    try std.testing.expect(!(try parseAndEvaluate("'hi' instanceof String", &env_)).boolean);
    try std.testing.expect(!(try parseAndEvaluate("null instanceof Object", &env_)).boolean);
    try std.testing.expect(!(try parseAndEvaluate("undefined instanceof Object", &env_)).boolean);
}

test "typeof Object.prototype method is function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();
    env_.object_prototype = try objectPrototypeMod.createObjectPrototype(allocator, &env_.objects);

    const result = try parseAndEvaluate("typeof ({}).toString", &env_);
    try std.testing.expect(result == .string);
    try std.testing.expectEqualStrings("function", result.string);
}

test "Date objects coerce to timestamps in arithmetic" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate("new Date(1000) - new Date(500)", &env_);
    try std.testing.expect(result == .float);
    try std.testing.expectEqual(@as(f64, 500), result.float);
}

test "object literal getters and setters" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        \\(() => { const o = { _v: 1, get v() { return this._v; }, set v(n) { this._v = n * 2; } }; o.v = 5; return o.v; })()
    , &env_);
    try std.testing.expect(result == .integer);
    try std.testing.expectEqual(@as(i64, 10), result.integer);
}

test "default parameter values" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    // Missing argument falls back to the default expression.
    const r1 = try parseAndEvaluate("(function add(a, b = 5) { return a + b; })(3)", &env_);
    try std.testing.expectEqual(@as(i64, 8), r1.integer);

    // Explicit undefined still uses the default; earlier params are visible.
    const r2 = try parseAndEvaluate(
        \\(function f(x = 1, y = x * 2) { return y; })(undefined)
    , &env_);
    try std.testing.expectEqual(@as(i64, 2), r2.integer);
}

test "template literal interpolation" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const x = 2; return `v=${x}-${1 + 2}-ok`; })()", &env_);
    try std.testing.expect(r == .string);
    try std.testing.expectEqualStrings("v=2-3-ok", r.string);
}

test "Boolean wrapper objects" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const b = new Boolean(false); return typeof b + ':' + b.valueOf() + ':' + b.toString(); })()", &env_);
    try std.testing.expect(r == .string);
    try std.testing.expectEqualStrings("object:false:false", r.string);

    const truthy = try parseAndEvaluate("(new Boolean(false)) ? 'truthy' : 'falsy'", &env_);
    try std.testing.expect(truthy == .string);
    try std.testing.expectEqualStrings("truthy", truthy.string);
}

test "Function.prototype call, apply and bind" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { function f(a, b) { return a + b + (this.n || 0); } const o = { n: 10 }; const g = f.bind(o, 1); return f.call(o, 2, 3) + '/' + f.apply(o, [4, 5]) + '/' + g(2); })()", &env_);
    try std.testing.expect(r == .string);
    try std.testing.expectEqualStrings("15/19/13", r.string);
}

test "object literal method shorthand" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const o = { n: 4, m() { return this.n + 3; } }; return o.m(); })()", &env_);
    try std.testing.expectEqual(@as(i64, 7), r.integer);
}

test "custom iterable for-of respects @@iterator" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const it = {}; it[\"@@iterator\"] = function () { let i = 0; return { next() { if (i < 3) { return { value: i++, done: false }; } return { done: true }; } }; }; let s = 0; for (const x of it) { s += x; } return s; })()", &env_);
    try std.testing.expectEqual(@as(i64, 3), r.integer);
}

test "array spread follows the iteration protocol" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const it = {}; it[\"@@iterator\"] = function () { let i = 0; return { next() { if (i < 3) { return { value: i++, done: false }; } return { done: true }; } }; }; const a = [...it]; return a.length + \":\" + a[0] + a[1] + a[2]; })()", &env_);
    try std.testing.expectEqualStrings("3:012", r.string);

    const hole = try parseAndEvaluate("(() => { const a = [...[1, , 3]]; return a.length + \":\" + (a[1] === undefined); })()", &env_);
    try std.testing.expectEqualStrings("3:true", hole.string);
}

test "array ToPrimitive joins elements for + and String" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("[1, 2, , 4, 5] + \"\"", &env_);
    try std.testing.expectEqualStrings("1,2,,4,5", r.string);
}

test "nested block return aborts the enclosing function" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(function f() { if (true) { return 1; } return 2; })()", &env_);
    try std.testing.expectEqual(@as(i64, 1), r.integer);
}

test "closures keep the function scope alive when created inside a block" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { function make() { let i = 0; return { n() { if (i < 3) { return { value: i, done: false }; } return { done: true }; } }; } const it = make(); return it.n().value; })()", &env_);
    try std.testing.expectEqual(@as(i64, 0), r.integer);
}

test "regex literals evaluate to RegExp values" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const t = try parseAndEvaluate("typeof /hello/gi", &env_);
    try std.testing.expectEqualStrings("object", t.string);

    const hit = try parseAndEvaluate("/hello/gi.test(\"HELLO\")", &env_);
    try std.testing.expect(hit.boolean);

    const src = try parseAndEvaluate("/ab+c/.source", &env_);
    try std.testing.expectEqualStrings("ab+c", src.string);

    const flags = try parseAndEvaluate("/(?:)/gimsuy.flags", &env_);
    try std.testing.expectEqualStrings("gimsuy", flags.string);
}

test "regexp lastIndex is writable and division still divides" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const re = /a/g; re.lastIndex = 2; return re.lastIndex; })()", &env_);
    try std.testing.expectEqual(@as(i64, 2), r.integer);

    const d = try parseAndEvaluate("6 / 3", &env_);
    try std.testing.expectEqual(@as(f64, 2.0), d.float);
}
test "WeakRef rejects primitives and deref returns the target" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const ok = try parseAndEvaluate("(() => { const o = { n: 1 }; const w = new WeakRef(o); return w.deref() === o; })()", &env_);
    try std.testing.expect(ok.boolean);

    const num = try parseAndEvaluate("(() => { try { new WeakRef(1); return \"no\"; } catch (e) { return e instanceof TypeError ? \"yes\" : \"other\"; } })()", &env_);
    try std.testing.expectEqualStrings("yes", num.string);

    const none = try parseAndEvaluate("(() => { try { new WeakRef(); return \"no\"; } catch (e) { return e instanceof TypeError ? \"yes\" : \"other\"; } })()", &env_);
    try std.testing.expectEqualStrings("yes", none.string);
}
test "multiple declarators share the enclosing scope" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const a = 10, b = 2; return a / b; })()", &env_);
    try std.testing.expectEqual(@as(f64, 5.0), r.float);

    const r2 = try parseAndEvaluate("(() => { let x = 3, y = 4; return x * y; })()", &env_);
    try std.testing.expectEqual(@as(i64, 12), r2.integer);

    const r3 = try parseAndEvaluate("(() => { { let i = 7, j = 8; return i + j; } })()", &env_);
    try std.testing.expectEqual(@as(i64, 15), r3.integer);
}

test "regex patterns work in replace and split" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const rep = try parseAndEvaluate("\"a1b2\".replace(/[0-9]/g, \"x\")", &env_);
    try std.testing.expectEqualStrings("axbx", rep.string);

    const cap = try parseAndEvaluate("\"2024-11\".replace(/(\\d+)/, \"<$1>\")", &env_);
    try std.testing.expectEqualStrings("<2024>-11", cap.string);

    const sp = try parseAndEvaluate("\"a,b\".split(/,/)", &env_);
    try std.testing.expect(sp == .array);
    try std.testing.expectEqual(@as(usize, 2), sp.array.elements.items.len);
    try std.testing.expectEqualStrings("a", sp.array.elements.items[0].string);
    try std.testing.expectEqualStrings("b", sp.array.elements.items[1].string);
}

test "throws inside iteration callbacks reach the outer catch" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { try { [1].forEach(function () { throw new Error(\"cb\"); }); return \"no\"; } catch (e) { return e.message; } })()", &env_);
    try std.testing.expectEqualStrings("cb", r.string);
}

test "JSON.stringify orders integer keys first" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("JSON.stringify({b: 1, 0: 2})", &env_);
    try std.testing.expectEqualStrings("{\"0\":2,\"b\":1}", r.string);
}

test "reserved words are valid property names after a dot" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const o = { x: 1 }; o.delete = 2; o.new = 3; return o.delete + o.new; })()", &env_);
    try std.testing.expectEqual(@as(i64, 5), r.integer);
}

test "class methods bind rest parameters and return arrays safely" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { class C { constructor(first, ...rest) { this.first = first; this.rest = rest; } } const c = new C(1, 2, 3); return c.rest.length + c.first; })()", &env_);
    try std.testing.expectEqual(@as(i64, 3), r.integer);
}

test "class inheritance calls super and dispatches overridden methods" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { class A { constructor(x) { this.x = x; } label() { return \"A\" + this.x; } } class B extends A { constructor(x) { super(x); } label() { return super.label() + \"B\"; } } const b = new B(7); return b.label() + b.x; })()", &env_);
    try std.testing.expectEqualStrings("A7B7", r.string);
}

test "super property assignment writes through the receiver" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { class A {} class C extends A { m() { super.x = 2; return this.x; } } return new C().m(); })()", &env_);
    try std.testing.expectEqual(@as(i64, 2), r.integer);
}

test "function strict directive makes deleted with bindings throw" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const state = { x: 1, name: '' }; with (state) { (function () { 'use strict'; try { x = (delete state.x, 2); } catch (e) { state.name = e.name; } })(); } return state.name; })()", &env_);
    try std.testing.expectEqualStrings("ReferenceError", r.string);
}

test "number methods dispatch on computed receivers" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const a = [171]; return a[0].toString(16); })()", &env_);
    try std.testing.expectEqualStrings("ab", r.string);
}

test "async methods await members and resolve" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var got = 0; async function main() { class C { constructor() { this.v = 7; } async m() { const v = await this.v; return v * 2; } } got = await new C().m(); } main();",
        &env_,
    );
    try std.testing.expectEqual(@as(i64, 14), (try parseAndEvaluate("got", &env_)).integer);
}

test "class getters and static members resolve through the prototype chain" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { class C { #n = 2; static twice(x) { return x * 2; } get value() { return this.#n; } set value(v) { this.#n = v; } } const c = new C(); c.value = 5; return C.twice(c.value); })()", &env_);
    try std.testing.expectEqual(@as(i64, 10), r.integer);
}
test "optional chaining short-circuits and preserves method this" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const r = try parseAndEvaluate("(() => { const o = null; const t = { v: 1, get: function () { return this.v; } }; return [o?.a?.b, t.get?.(), t?.get()].join(\",\"); })()", &env_);
    try std.testing.expectEqualStrings(",1,1", r.string);
}

test "async functions await values and resolve chained promises" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var result = 0; var chained = 0; async function f() { result = await Promise.resolve(41); return result + 1; } f().then(v => { chained = v; });",
        &env_,
    );
    try std.testing.expectEqual(@as(i64, 41), (try parseAndEvaluate("result", &env_)).integer);
    try std.testing.expectEqual(@as(i64, 42), (try parseAndEvaluate("chained", &env_)).integer);
}

test "async throw rejects and catch handlers observe the reason" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var state = { message: \"\" }; async function boom() { throw new Error(\"nope\"); } boom().catch(e => { state.message = e.message; });",
        &env_,
    );
    const value = try parseAndEvaluate("state.message", &env_);
    try std.testing.expectEqualStrings("nope", value.string);
}

test "Proxy traps intercept property and call operations" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    _ = try parseAndEvaluateProgram(
        "var log = \"\"; const target = { x: 1 }; const p = new Proxy(target, { get: function(t, k) { log += \"g\" + k; return t[k]; }, set: function(t, k, v) { log += \"s\" + k; t[k] = v; return true; }, has: function(t, k) { log += \"h\" + k; return k in t; }, deleteProperty: function(t, k) { log += \"d\" + k; return delete t[k]; } }); p.x = 2; var read = p.x; var present = \"x\" in p; var removed = delete p.x; function add(a, b) { return a + b; } const applied = new Proxy(add, { apply: function(t, thisArg, args) { return t(args[0], args[1]) + 1; } }); var appliedResult = applied(2, 3); function Person(name) { this.name = name; } const Constructed = new Proxy(Person, { construct: function(t, args) { return { name: args[0] + \"!\" }; } }); var person = new Constructed(\"Ann\");",
        &env_,
    );

    try std.testing.expectEqualStrings("sxgxhxdx", (try parseAndEvaluate("log", &env_)).string);
    try std.testing.expectEqual(@as(i64, 2), (try parseAndEvaluate("read", &env_)).integer);
    try std.testing.expect((try parseAndEvaluate("present", &env_)).boolean);
    try std.testing.expect((try parseAndEvaluate("removed", &env_)).boolean);
    try std.testing.expectEqual(@as(i64, 6), (try parseAndEvaluate("appliedResult", &env_)).integer);
    try std.testing.expectEqualStrings("Ann!", (try parseAndEvaluate("person.name", &env_)).string);
}
test "Promise constructor and Promise.all settle queued reactions" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var values = \"\"; new Promise(resolve => resolve(5)).then(v => { values = values + v; }); Promise.all([Promise.resolve(1), 2]).then(v => { values = values + \":\" + v.join(\",\"); });",
        &env_,
    );
    const value = try parseAndEvaluate("values", &env_);
    try std.testing.expectEqualStrings("5:1,2", value.string);
}

test "Promise.all waits for deferred resolutions" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var resolveLater = null; var out = 0; const p = new Promise(r => { resolveLater = r; }); Promise.all([p]).then(v => { out = v[0]; }); resolveLater(8);",
        &env_,
    );
    try std.testing.expectEqual(@as(i64, 8), (try parseAndEvaluate("out", &env_)).integer);
}

test "Promise.withResolvers settles promises independently" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var out = ''; const first = Promise.withResolvers(); const second = Promise.withResolvers(); first.resolve('a'); first.reject('ignored'); second.reject('b'); Promise.all([first.promise, second.promise.catch(e => 'caught:' + e)]).then(v => { out = v.join(','); });",
        &env_,
    );
    try std.testing.expectEqualStrings("a,caught:b", (try parseAndEvaluate("out", &env_)).string);
}

test "Promise.withResolvers adopts promises and exposes functions" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var out = ''; var kinds = ''; const inner = Promise.withResolvers(); const outer = Promise.withResolvers(); kinds = typeof outer.resolve + typeof outer.reject; outer.resolve(inner.promise); inner.resolve('adopted'); outer.promise.then(v => { out = v; });",
        &env_,
    );
    try std.testing.expectEqualStrings("functionfunction", (try parseAndEvaluate("kinds", &env_)).string);
    try std.testing.expectEqualStrings("adopted", (try parseAndEvaluate("out", &env_)).string);
}

test "async generator next returns a Promise" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var value = 0; var wasPromise = false; async function* g() { yield 1; yield 2; } const p = g().next(); wasPromise = p instanceof Promise; p.then(r => { value = r.value; });",
        &env_,
    );
    try std.testing.expect((try parseAndEvaluate("wasPromise", &env_)).boolean);
    try std.testing.expectEqual(@as(i64, 1), (try parseAndEvaluate("value", &env_)).integer);
}

test "for await consumes async generators" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var out = ''; async function* g() { yield 'a'; yield 'b'; } async function main() { for await (const value of g()) { out += value; } } main();",
        &env_,
    );
    try std.testing.expectEqualStrings("ab", (try parseAndEvaluate("out", &env_)).string);
}

test "async generators return undefined after natural completion" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var out = 'bad'; async function* g() { yield 1; } async function main() { const it = g(); await it.next(); const r = await it.next(); if (r.done && r.value === undefined) out = 'ok'; } main();",
        &env_,
    );
    try std.testing.expectEqualStrings("ok", (try parseAndEvaluate("out", &env_)).string);
}

test "async generators await return values" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var out = 'bad'; async function* g() { return Promise.resolve('done'); } async function main() { const r = await g().next(); if (r.done && r.value === 'done') out = 'ok'; } main();",
        &env_,
    );
    try std.testing.expectEqualStrings("ok", (try parseAndEvaluate("out", &env_)).string);
}

test "async generator rejected yield rejects next" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    try parseEvaluateAndDrain(
        "var out = 'bad'; async function* g() { yield Promise.reject('boom'); } async function main() { try { await g().next(); } catch (error) { out = error; } } main();",
        &env_,
    );
    try std.testing.expectEqualStrings("boom", (try parseAndEvaluate("out", &env_)).string);
}

test "generator for-let loops resume with the advanced binding" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { function* g() { for (let i = 1; i <= 3; i++) yield i; } let out = ''; for (const n of g()) out += n; return out; })()",
        &env_,
    );
    try std.testing.expectEqualStrings("123", result.string);
}
test "pattern yield suspends and resumes with the sent value" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { var out = 'bad'; var x; function* g() { var r; var vals = ''; r = [ x = yield ] = vals; } const it = g(); const first = it.next(); const second = it.next(86); if (!first.done && second.done && x === 86) out = 'ok'; return out; })()",
        &env_,
    );
    try std.testing.expectEqualStrings("ok", result.string);
}

test "generator return closes a suspended destructuring iterator once" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { var closes = 0; var arg_count = -1; var iterable = {}; var iter = { next: function () { return { done: false, value: 1 }; }, return: function () { closes += 1; arg_count = arguments.length; return {}; } }; iterable['@@iterator'] = function () { return iter; }; function* g() { [ {}[yield] ] = iterable; } const it = g(); it.next(); const r = it.return('ret'); return (closes === 1 && arg_count === 0 && r.done && r.value === 'ret') ? 'ok' : 'bad'; })()",
        &env_,
    );
    try std.testing.expectEqualStrings("ok", result.string);
}

test "generator return propagates destructuring close errors" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { var out = 'bad'; var x; var iterable = {}; var iter = { next: function () { return { done: false, value: 1 }; }, return: function () { throw new Error('close'); } }; iterable['@@iterator'] = function () { return iter; }; function* g() { [ {}[yield] ] = iterable; } const it = g(); it.next(); try { it.return(); } catch (error) { if (error.message === 'close') out = 'ok'; } return out; })()",
        &env_,
    );
    try std.testing.expectEqualStrings("ok", result.string);
}

test "iterator next throw skips destructuring close" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { var next_count = 0; var closes = 0; var iterable = {}; var iter = { next: function () { next_count += 1; throw new Error('next'); }, return: function () { closes += 1; return {}; } }; iterable['@@iterator'] = function () { return iter; }; try { [x] = iterable; } catch (error) {} return (next_count === 1 && closes === 0) ? 'ok' : 'bad'; })()",
        &env_,
    );
    try std.testing.expectEqualStrings("ok", result.string);
}

test "empty object member target is evaluated before the iterator step" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { var next_count = 0; var closes = 0; var iterable = {}; var iter = { next: function () { next_count += 1; return { done: true }; }, return: function () { closes += 1; return {}; } }; iterable['@@iterator'] = function () { return iter; }; var thrower = function () { throw new Error('target'); }; try { 0, [ {}[thrower()] ] = iterable; } catch (error) {} return (next_count === 0 && closes === 1) ? 'ok' : 'bad'; })()",
        &env_,
    );
    try std.testing.expectEqualStrings("ok", result.string);
}

test "self tail calls iterate without growing the call stack" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(function f(n) { if (n === 0) return 7; return f(n - 1); })(2000)",
        &env_,
    );
    try std.testing.expectEqual(@as(i64, 7), result.integer);
}

test "closures created inside with keep the with scope alive" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { var f; const o = { x: 1 }; with (o) { f = function () { return x; }; } o.x = 2; return f(); })()",
        &env_,
    );
    try std.testing.expectEqual(@as(i64, 2), result.integer);
}

test "delete distinguishes builtin methods from constants" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { const method = delete JSON.stringify; const constant = delete Math.LN2; return method && !constant && typeof JSON.stringify === 'undefined' && Math.LN2 > 0; })()",
        &env_,
    );
    try std.testing.expect(result.boolean);
}

test "builtins are first-class values and can be shadowed" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { const p = parseInt; const eval = function () { return 5; }; return p('10') + eval(); })()",
        &env_,
    );
    try std.testing.expectEqual(@as(i64, 15), result.integer);
}

test "classes can extend builtin constructors and reject delete super" {
    const allocator = std.testing.allocator;
    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    const result = try parseAndEvaluate(
        "(() => { class A { constructor() { this.a = 1; } } class C extends A { constructor() { super(); delete super.x; } } try { new C(); return 'no'; } catch (e) { return e.name === 'ReferenceError' ? 'ref' : e.name; } })()",
        &env_,
    );
    try std.testing.expectEqualStrings("ref", result.string);
}
