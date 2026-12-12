// Object.prototype — the singleton prototype shared by all plain object literals.
// Owns stub dispatcher js_objects for: toString, valueOf, hasOwnProperty.
// Each stub is keyed by `@@native = "ObjectProtoMethod"` + `@@name = "<method>"`.
// vm.zig method_call recognizes this marker and dispatches to the right
// native implementation (passing `this` as the receiver).
const std = @import("std");
const runtime = @import("../../types/runtime.zig");
const builtinsTypes = @import("../../types/types.zig");
const ObjectValue = runtime.ObjectValue;
const Value = runtime.Value;

const PROTOTYPE_TAG = "ObjectProtoMethod";

/// Build the Object.prototype singleton. Every stub ObjectValue created
/// here is also appended to `objects_list` so the root environment's
/// deinit will free it alongside `proto` itself. Without this tracking,
/// the stubs leak at shutdown (they're not in env.objects otherwise).
pub fn createObjectPrototype(allocator: std.mem.Allocator, objects_list: *std.ArrayList(*ObjectValue)) !*ObjectValue {
    const proto = try ObjectValue.initWithProto(allocator, null);
    try objects_list.append(allocator, proto);

    // toString(): returns "[object Object]" for plain objects.
    {
        const stub = try makeStub(allocator, "toString", 0);
        try objects_list.append(allocator, stub);
        try proto.properties.put("toString", .{ .js_object = stub });
    }
    // valueOf(): returns the receiver (`this`).
    {
        const stub = try makeStub(allocator, "valueOf", 0);
        try objects_list.append(allocator, stub);
        try proto.properties.put("valueOf", .{ .js_object = stub });
    }
    // hasOwnProperty(name): returns true if `name` is a direct property.
    {
        const stub = try makeStub(allocator, "hasOwnProperty", 1);
        try objects_list.append(allocator, stub);
        try proto.properties.put("hasOwnProperty", .{ .js_object = stub });
    }
    // propertyIsEnumerable(name): true for own enumerable properties.
    {
        const stub = try makeStub(allocator, "propertyIsEnumerable", 1);
        try objects_list.append(allocator, stub);
        try proto.properties.put("propertyIsEnumerable", .{ .js_object = stub });
    }
    // isPrototypeOf(other): true when this object is in other's chain.
    {
        const stub = try makeStub(allocator, "isPrototypeOf", 1);
        try objects_list.append(allocator, stub);
        try proto.properties.put("isPrototypeOf", .{ .js_object = stub });
        try proto.setDescriptor("isPrototypeOf", .{ .writable = true, .enumerable = false, .configurable = true });
    }
    // __defineGetter__/__defineSetter__/__lookupGetter__/__lookupSetter__.
    for ([_]struct { name: []const u8, len: u8 }{
        .{ .name = "__defineGetter__", .len = 2 },
        .{ .name = "__defineSetter__", .len = 2 },
        .{ .name = "__lookupGetter__", .len = 1 },
        .{ .name = "__lookupSetter__", .len = 1 },
    }) |row| {
        const stub = try makeStub(allocator, row.name, row.len);
        try objects_list.append(allocator, stub);
        try proto.properties.put(row.name, .{ .js_object = stub });
        try proto.setDescriptor(row.name, .{ .writable = true, .enumerable = false, .configurable = true });
    }
    // toLocaleString(): delegates to the receiver's toString.
    {
        const stub = try makeStub(allocator, "toLocaleString", 0);
        try objects_list.append(allocator, stub);
        try proto.properties.put("toLocaleString", .{ .js_object = stub });
        try proto.setDescriptor("toLocaleString", .{ .writable = true, .enumerable = false, .configurable = true });
    }

    return proto;
}

fn makeStub(allocator: std.mem.Allocator, name: []const u8, length: u8) !*ObjectValue {
    const stub = try ObjectValue.init(allocator);
    try stub.slotSet("@@native", .{ .string = PROTOTYPE_TAG });
    try stub.slotSet("@@name", .{ .string = name });
    try stub.properties.put("name", .{ .string = name });
    try stub.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
    try stub.properties.put("length", .{ .integer = length });
    try stub.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
    return stub;
}

/// Create an empty builtin prototype object (Array.prototype,
/// Function.prototype, …). The prototype chain link is what makes
/// `Object.getPrototypeOf([]) === Array.prototype` observable; methods
/// are added lazily by the builtin that owns the prototype.
pub fn createBuiltinPrototype(
    allocator: std.mem.Allocator,
    objects_list: *std.ArrayList(*ObjectValue),
    parent: ?*ObjectValue,
    name: []const u8,
) !*ObjectValue {
    const proto = try ObjectValue.initWithProto(allocator, parent);
    errdefer proto.deinit();
    try objects_list.append(allocator, proto);
    try proto.slotSet("@@proto_name", .{ .string = name });
    return proto;
}

const BUILTIN_METHOD_TAG = "BuiltinMethod";

/// Populate a builtin prototype with callable method placeholders. The
/// placeholders carry the owning builtin and method name; callFunctionValue
/// turns them into normal builtin calls (with an explicit receiver if one
/// was supplied through Function.prototype.call).
pub fn addMethodStubs(
    allocator: std.mem.Allocator,
    proto: *ObjectValue,
    objects_list: *std.ArrayList(*ObjectValue),
    builtin_name: []const u8,
    methods: []const []const u8,
) !void {
    try addMethodStubsWithLengths(allocator, proto, objects_list, builtin_name, methods, null);
}

/// Same as `addMethodStubs`, but `lengths[i]` (when non-null) is installed
/// as the stub's `length` property. Every stub gets a non-enumerable
/// `name` property per ECMA-262 function-object requirements.
fn symbolDisplayName(method: []const u8) []const u8 {
    const table = [_][2][]const u8{
        .{ "@@match", "[Symbol.match]" },
        .{ "@@matchAll", "[Symbol.matchAll]" },
        .{ "@@replace", "[Symbol.replace]" },
        .{ "@@search", "[Symbol.search]" },
        .{ "@@split", "[Symbol.split]" },
        .{ "@@species", "[Symbol.species]" },
        .{ "@@iterator", "[Symbol.iterator]" },
        .{ "@@asyncIterator", "[Symbol.asyncIterator]" },
        .{ "@@toStringTag", "[Symbol.toStringTag]" },
        .{ "@@toPrimitive", "[Symbol.toPrimitive]" },
        .{ "@@hasInstance", "[Symbol.hasInstance]" },
        .{ "@@unscopables", "[Symbol.unscopables]" },
        .{ "@@dispose", "[Symbol.dispose]" },
        .{ "@@asyncDispose", "[Symbol.asyncDispose]" },
    };
    for (table) |row| {
        if (std.mem.eql(u8, method, row[0])) return row[1];
    }
    return method;
}

pub fn addMethodStubsWithLengths(
    allocator: std.mem.Allocator,
    proto: *ObjectValue,
    objects_list: *std.ArrayList(*ObjectValue),
    builtin_name: []const u8,
    methods: []const []const u8,
    lengths: ?[]const ?u8,
) !void {
    const call_helper = try makeFunctionHelper(allocator, "call");
    errdefer call_helper.deinit();
    try objects_list.append(allocator, call_helper);
    const apply_helper = try makeFunctionHelper(allocator, "apply");
    errdefer apply_helper.deinit();
    try objects_list.append(allocator, apply_helper);
    const bind_helper = try makeFunctionHelper(allocator, "bind");
    errdefer bind_helper.deinit();
    try objects_list.append(allocator, bind_helper);
    for (methods, 0..) |method, mi| {
        const stub = try ObjectValue.initWithProto(allocator, proto);
        errdefer stub.deinit();
        try objects_list.append(allocator, stub);
        try stub.slotSet("@@native", .{ .string = BUILTIN_METHOD_TAG });
        try stub.slotSet("@@callable", .{ .boolean = true });
        try stub.slotSet("@@builtin", .{ .string = builtin_name });
        try stub.slotSet("@@method", .{ .string = method });
        // Symbol-keyed methods are named "[Symbol.x]" per spec. Static
        // strings only: allocating here would leak (no owner frees them).
        const display_name: []const u8 = blk: {
            const named = builtinsTypes.builtinMethodDisplayName(builtin_name, method);
            if (!std.mem.eql(u8, named, method)) break :blk named;
            break :blk symbolDisplayName(method);
        };
        try stub.properties.put("name", .{ .string = display_name });
        try stub.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
        const declared_length: i64 = blk: {
            if (lengths) |ls| {
                if (mi < ls.len) {
                    if (ls[mi]) |declared| break :blk declared;
                }
            }
            if (builtinsTypes.builtinMethodLength(builtin_name, method)) |known| break :blk known;
            break :blk 0;
        };
        try stub.properties.put("length", .{ .integer = declared_length });
        try stub.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
        try stub.properties.put("call", .{ .js_object = call_helper });
        try stub.properties.put("apply", .{ .js_object = apply_helper });
        try stub.properties.put("bind", .{ .js_object = bind_helper });
        try proto.properties.put(method, .{ .js_object = stub });
        try proto.setDescriptor(method, .{ .writable = true, .enumerable = false, .configurable = true });
    }
}

fn makeFunctionHelper(allocator: std.mem.Allocator, kind: []const u8) !*ObjectValue {
    const helper = try ObjectValue.init(allocator);
    errdefer helper.deinit();
    try helper.slotSet("@@native", .{ .string = "FunctionHelper" });
    try helper.slotSet("@@callable", .{ .boolean = true });
    try helper.slotSet("@@helper", .{ .string = kind });
    try helper.properties.put("name", .{ .string = kind });
    try helper.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
    const helper_length: i64 = if (std.mem.eql(u8, kind, "apply")) 2 else 1;
    try helper.properties.put("length", .{ .integer = helper_length });
    try helper.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
    return helper;
}

pub fn isFunctionHelper(v: Value) ?[]const u8 {
    if (v != .js_object) return null;
    const tag = v.js_object.slotGet("@@native") orelse return null;
    if (tag != .string or !std.mem.eql(u8, tag.string, "FunctionHelper")) return null;
    const kind = v.js_object.slotGet("@@helper") orelse return null;
    return if (kind == .string) kind.string else null;
}

/// Re-parent every builtin method placeholder on `proto` to
/// Function.prototype. Function objects are not instances of the prototype
/// that owns them: `Array.prototype.map.toString` is
/// Function.prototype.toString, not Array.prototype.toString.
pub fn linkMethodStubsToFunctionPrototype(proto: *ObjectValue, function_proto: *ObjectValue) void {
    var it = proto.properties.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* != .js_object) continue;
        const candidate = entry.value_ptr.js_object;
        if (isBuiltinMethod(.{ .js_object = candidate }) != null) {
            candidate.prototype = function_proto;
        }
    }
}

pub fn isBuiltinMethod(v: Value) ?*ObjectValue {
    if (v != .js_object) return null;
    const tag = v.js_object.slotGet("@@native") orelse return null;
    if (tag != .string or !std.mem.eql(u8, tag.string, BUILTIN_METHOD_TAG)) return null;
    return v.js_object;
}

pub fn isObjectPrototypeMethodStub(v: Value) ?[]const u8 {
    if (v != .js_object) return null;
    const obj = v.js_object;
    if (obj.slotGet("@@native")) |tag_val| {
        if (tag_val == .string and std.mem.eql(u8, tag_val.string, PROTOTYPE_TAG)) {
            return obj.slotGet("@@name").?.string;
        }
    }
    return null;
}

pub const TAG = PROTOTYPE_TAG;

/// `Object.prototype.__proto__` getter (Annex B): the receiver's
/// [[Prototype]], or null. The receiver arrives as args[0].
fn protoAccessorGet(args: []Value, env: *builtinsTypes.Environment) builtinsTypes.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .null = {} } };
    const receiver = args[0];
    const proto: ?*ObjectValue = switch (receiver) {
        .js_object => |obj| obj.prototype,
        .array => |arr| if (arr.prototype_set) arr.prototype else env.arrayPrototype(),
        .function => |f| env.getFunctionObjectPrototype(@ptrCast(@alignCast(f))),
        .closure => |c| env.getFunctionObjectPrototype(@ptrCast(@alignCast(c.func_node))),
        .generator => |g| env.getFunctionObjectPrototype(@ptrCast(@alignCast(g.func_node))),
        else => env.objectPrototype(),
    };
    // Values whose prototype field defaults to null (plain literals link
    // to Object.prototype at creation) report that link; only an explicit
    // null link reports null.
    return .{ .value = if (proto) |p| .{ .js_object = p } else .{ .null = {} } };
}

/// `Object.prototype.__proto__` setter (Annex B): silently ignores
/// non-object receivers and non-object values; throws only on cycles.
fn protoAccessorSet(args: []Value, env: *builtinsTypes.Environment) builtinsTypes.BuiltinResult {
    const fail: builtinsTypes.BuiltinResult = .{ .value = .{ .void = {} } };
    if (args.len < 2) return fail;
    const receiver = args[0];
    const proto: ?*ObjectValue = switch (args[1]) {
        .null => null,
        .js_object => |p| p,
        else => return fail,
    };
    switch (receiver) {
        .js_object => |target| {
            if (!target.extensible) return fail;
            var cursor = proto;
            while (cursor) |p| {
                if (p == target) {
                    const throwError = @import("../error.zig").throwError;
                    _ = throwError(env, "TypeError", .{ .string = "Cyclic __proto__ value" });
                    return fail;
                }
                cursor = p.prototype;
            }
            target.prototype = proto;
            return fail;
        },
        .array => |target| {
            target.prototype = proto;
            target.prototype_set = true;
            return fail;
        },
        .function => |f| {
            env.setFunctionObjectPrototype(@ptrCast(@alignCast(f)), proto) catch return fail;
            return fail;
        },
        .closure => |c| {
            env.setFunctionObjectPrototype(@ptrCast(@alignCast(c.func_node)), proto) catch return fail;
            return fail;
        },
        .generator => |g| {
            env.setFunctionObjectPrototype(@ptrCast(@alignCast(g.func_node)), proto) catch return fail;
            return fail;
        },
        else => return fail,
    }
}

pub const OBJECT_PROTO_ACCESSORS = builtinsTypes.BuiltinObjectImpl{
    .name = "ObjectProtoAccessors",
    .methods = &.{
        .{ .name = "get __proto__", .func = protoAccessorGet },
        .{ .name = "set __proto__", .func = protoAccessorSet },
    },
};
