// Object.prototype — the singleton prototype shared by all plain object literals.
// Owns stub dispatcher js_objects for: toString, valueOf, hasOwnProperty.
// Each stub is keyed by `@@native = "ObjectProtoMethod"` + `@@name = "<method>"`.
// vm.zig method_call recognizes this marker and dispatches to the right
// native implementation (passing `this` as the receiver).
const std = @import("std");
const runtime = @import("../../types/runtime.zig");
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
        const stub = try makeStub(allocator, "toString");
        try objects_list.append(allocator, stub);
        try proto.properties.put("toString", .{ .js_object = stub });
    }
    // valueOf(): returns the receiver (`this`).
    {
        const stub = try makeStub(allocator, "valueOf");
        try objects_list.append(allocator, stub);
        try proto.properties.put("valueOf", .{ .js_object = stub });
    }
    // hasOwnProperty(name): returns true if `name` is a direct property.
    {
        const stub = try makeStub(allocator, "hasOwnProperty");
        try objects_list.append(allocator, stub);
        try proto.properties.put("hasOwnProperty", .{ .js_object = stub });
    }
    // propertyIsEnumerable(name): true for own enumerable properties.
    {
        const stub = try makeStub(allocator, "propertyIsEnumerable");
        try objects_list.append(allocator, stub);
        try proto.properties.put("propertyIsEnumerable", .{ .js_object = stub });
    }

    return proto;
}

fn makeStub(allocator: std.mem.Allocator, name: []const u8) !*ObjectValue {
    const stub = try ObjectValue.init(allocator);
    try stub.properties.put("@@native", .{ .string = PROTOTYPE_TAG });
    try stub.properties.put("@@name", .{ .string = name });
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
    try proto.properties.put("@@proto_name", .{ .string = name });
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
        try stub.properties.put("@@native", .{ .string = BUILTIN_METHOD_TAG });
        try stub.properties.put("@@callable", .{ .boolean = true });
        try stub.properties.put("@@builtin", .{ .string = builtin_name });
        try stub.properties.put("@@method", .{ .string = method });
        try stub.properties.put("name", .{ .string = method });
        try stub.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
        if (lengths) |ls| {
            if (mi < ls.len) {
                if (ls[mi]) |declared| {
                    try stub.properties.put("length", .{ .integer = declared });
                    try stub.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
                }
            }
        }
        try stub.properties.put("call", .{ .js_object = call_helper });
        try stub.properties.put("apply", .{ .js_object = apply_helper });
        try stub.properties.put("bind", .{ .js_object = bind_helper });
        try proto.properties.put(method, .{ .js_object = stub });
    }
}

fn makeFunctionHelper(allocator: std.mem.Allocator, kind: []const u8) !*ObjectValue {
    const helper = try ObjectValue.init(allocator);
    errdefer helper.deinit();
    try helper.properties.put("@@native", .{ .string = "FunctionHelper" });
    try helper.properties.put("@@callable", .{ .boolean = true });
    try helper.properties.put("@@helper", .{ .string = kind });
    return helper;
}

pub fn isFunctionHelper(v: Value) ?[]const u8 {
    if (v != .js_object) return null;
    const tag = v.js_object.properties.get("@@native") orelse return null;
    if (tag != .string or !std.mem.eql(u8, tag.string, "FunctionHelper")) return null;
    const kind = v.js_object.properties.get("@@helper") orelse return null;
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
    const tag = v.js_object.properties.get("@@native") orelse return null;
    if (tag != .string or !std.mem.eql(u8, tag.string, BUILTIN_METHOD_TAG)) return null;
    return v.js_object;
}

pub fn isObjectPrototypeMethodStub(v: Value) ?[]const u8 {
    if (v != .js_object) return null;
    const obj = v.js_object;
    if (obj.properties.get("@@native")) |tag_val| {
        if (tag_val == .string and std.mem.eql(u8, tag_val.string, PROTOTYPE_TAG)) {
            return obj.properties.get("@@name").?.string;
        }
    }
    return null;
}

pub const TAG = PROTOTYPE_TAG;
