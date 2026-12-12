const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const Environment = @import("../../evaluator.zig").Environment;
const callFunctionValue = @import("../../evaluator.zig").callFunctionValue;
const evaluatorMod = @import("../../evaluator.zig");
const errorMod = @import("../error.zig");
const proxyMod = @import("../proxy.zig");
const regexpMod = @import("../regex/regexp.zig");

fn isObject(v: Types.Value) bool {
    return switch (v) {
        .js_object, .array, .function, .closure, .generator, .iterator, .array_iterator, .regexp, .object => true,
        else => false,
    };
}

/// Convert a property key to a string, registering allocated keys with the
/// environment so they live as long as the program.
fn keyString(env: *Types.Environment, v: Types.Value) ?[]const u8 {
    return switch (v) {
        .string => |s| s,
        .integer => |i| blk: {
            const s = std.fmt.allocPrint(env.allocator, "{d}", .{i}) catch return null;
            env.owned_strings.append(env.allocator, s) catch {};
            break :blk s;
        },
        .float => |f| blk: {
            const s = std.fmt.allocPrint(env.allocator, "{d}", .{f}) catch return null;
            env.owned_strings.append(env.allocator, s) catch {};
            break :blk s;
        },
        .symbol => |sym| blk: {
            const key = Ast.symbolPropertyName(env.allocator, sym.property_key) catch return null;
            env.owned_strings.append(env.allocator, key) catch {};
            break :blk key;
        },
        else => null,
    };
}

fn newObject(env: *Types.Environment) ?*Ast.ObjectValue {
    const obj = Ast.ObjectValue.initWithProto(env.allocator, env.objectPrototype()) catch return null;
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return null;
    };
    return obj;
}

fn throwTypeError(env: *Types.Environment, message: []const u8) void {
    _ = errorMod.throwError(env, "TypeError", .{ .string = message });
}

fn isAccessorValue(v: Types.Value) ?*Ast.ObjectValue {
    if (v != .js_object) return null;
    const tag = v.js_object.slotGet("@@native") orelse return null;
    if (tag != .string or !std.mem.eql(u8, tag.string, "Accessor")) return null;
    return v.js_object;
}

fn boolField(obj: *Ast.ObjectValue, key: []const u8) ?bool {
    const value = obj.properties.get(key) orelse return null;
    return switch (value) {
        .boolean => |b| b,
        .integer => |i| i != 0,
        .float => |f| f != 0,
        .null => false,
        .void => false,
        else => true,
    };
}

fn makeAccessor(env: *Types.Environment, getter: ?Types.Value, setter: ?Types.Value) ?*Ast.ObjectValue {
    const acc = newObject(env) orelse return null;
    acc.slotSet("@@native", .{ .string = "Accessor" }) catch {};
    if (getter) |g| acc.properties.put("get", g) catch {};
    if (setter) |s| acc.properties.put("set", s) catch {};
    return acc;
}

/// Apply an ES property descriptor to an own property. Returns false after
/// setting `env.throw_hit` when the descriptor is invalid or violates the
/// object integrity state.
pub fn definePropertyValue(env: *Types.Environment, obj: *Ast.ObjectValue, key: []const u8, desc: *Ast.ObjectValue) bool {
    if (obj.frozen or (!obj.extensible and !obj.properties.contains(key))) {
        throwTypeError(env, "Cannot define a property on a non-extensible object");
        return false;
    }

    const existing = obj.properties.contains(key);
    const old_attrs = if (existing) obj.descriptorOf(key) else Ast.ObjectValue.PropertyDescriptor{ .writable = false, .enumerable = false, .configurable = false };

    const raw_get = desc.properties.get("get");
    const raw_set = desc.properties.get("set");
    const has_accessor = raw_get != null or raw_set != null;
    const has_value = desc.properties.get("value") != null;
    const has_writable = desc.properties.get("writable") != null;
    if (has_accessor and (has_value or has_writable)) {
        throwTypeError(env, "Invalid property descriptor");
        return false;
    }

    var attrs = old_attrs;
    if (boolField(desc, "writable")) |w| attrs.writable = w;
    if (boolField(desc, "enumerable")) |e| attrs.enumerable = e;
    if (boolField(desc, "configurable")) |c| attrs.configurable = c;

    if (obj.frozen and (attrs.writable or attrs.configurable)) {
        throwTypeError(env, "Cannot redefine a frozen property");
        return false;
    }
    if (existing and !old_attrs.configurable and (attrs.configurable or (attrs.writable and !old_attrs.writable))) {
        throwTypeError(env, "Cannot redefine a non-configurable property");
        return false;
    }

    var next_value: Types.Value = if (existing) obj.properties.get(key) orelse .{ .void = {} } else .{ .void = {} };
    if (has_accessor) {
        var old_get: ?Types.Value = null;
        var old_set: ?Types.Value = null;
        if (existing) {
            if (isAccessorValue(next_value)) |old_acc| {
                old_get = old_acc.properties.get("get");
                old_set = old_acc.properties.get("set");
            }
        }
        const getter: ?Types.Value = raw_get orelse old_get;
        const setter: ?Types.Value = raw_set orelse old_set;
        const acc = makeAccessor(env, getter, setter) orelse {
            throwTypeError(env, "Out of memory");
            return false;
        };
        next_value = .{ .js_object = acc };
    } else if (has_value) {
        next_value = desc.properties.get("value").?;
    }

    if (has_accessor or has_value or !existing) {
        obj.properties.put(key, next_value) catch {
            throwTypeError(env, "Out of memory");
            return false;
        };
    }
    obj.setDescriptor(key, attrs) catch {
        throwTypeError(env, "Out of memory");
        return false;
    };
    return true;
}

/// Object.create's second argument and Object.defineProperties share this
/// loop. Returns false if one descriptor is not an object.
pub fn definePropertiesFrom(env: *Types.Environment, obj: *Ast.ObjectValue, descriptors: *Ast.ObjectValue) bool {
    var it = descriptors.properties.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (key.len >= 2 and std.mem.eql(u8, key[0..2], "@@")) continue;
        if (entry.value_ptr.* != .js_object) {
            throwTypeError(env, "Property descriptor must be an object");
            return false;
        }
        if (!definePropertyValue(env, obj, key, entry.value_ptr.*.js_object)) return false;
    }
    return true;
}

fn newArray(env: *Types.Environment) ?*Ast.ArrayObject {
    const arr = Ast.ArrayObject.init(env.allocator) catch return null;
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return null;
    };
    return arr;
}

fn isNumber(v: Types.Value) bool {
    return v == .integer or v == .float;
}

fn numOf(v: Types.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => 0,
    };
}

fn sameValue(a: Types.Value, b: Types.Value) bool {
    if (isNumber(a) and isNumber(b)) {
        const x = numOf(a);
        const y = numOf(b);
        if (std.math.isNan(x) and std.math.isNan(y)) return true;
        if (x == 0 and y == 0) return std.math.signbit(x) == std.math.signbit(y);
        return x == y;
    }
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .string => |s| std.mem.eql(u8, s, b.string),
        .boolean => |v| v == b.boolean,
        .big_int => |v| v.compare(b.big_int) == .eq,
        .js_object => a.js_object == b.js_object,
        .object => a.object == b.object,
        .array => a.array == b.array,
        .function => a.function == b.function,
        .closure => a.closure == b.closure,
        .generator => a.generator == b.generator,
        .iterator => a.iterator == b.iterator,
        .array_iterator => a.array_iterator == b.array_iterator,
        .regexp => a.regexp == b.regexp,
        .symbol => a.symbol == b.symbol,
        .void, .null, .hole => true,
        else => false,
    };
}

/// `Object.is(a, b)` — SameValue.
pub fn Is(args: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = sameValue(args[0], args[1]) } };
}

/// `Object.fromEntries(iterable)` — array of `[key, value]` pairs or a Map.
pub fn FromEntries(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const obj = newObject(env) orelse return .{ .value = .{ .void = {} } };
    if (args.len == 0) return .{ .value = .{ .js_object = obj } };

    const source = args[0];
    const entries: ?*Ast.ArrayObject = switch (source) {
        .array => |arr| arr,
        .js_object => |o| blk: {
            const t = o.slotGet("@@type");
            if (t != null and t.? == .string and std.mem.eql(u8, t.?.string, "Map")) {
                if (o.slotGet("@@mapEntries")) |e| {
                    if (e == .array) break :blk e.array;
                }
            }
            if (o.properties.get("entries")) |e| {
                if (e == .array) break :blk e.array;
            }
            break :blk null;
        },
        else => null,
    };
    if (entries) |arr| {
        for (arr.elements.items) |pair| {
            if (pair != .array or pair.array.elements.items.len < 2) continue;
            const k = keyString(env, pair.array.elements.items[0]) orelse continue;
            obj.properties.put(k, pair.array.elements.items[1]) catch {};
        }
    }
    return .{ .value = .{ .js_object = obj } };
}

/// `Object.getOwnPropertyNames(obj)` — own keys, integer indices first.
pub fn GetOwnPropertyNames(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) {
        const empty = newArray(env) orelse return .{ .value = .{ .void = {} } };
        return .{ .value = .{ .array = empty } };
    }
    if (args[0] == .regexp) {
        const arr = newArray(env) orelse return .{ .value = .{ .void = {} } };
        const re = args[0].regexp;
        // Own-key order: integer indices first, then lastIndex, then the
        // remaining extras keys in insertion order.
        var ordered: ?*Ast.ArrayObject = null;
        if (re.extras) |extras| {
            ordered = extras.getOwnKeys(env.allocator, &env.arrays) catch null;
        }
        const is_index_key = struct {
            fn f(key: []const u8) bool {
                const idx = std.fmt.parseInt(u64, key, 10) catch return false;
                if (idx >= 4294967295) return false;
                var buf: [32]u8 = undefined;
                const canon = std.fmt.bufPrint(&buf, "{d}", .{idx}) catch return false;
                return std.mem.eql(u8, canon, key);
            }
        }.f;
        if (ordered) |o| {
            for (o.elements.items) |kv| {
                if (kv != .string) continue;
                if (is_index_key(kv.string)) arr.elements.append(env.allocator, kv) catch {};
            }
        }
        arr.elements.append(env.allocator, .{ .string = "lastIndex" }) catch {};
        if (ordered) |o| {
            for (o.elements.items) |kv| {
                if (kv != .string) continue;
                if (!is_index_key(kv.string)) arr.elements.append(env.allocator, kv) catch {};
            }
        }
        return .{ .value = .{ .array = arr } };
    }
    if (args[0] != .js_object) {
        const empty = newArray(env) orelse return .{ .value = .{ .void = {} } };
        return .{ .value = .{ .array = empty } };
    }
    const keys = args[0].js_object.getOwnKeys(env.allocator, &env.arrays) catch {
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .array = keys } };
}

fn descriptorFor(env: *Types.Environment, obj: *Ast.ObjectValue, key: []const u8, value: Types.Value) ?*Ast.ObjectValue {
    const desc = newObject(env) orelse return null;
    const attrs = obj.descriptorOf(key);
    if (isAccessorValue(value)) |acc| {
        const getter = acc.properties.get("get") orelse Types.Value{ .void = {} };
        const setter = acc.properties.get("set") orelse Types.Value{ .void = {} };
        desc.properties.put("get", getter) catch {};
        desc.properties.put("set", setter) catch {};
    } else {
        desc.properties.put("value", value) catch {};
        desc.properties.put("writable", .{ .boolean = attrs.writable }) catch {};
    }
    desc.properties.put("enumerable", .{ .boolean = attrs.enumerable }) catch {};
    desc.properties.put("configurable", .{ .boolean = attrs.configurable }) catch {};
    return desc;
}

/// Internal [[GetOwnProperty]] result used by the Proxy descriptor
/// operations and Reflect.set's OrdinarySetWithOwnDescriptor.
const OwnDesc = struct {
    is_accessor: bool,
    value: Types.Value = .{ .void = {} },
    get: ?Types.Value = null,
    set: ?Types.Value = null,
    writable: bool = false,
    enumerable: bool = false,
    configurable: bool = false,
};

fn ownDescOf(env: *Types.Environment, target: Types.Value, key: []const u8) ?OwnDesc {
    _ = env;
    return switch (target) {
        .js_object => |obj| blk: {
            const v = obj.properties.get(key) orelse break :blk null;
            const attrs = obj.descriptorOf(key);
            if (isAccessorValue(v)) |acc| {
                break :blk OwnDesc{
                    .is_accessor = true,
                    .get = acc.properties.get("get"),
                    .set = acc.properties.get("set"),
                    .enumerable = attrs.enumerable,
                    .configurable = attrs.configurable,
                };
            }
            break :blk OwnDesc{
                .is_accessor = false,
                .value = v,
                .writable = attrs.writable,
                .enumerable = attrs.enumerable,
                .configurable = attrs.configurable,
            };
        },
        .array => |arr| blk: {
            if (std.mem.eql(u8, key, "length")) {
                break :blk OwnDesc{ .is_accessor = false, .value = .{ .integer = @intCast(arr.elements.items.len) }, .writable = true, .enumerable = false, .configurable = false };
            }
            if (arr.extras) |extras| {
                if (extras.properties.get(key)) |v| {
                    const attrs = extras.descriptorOf(key);
                    if (isAccessorValue(v)) |acc| {
                        break :blk OwnDesc{ .is_accessor = true, .get = acc.properties.get("get"), .set = acc.properties.get("set"), .enumerable = attrs.enumerable, .configurable = attrs.configurable };
                    }
                    break :blk OwnDesc{ .is_accessor = false, .value = v, .writable = attrs.writable, .enumerable = attrs.enumerable, .configurable = attrs.configurable };
                }
            }
            if (std.fmt.parseInt(usize, key, 10) catch null) |idx| {
                if (idx < arr.elements.items.len and arr.elements.items[idx] != .hole) {
                    break :blk OwnDesc{ .is_accessor = false, .value = arr.elements.items[idx], .writable = true, .enumerable = true, .configurable = true };
                }
            }
            break :blk null;
        },
        else => null,
    };
}

fn ownDescToObject(env: *Types.Environment, desc: OwnDesc) ?*Ast.ObjectValue {
    const obj = newObject(env) orelse return null;
    if (desc.is_accessor) {
        obj.properties.put("get", desc.get orelse Types.Value{ .void = {} }) catch {};
        obj.properties.put("set", desc.set orelse Types.Value{ .void = {} }) catch {};
    } else {
        obj.properties.put("value", desc.value) catch {};
        obj.properties.put("writable", .{ .boolean = desc.writable }) catch {};
    }
    obj.properties.put("enumerable", .{ .boolean = desc.enumerable }) catch {};
    obj.properties.put("configurable", .{ .boolean = desc.configurable }) catch {};
    return obj;
}

fn descFromObject(obj: *Ast.ObjectValue) OwnDesc {
    const has_get = obj.properties.contains("get");
    const has_set = obj.properties.contains("set");
    if (has_get or has_set) {
        return .{
            .is_accessor = true,
            .get = obj.properties.get("get"),
            .set = obj.properties.get("set"),
            .enumerable = boolField(obj, "enumerable") orelse false,
            .configurable = boolField(obj, "configurable") orelse false,
        };
    }
    return .{
        .is_accessor = false,
        .value = obj.properties.get("value") orelse .{ .void = {} },
        .writable = boolField(obj, "writable") orelse false,
        .enumerable = boolField(obj, "enumerable") orelse false,
        .configurable = boolField(obj, "configurable") orelse false,
    };
}

fn truthyVal(v: Types.Value) bool {
    return switch (v) {
        .boolean => |b| b,
        .void, .null => false,
        .integer => |i| i != 0,
        .float => |f| f != 0 and !std.math.isNan(f),
        .string => |s| s.len > 0,
        .big_int => |b| !b.value.eqlZero(),
        else => true,
    };
}

/// Proxy [[GetOwnProperty]]: trap result (descriptor object) or the
/// target's own descriptor; null for undefined. Throws go to throw_hit.
pub fn proxyGetOwnPropertyDescriptor(env: *Types.Environment, proxy: Types.Value, key: []const u8) ?*Ast.ObjectValue {
    const target = proxyMod.getTarget(proxy) orelse return null;
    var trap_args = [_]Types.Value{ target, evaluatorMod.trapKeyValue(env, key) };
    if (evaluatorMod.proxyTrap(env, proxy, "getOwnPropertyDescriptor", trap_args[0..]) catch return null) |result| {
        if (result == .void or result == .null) return null;
        if (result != .js_object) {
            throwTypeError(env, "Proxy trap returned non-object for getOwnPropertyDescriptor");
            return null;
        }
        return result.js_object;
    }
    if (env.throw_hit) return null;
    const desc = ownDescOf(env, target, key) orelse return null;
    return ownDescToObject(env, desc);
}

/// Proxy [[DefineOwnProperty]]: trap result, or define on the target.
pub fn proxyDefineOwnProperty(env: *Types.Environment, proxy: Types.Value, key: []const u8, desc: *Ast.ObjectValue) bool {
    const target = proxyMod.getTarget(proxy) orelse return false;
    var trap_args = [_]Types.Value{ target, evaluatorMod.trapKeyValue(env, key), .{ .js_object = desc } };
    if (evaluatorMod.proxyTrap(env, proxy, "defineProperty", trap_args[0..]) catch return false) |result| {
        return truthyVal(result);
    }
    if (env.throw_hit) return false;
    return defineOnPlainTarget(env, target, key, desc);
}

fn defineOnPlainTarget(env: *Types.Environment, target: Types.Value, key: []const u8, desc: *Ast.ObjectValue) bool {
    return switch (target) {
        .js_object => |obj| definePropertyValue(env, obj, key, desc),
        .array => |arr| blk: {
            if (arr.extras == null) {
                arr.extras = Ast.ObjectValue.init(env.allocator) catch break :blk false;
            }
            break :blk definePropertyValue(env, arr.extras.?, key, desc);
        },
        else => false,
    };
}

fn protoOfValue(env: *Types.Environment, v: Types.Value) ?Types.Value {
    if (proxyMod.isProxy(v)) {
        const target = proxyMod.getTarget(v) orelse return null;
        var trap_args = [_]Types.Value{target};
        if (evaluatorMod.proxyTrap(env, v, "getPrototypeOf", trap_args[0..]) catch return null) |result| {
            if (result == .null) return null;
            if (result == .js_object) return result;
            return null;
        }
        if (env.throw_hit) return null;
        return protoOfValue(env, target);
    }
    return switch (v) {
        .js_object => |o| if (o.prototype) |p| .{ .js_object = p } else null,
        .array => |arr| blk: {
            if (arr.prototype_set) {
                break :blk if (arr.prototype) |p| Types.Value{ .js_object = p } else null;
            }
            break :blk if (env.arrayPrototype()) |p| Types.Value{ .js_object = p } else null;
        },
        .regexp => |re| if (regexpMod.effectivePrototype(env, re)) |p| .{ .js_object = p } else null,
        else => if (env.objectPrototype()) |p| .{ .js_object = p } else null,
    };
}

fn makeDataDescObject(env: *Types.Environment, value: Types.Value, writable: ?bool, enumerable: ?bool, configurable: ?bool) ?*Ast.ObjectValue {
    const obj = newObject(env) orelse return null;
    obj.properties.put("value", value) catch {};
    if (writable) |w| obj.properties.put("writable", .{ .boolean = w }) catch {};
    if (enumerable) |e| obj.properties.put("enumerable", .{ .boolean = e }) catch {};
    if (configurable) |c| obj.properties.put("configurable", .{ .boolean = c }) catch {};
    return obj;
}

fn receiverOwnDesc(env: *Types.Environment, receiver: Types.Value, key: []const u8) ?OwnDesc {
    if (proxyMod.isProxy(receiver)) {
        const dobj = proxyGetOwnPropertyDescriptor(env, receiver, key) orelse return null;
        return descFromObject(dobj);
    }
    return ownDescOf(env, receiver, key);
}

fn defineOnReceiver(env: *Types.Environment, receiver: Types.Value, key: []const u8, desc: *Ast.ObjectValue) bool {
    if (proxyMod.isProxy(receiver)) return proxyDefineOwnProperty(env, receiver, key, desc);
    return defineOnPlainTarget(env, receiver, key, desc);
}

fn ordinarySetWithOwnDesc(env: *Types.Environment, o: Types.Value, receiver: Types.Value, key: []const u8, value: Types.Value, own_desc_in: ?OwnDesc) bool {
    var own_desc = own_desc_in;
    if (own_desc == null) {
        if (protoOfValue(env, o)) |parent| {
            if (env.throw_hit) return false;
            return ordinarySetWithOwnDesc(env, parent, receiver, key, value, ownDescOf(env, parent, key));
        }
        if (env.throw_hit) return false;
        own_desc = .{ .is_accessor = false, .value = .{ .void = {} }, .writable = true, .enumerable = true, .configurable = true };
    }
    const desc = own_desc.?;
    if (desc.is_accessor) {
        const setter = desc.set orelse return false;
        var setter_args = [_]Types.Value{value};
        _ = callFunctionValue(setter, setter_args[0..], env, receiver) catch return false;
        return !env.throw_hit;
    }
    if (!desc.writable) return false;
    const existing = receiverOwnDesc(env, receiver, key);
    if (env.throw_hit) return false;
    if (existing) |ex| {
        if (ex.is_accessor) return false;
        if (!ex.writable) return false;
        const dobj = makeDataDescObject(env, value, null, null, null) orelse return false;
        return defineOnReceiver(env, receiver, key, dobj);
    }
    const dobj = makeDataDescObject(env, value, true, true, true) orelse return false;
    return defineOnReceiver(env, receiver, key, dobj);
}

/// OrdinarySet(target, key, value, receiver) for Reflect.set when the
/// receiver differs from the target (receiver [[GetOwnProperty]] /
/// [[DefineOwnProperty]] traps fire for Proxy receivers).
pub fn reflectOrdinarySet(env: *Types.Environment, target: Types.Value, key: []const u8, value: Types.Value, receiver: Types.Value) bool {
    return ordinarySetWithOwnDesc(env, target, receiver, key, value, ownDescOf(env, target, key));
}

fn functionLengthOf(node: *Ast.Node) Types.Value {
    var params: []const []const u8 = &.{};
    var defaults: []const ?*Ast.Node = &.{};
    switch (node.*) {
        .FunctionDeclaration => |f| { params = f.parameters; defaults = f.param_defaults; },
        .ArrowFunction => |f| { params = f.parameters; defaults = f.param_defaults; },
        .GeneratorDeclaration => |f| { params = f.parameters; defaults = f.param_defaults; },
        else => {},
    }
    var count: usize = 0;
    while (count < params.len) : (count += 1) {
        if (count < defaults.len and defaults[count] != null) break;
    }
    return .{ .integer = @intCast(count) };
}

fn functionNodeOf(v: Types.Value) ?*Ast.Node {
    return switch (v) {
        .function => @alignCast(@ptrCast(v.function)),
        .closure => |cl| @alignCast(@ptrCast(cl.func_node)),
        else => null,
    };
}

/// `Object.getOwnPropertyDescriptor(obj, key)`.
pub fn GetOwnPropertyDescriptor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2) return .{ .value = .{ .void = {} } };
    const key = keyString(env, args[1]) orelse return .{ .value = .{ .void = {} } };
    if (proxyMod.isProxy(args[0])) {
        const desc = proxyGetOwnPropertyDescriptor(env, args[0], key);
        return .{ .value = if (desc) |d| Types.Value{ .js_object = d } else Types.Value{ .void = {} } };
    }
    if (functionNodeOf(args[0])) |fn_node| {
        if (env.isFunctionPropertyDeleted(fn_node, key)) return .{ .value = .{ .void = {} } };
        const bag = env.getFunctionProperties(fn_node) catch null;
        if (bag) |b| {
            if (b.properties.get(key)) |value| {
                // `name` and `length` are non-writable/non-enumerable even
                // when their value lives in the function property bag
                // (for example an inferred name).
                if (std.mem.eql(u8, key, "name") or std.mem.eql(u8, key, "length")) {
                    const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
                    desc.properties.put("value", value) catch {};
                    desc.properties.put("writable", .{ .boolean = false }) catch {};
                    desc.properties.put("enumerable", .{ .boolean = false }) catch {};
                    desc.properties.put("configurable", .{ .boolean = true }) catch {};
                    return .{ .value = .{ .js_object = desc } };
                }
                const desc = descriptorFor(env, b, key, value) orelse return .{ .value = .{ .void = {} } };
                return .{ .value = .{ .js_object = desc } };
            }
        }
        const is_name = std.mem.eql(u8, key, "name");
        const is_length = std.mem.eql(u8, key, "length");
        const is_prototype = std.mem.eql(u8, key, "prototype");
        if (is_name or is_length or is_prototype) {
            const value: Types.Value = if (is_name) blk: {
                const name = switch (fn_node.*) {
                    .FunctionDeclaration => |f| f.name,
                    .GeneratorDeclaration => |f| f.name,
                    else => "",
                };
                break :blk .{ .string = name };
            } else if (is_length) functionLengthOf(fn_node) else blk: {
                if (fn_node.* != .FunctionDeclaration) return .{ .value = .{ .void = {} } };
                const proto = env.getFunctionPrototype(fn_node) catch return .{ .value = .{ .void = {} } };
                break :blk .{ .js_object = proto };
            };
            const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
            desc.properties.put("value", value) catch {};
            desc.properties.put("writable", .{ .boolean = is_prototype }) catch {};
            desc.properties.put("enumerable", .{ .boolean = false }) catch {};
            desc.properties.put("configurable", .{ .boolean = !is_prototype }) catch {};
            return .{ .value = .{ .js_object = desc } };
        }
        return .{ .value = .{ .void = {} } };
    }
    if (args[0] == .array) {
        const arr = args[0].array;
        if (std.mem.eql(u8, key, "length")) {
            const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
            desc.properties.put("value", .{ .integer = @intCast(arr.elements.items.len) }) catch {};
            desc.properties.put("writable", .{ .boolean = true }) catch {};
            desc.properties.put("enumerable", .{ .boolean = false }) catch {};
            desc.properties.put("configurable", .{ .boolean = false }) catch {};
            return .{ .value = .{ .js_object = desc } };
        }
        if (arr.extras) |extras| {
            if (extras.properties.get(key)) |value| {
                const desc = descriptorFor(env, extras, key, value) orelse return .{ .value = .{ .void = {} } };
                return .{ .value = .{ .js_object = desc } };
            }
        }
        if (std.fmt.parseInt(usize, key, 10) catch null) |index| {
            if (index < arr.elements.items.len and arr.elements.items[index] != .hole) {
                const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
                desc.properties.put("value", arr.elements.items[index]) catch {};
                desc.properties.put("writable", .{ .boolean = true }) catch {};
                desc.properties.put("enumerable", .{ .boolean = true }) catch {};
                desc.properties.put("configurable", .{ .boolean = true }) catch {};
                return .{ .value = .{ .js_object = desc } };
            }
        }
        return .{ .value = .{ .void = {} } };
    }
    if (args[0] == .regexp) {
        // Own properties in extras shadow everything; `lastIndex` is
        // the slot-backed non-configurable own property; the other
        // named properties are accessors on RegExp.prototype.
        if (args[0].regexp.extras) |extras| {
            if (extras.properties.get(key)) |value| {
                const desc = descriptorFor(env, extras, key, value) orelse return .{ .value = .{ .void = {} } };
                return .{ .value = .{ .js_object = desc } };
            }
        }
        if (!std.mem.eql(u8, key, "lastIndex")) return .{ .value = .{ .void = {} } };
        const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
        desc.properties.put("value", @import("../regex/regexp.zig").getProperty(args[0].regexp, key)) catch {};
        desc.properties.put("writable", .{ .boolean = args[0].regexp.last_index_writable }) catch {};
        desc.properties.put("enumerable", .{ .boolean = false }) catch {};
        desc.properties.put("configurable", .{ .boolean = false }) catch {};
        return .{ .value = .{ .js_object = desc } };
    }
    if (args[0] == .object) {
        const impl: *const Types.BuiltinObjectImpl = @ptrCast(@alignCast(args[0].object));
        if (std.mem.eql(u8, impl.name, "RegExp") and std.mem.eql(u8, key, "@@species")) {
            const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
            desc.properties.put("get", regexpMod.makeSpeciesGetterValue(env)) catch {};
            desc.properties.put("set", .{ .void = {} }) catch {};
            desc.properties.put("enumerable", .{ .boolean = false }) catch {};
            desc.properties.put("configurable", .{ .boolean = true }) catch {};
            return .{ .value = .{ .js_object = desc } };
        }
        return .{ .value = .{ .void = {} } };
    }
    if (args[0] != .js_object) return .{ .value = .{ .void = {} } };
    if (args[0].js_object.slotGet("@@type")) |tag| {
        if (tag == .string and std.mem.eql(u8, tag.string, "TypedArray")) {
            const virtual = std.mem.eql(u8, key, "byteLength") or std.mem.eql(u8, key, "byteOffset") or
                std.mem.eql(u8, key, "length") or std.mem.eql(u8, key, "buffer");
            if (virtual) {
                const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
                const getter = newObject(env) orelse return .{ .value = .{ .void = {} } };
                getter.slotSet("@@native", .{ .string = "BuiltinMethod" }) catch {};
                getter.slotSet("@@callable", .{ .boolean = true }) catch {};
                getter.slotSet("@@builtin", .{ .string = "TypedArray" }) catch {};
                getter.slotSet("@@method", .{ .string = key }) catch {};
                desc.properties.put("get", .{ .js_object = getter }) catch {};
                desc.properties.put("set", .{ .void = {} }) catch {};
                desc.properties.put("enumerable", .{ .boolean = false }) catch {};
                desc.properties.put("configurable", .{ .boolean = true }) catch {};
                return .{ .value = .{ .js_object = desc } };
            }
        }
    }
    const value = args[0].js_object.properties.get(key) orelse return .{ .value = .{ .void = {} } };
    if (args[0].js_object.slotGet("@@class") != null and std.mem.eql(u8, key, "name")) {
        const desc = newObject(env) orelse return .{ .value = .{ .void = {} } };
        desc.properties.put("value", value) catch {};
        desc.properties.put("writable", .{ .boolean = false }) catch {};
        desc.properties.put("enumerable", .{ .boolean = false }) catch {};
        desc.properties.put("configurable", .{ .boolean = true }) catch {};
        return .{ .value = .{ .js_object = desc } };
    }
    const desc = descriptorFor(env, args[0].js_object, key, value) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = desc } };
}

/// `Object.getOwnPropertyDescriptors(obj)`.
pub fn GetOwnPropertyDescriptors(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const result = newObject(env) orelse return .{ .value = .{ .void = {} } };
    if (args.len == 0) return .{ .value = .{ .js_object = result } };
    if (args[0] == .regexp) {
        var desc_args = [_]Types.Value{ args[0], .{ .string = "lastIndex" } };
        const desc = GetOwnPropertyDescriptor(desc_args[0..], env);
        if (desc == .value and desc.value == .js_object) {
            result.properties.put("lastIndex", desc.value) catch {};
        }
        if (args[0].regexp.extras) |extras| {
            var it = extras.properties.iterator();
            while (it.next()) |entry| {
                const d = descriptorFor(env, extras, entry.key_ptr.*, entry.value_ptr.*) orelse continue;
                result.properties.put(entry.key_ptr.*, .{ .js_object = d }) catch {};
            }
        }
        return .{ .value = .{ .js_object = result } };
    }
    if (args[0] != .js_object) return .{ .value = .{ .js_object = result } };
    const ordered = args[0].js_object.getOwnKeys(env.allocator, &env.arrays) catch return .{ .value = .{ .js_object = result } };
    for (ordered.elements.items) |key_val| {
        const key = key_val.string;
        const value = args[0].js_object.properties.get(key) orelse continue;
        const desc = descriptorFor(env, args[0].js_object, key, value) orelse continue;
        result.properties.put(key, .{ .js_object = desc }) catch {};
    }
    return .{ .value = .{ .js_object = result } };
}

/// `Object.getOwnPropertySymbols(obj)` — symbol keys are stored as
/// `@@<property_key>` strings, so map them back through the live symbol
/// registry instead of exposing internal `@@` tags.
pub fn GetOwnPropertySymbols(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const result = newArray(env) orelse return .{ .value = .{ .void = {} } };
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .array = result } };
    const obj = args[0].js_object;
    const rt = env.root();
    for (rt.symbols.items) |sym| {
        const key = Ast.symbolPropertyName(env.allocator, sym.property_key) catch continue;
        defer env.allocator.free(key);
        if (obj.properties.contains(key)) {
            result.elements.append(env.allocator, .{ .symbol = sym }) catch {};
        }
    }
    return .{ .value = .{ .array = result } };
}

/// `Object.defineProperty(obj, key, descriptor)`.
pub fn DefineProperty(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 3) {
        throwTypeError(env, "Object.defineProperty called on non-object");
        return .{ .value = .{ .void = {} } };
    }
    const key = keyString(env, args[1]) orelse {
        throwTypeError(env, "Invalid property key");
        return .{ .value = .{ .void = {} } };
    };
    if (proxyMod.isProxy(args[0])) {
        if (args[2] != .js_object) {
            throwTypeError(env, "Property descriptor must be an object");
            return .{ .value = .{ .void = {} } };
        }
        if (!proxyDefineOwnProperty(env, args[0], key, args[2].js_object)) {
            if (!env.throw_hit) {
                const msg = std.fmt.allocPrint(env.allocator, "Cannot define property {s}", .{key}) catch {
                    throwTypeError(env, "Cannot define property");
                    return .{ .value = .{ .void = {} } };
                };
                defer env.allocator.free(msg);
                throwTypeError(env, msg);
            }
            return .{ .value = .{ .void = {} } };
        }
        return .{ .value = args[0] };
    }
    if (args[0] == .array) {
        // Arrays: define on the extras object (shadow storage).
        if (args[2] != .js_object) {
            throwTypeError(env, "Property descriptor must be an object");
            return .{ .value = .{ .void = {} } };
        }
        const arr = args[0].array;
        if (arr.extras == null) {
            const extras = Ast.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
            // Owned by the array (freed in ArrayObject.deinit), not the env.
            arr.extras = extras;
        }
        // Grow the dense length with holes so the defined index is inside
        // the array's length (spec Array length semantics).
        if (std.fmt.parseInt(usize, key, 10) catch null) |idx| {
            const is_index = blk: {
                var canonical_buf: [32]u8 = undefined;
                const canon = std.fmt.bufPrint(&canonical_buf, "{d}", .{idx}) catch break :blk false;
                break :blk std.mem.eql(u8, canon, key) and idx < 4294967295;
            };
            if (is_index) {
                while (arr.elements.items.len <= idx) {
                    arr.elements.append(env.allocator, .{ .hole = {} }) catch break;
                }
            }
        }
        // Materialize the shadowing element so its current value is the
        // defineProperty baseline for `value` descriptors.
        if (!definePropertyValue(env, arr.extras.?, key, args[2].js_object)) {
            return .{ .value = .{ .void = {} } };
        }
        return .{ .value = args[0] };
    }
    if (args[0] == .regexp) {
        if (args[2] != .js_object) {
            throwTypeError(env, "Property descriptor must be an object");
            return .{ .value = .{ .void = {} } };
        }
        const re = args[0].regexp;
        const desc = args[2].js_object;
        if (std.mem.eql(u8, key, "lastIndex")) {
            // Non-configurable writable data property: only a value
            // change (while writable) and clearing `writable` are legal.
            const has_accessor = desc.properties.get("get") != null or desc.properties.get("set") != null;
            if (has_accessor or boolField(desc, "enumerable") == true or boolField(desc, "configurable") == true) {
                throwTypeError(env, "Cannot redefine property: lastIndex");
                return .{ .value = .{ .void = {} } };
            }
            if (desc.properties.get("value")) |v| {
                if (!re.last_index_writable) {
                    throwTypeError(env, "Cannot redefine property: lastIndex");
                    return .{ .value = .{ .void = {} } };
                }
                regexpMod.setProperty(re, "lastIndex", v) catch {};
            }
            if (boolField(desc, "writable")) |w| {
                if (!re.last_index_writable and w) {
                    throwTypeError(env, "Cannot redefine property: lastIndex");
                    return .{ .value = .{ .void = {} } };
                }
                re.last_index_writable = w;
            }
            return .{ .value = args[0] };
        }
        const extras = regexpMod.ensureExtras(env, re) orelse return .{ .value = .{ .void = {} } };
        if (!definePropertyValue(env, extras, key, desc)) {
            return .{ .value = .{ .void = {} } };
        }
        return .{ .value = args[0] };
    }
    if (args[0] == .function or args[0] == .closure) {
        if (args[2] != .js_object) {
            throwTypeError(env, "Property descriptor must be an object");
            return .{ .value = .{ .void = {} } };
        }
        const node: *Ast.Node = switch (args[0]) {
            .function => @ptrCast(@alignCast(args[0].function)),
            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
            else => unreachable,
        };
        const bag = env.getFunctionProperties(node) catch return .{ .value = .{ .void = {} } };
        if (!definePropertyValue(env, bag, key, args[2].js_object)) {
            return .{ .value = .{ .void = {} } };
        }
        return .{ .value = args[0] };
    }
    if (args[0] != .js_object) {
        throwTypeError(env, "Object.defineProperty called on non-object");
        return .{ .value = .{ .void = {} } };
    }
    if (args[2] != .js_object or !definePropertyValue(env, args[0].js_object, key, args[2].js_object)) {
        return .{ .value = .{ .void = {} } };
    }
    return .{ .value = .{ .js_object = args[0].js_object } };
}

/// `Object.defineProperties(obj, descriptors)`.
pub fn DefineProperties(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len >= 2 and (args[0] == .function or args[0] == .closure) and args[1] == .js_object) {
        var it = args[1].js_object.properties.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            if (key.len >= 2 and std.mem.eql(u8, key[0..2], "@@")) continue;
            if (entry.value_ptr.* != .js_object) {
                throwTypeError(env, "Property descriptor must be an object");
                return .{ .value = .{ .void = {} } };
            }
            var one = [_]Types.Value{ args[0], .{ .string = key }, entry.value_ptr.* };
            _ = DefineProperty(one[0..], env);
            if (env.throw_hit) return .{ .value = .{ .void = {} } };
        }
        return .{ .value = args[0] };
    }
    if (args.len >= 2 and args[0] == .regexp and args[1] == .js_object) {
        var it = args[1].js_object.properties.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            if (key.len >= 2 and std.mem.eql(u8, key[0..2], "@@")) continue;
            if (entry.value_ptr.* != .js_object) {
                throwTypeError(env, "Property descriptor must be an object");
                return .{ .value = .{ .void = {} } };
            }
            var one = [_]Types.Value{ args[0], .{ .string = key }, entry.value_ptr.* };
            _ = DefineProperty(one[0..], env);
            if (env.throw_hit) return .{ .value = .{ .void = {} } };
        }
        return .{ .value = args[0] };
    }
    if (args.len < 2 or args[0] != .js_object or args[1] != .js_object) {
        throwTypeError(env, "Object.defineProperties called on non-object");
        return .{ .value = .{ .void = {} } };
    }
    if (!definePropertiesFrom(env, args[0].js_object, args[1].js_object)) {
        return .{ .value = .{ .void = {} } };
    }
    return .{ .value = .{ .js_object = args[0].js_object } };
}

/// `Object.getPrototypeOf(obj)`.
pub fn GetPrototypeOf(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) {
        throwTypeError(env, "Object.getPrototypeOf called on non-object");
        return .{ .value = .{ .void = {} } };
    }
    // Primitive values are boxed for this operation: Object.getPrototypeOf("")
    // is String.prototype (ES2015+).
    const wrapper_name: ?[]const u8 = switch (args[0]) {
        .string => "String",
        .integer, .float => "Number",
        .boolean => "Boolean",
        .symbol => "Symbol",
        .big_int => "BigInt",
        else => null,
    };
    if (wrapper_name) |name| {
        const proto = env.getBuiltinPrototype(name) orelse return .{ .value = .{ .null = {} } };
        return .{ .value = .{ .js_object = proto } };
    }
    if (!isObject(args[0])) {
        throwTypeError(env, "Object.getPrototypeOf called on non-object");
        return .{ .value = .{ .void = {} } };
    }
    if (proxyMod.isProxy(args[0])) {
        return proxyGetPrototypeOf(args[0], env);
    }
    const object_proto = env.objectPrototype();
    const proto: ?*Ast.ObjectValue = switch (args[0]) {
        .js_object => |obj| obj.prototype,
        .array => |arr| if (arr.prototype_set) arr.prototype else env.arrayPrototype(),
        .function, .closure, .generator => if (callableNode(args[0])) |node| env.getFunctionObjectPrototype(node) else env.functionPrototype(),
        .object => env.functionPrototype() orelse object_proto,
        .regexp => |re| @import("../regex/regexp.zig").effectivePrototype(env, re) orelse object_proto,
        .symbol => env.getBuiltinPrototype("Symbol") orelse object_proto,
        .big_int => env.getBuiltinPrototype("BigInt") orelse object_proto,
        else => object_proto,
    };
    return .{ .value = if (proto) |p| .{ .js_object = p } else .{ .null = {} } };
}

/// `[[GetPrototypeOf]]` for proxies: invoke the handler trap when present,
/// otherwise forward to the target.
fn proxyGetPrototypeOf(proxy: Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    const target = proxyMod.getTarget(proxy) orelse {
        throwTypeError(env, "Proxy has no target");
        return fail;
    };
    if (proxyMod.getHandler(proxy)) |handler| {
        if (handler == .js_object) {
            if (handler.js_object.properties.get("getPrototypeOf")) |trap| {
                var trap_args = [_]Types.Value{target};
                const result = callFunctionValue(trap, &trap_args, env, handler) catch {
                    return fail;
                };
                if (result == .null) return .{ .value = .{ .null = {} } };
                if (isObject(result)) return .{ .value = result };
                throwTypeError(env, "getPrototypeOf trap must return an object or null");
                return fail;
            }
        }
    }
    var forwarded = [_]Types.Value{target};
    return GetPrototypeOf(&forwarded, env);
}

/// `Object.setPrototypeOf(obj, proto)`.
pub fn SetPrototypeOf(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or !isObject(args[0])) {
        throwTypeError(env, "Object.setPrototypeOf called on non-object");
        return .{ .value = .{ .void = {} } };
    }
    const proto: ?*Ast.ObjectValue = switch (args[1]) {
        .null => null,
        .js_object => |p| p,
        else => {
            throwTypeError(env, "Object prototype may only be an Object or null");
            return .{ .value = .{ .void = {} } };
        },
    };
    switch (args[0]) {
        .js_object => |target| {
            if (!target.extensible) {
                throwTypeError(env, "Cannot set prototype of a non-extensible object");
                return .{ .value = .{ .void = {} } };
            }
            var cursor = proto;
            while (cursor) |p| {
                if (p == target) {
                    throwTypeError(env, "Cyclic __proto__ value");
                    return .{ .value = .{ .void = {} } };
                }
                cursor = p.prototype;
            }
            target.prototype = proto;
            return .{ .value = .{ .js_object = target } };
        },
        .array => |target| {
            target.prototype = proto;
            target.prototype_set = true;
            return .{ .value = args[0] };
        },
        .regexp => |target| {
            target.prototype = proto;
            target.prototype_set = true;
            return .{ .value = args[0] };
        },
        .function, .closure, .generator => {
            const node = callableNode(args[0]) orelse {
                throwTypeError(env, "Object.setPrototypeOf called on non-object");
                return .{ .value = .{ .void = {} } };
            };
            env.setFunctionObjectPrototype(node, proto) catch {
                throwTypeError(env, "Object.setPrototypeOf failed");
                return .{ .value = .{ .void = {} } };
            };
            return .{ .value = args[0] };
        },
        else => {
            throwTypeError(env, "Object.setPrototypeOf called on non-object");
            return .{ .value = .{ .void = {} } };
        },
    }
}

/// Extract the AST node identity of a callable value, used by the function
/// side table that stores own properties and a custom [[Prototype]].
fn callableNode(value: Types.Value) ?*Ast.Node {
    return switch (value) {
        .function => |f| @ptrCast(@alignCast(f)),
        .closure => |c| @ptrCast(@alignCast(c.func_node)),
        .generator => |g| @ptrCast(@alignCast(g.func_node)),
        else => null,
    };
}

pub fn Freeze(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    if (args[0] == .js_object) {
        args[0].js_object.frozen = true;
        args[0].js_object.sealed = true;
        args[0].js_object.extensible = false;
    }
    if (args[0] == .regexp) {
        if (regexpMod.ensureExtras(env, args[0].regexp)) |extras| {
            extras.frozen = true;
            extras.sealed = true;
            extras.extensible = false;
        }
        args[0].regexp.last_index_writable = false;
    }
    return .{ .value = args[0] };
}

pub fn Seal(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    if (args[0] == .js_object) {
        args[0].js_object.sealed = true;
        args[0].js_object.extensible = false;
    }
    if (args[0] == .regexp) {
        if (regexpMod.ensureExtras(env, args[0].regexp)) |extras| {
            extras.sealed = true;
            extras.extensible = false;
        }
    }
    return .{ .value = args[0] };
}

pub fn PreventExtensions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .void = {} } };
    if (args[0] == .js_object) args[0].js_object.extensible = false;
    if (args[0] == .regexp) {
        if (regexpMod.ensureExtras(env, args[0].regexp)) |extras| extras.extensible = false;
    }
    return .{ .value = args[0] };
}

pub fn IsExtensible(args: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .boolean = false } };
    if (args[0] == .regexp) {
        return .{ .value = .{ .boolean = if (args[0].regexp.extras) |extras| extras.extensible else true } };
    }
    if (args[0] != .js_object) return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = args[0].js_object.extensible } };
}

pub fn IsSealed(args: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .boolean = true } };
    if (args[0] != .js_object) return .{ .value = .{ .boolean = true } };
    return .{ .value = .{ .boolean = args[0].js_object.sealed } };
}

pub fn IsFrozen(args: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .boolean = true } };
    if (args[0] != .js_object) return .{ .value = .{ .boolean = true } };
    return .{ .value = .{ .boolean = args[0].js_object.frozen } };
}

const testing = std.testing;

test "Object.is distinguishes -0 and treats NaN as equal" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    var nan_args = [_]Types.Value{ .{ .float = std.math.nan(f64) }, .{ .float = std.math.nan(f64) } };
    const nan = Is(&nan_args, &env);
    try testing.expect(nan.value.boolean);
    var zero_args = [_]Types.Value{ .{ .integer = 0 }, .{ .float = -0.0 } };
    const zero = Is(&zero_args, &env);
    try testing.expect(!zero.value.boolean);
}

test "Object.defineProperty accepts accessors on new properties" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const target = newObject(&env).?;
    const desc = newObject(&env).?;
    try desc.properties.put("get", .{ .integer = 1 });
    try desc.properties.put("enumerable", .{ .boolean = true });
    try desc.properties.put("configurable", .{ .boolean = true });

    var args = [_]Types.Value{ .{ .js_object = target }, .{ .string = "half" }, .{ .js_object = desc } };
    _ = DefineProperty(&args, &env);
    try testing.expect(!env.throw_hit);
    try testing.expect(target.properties.contains("half"));
    try testing.expect(target.descriptorOf("half").enumerable);
    try testing.expect(target.descriptorOf("half").configurable);

    var desc_args = [_]Types.Value{ .{ .js_object = target }, .{ .string = "half" } };
    const got = GetOwnPropertyDescriptor(&desc_args, &env);
    try testing.expect(got.value == .js_object);
    const enumerable = got.value.js_object.properties.get("enumerable").?;
    try testing.expect(enumerable == .boolean and enumerable.boolean);
}
test "Object.getOwnPropertySymbols maps @@ keys back to symbols" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const obj = try Ast.ObjectValue.init(allocator);
    try env.objects.append(allocator, obj);
    const sym = try env.createSymbol("x");
    const key = try Ast.symbolPropertyName(allocator, sym.property_key);
    defer allocator.free(key);
    try obj.properties.put(key, .{ .integer = 1 });
    try obj.slotSet("@@type", .{ .string = "internal" });

    var args = [_]Types.Value{.{ .js_object = obj }};
    const result = GetOwnPropertySymbols(&args, &env);
    try testing.expect(result.value == .array);
    try testing.expectEqual(@as(usize, 1), result.value.array.elements.items.len);
    const found = result.value.array.elements.items[0];
    try testing.expect(found == .symbol);
    try testing.expect(found.symbol == sym);
}
