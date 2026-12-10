const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");

/// Bound function info extraída de un `js_object` con `@@type="Function"`.
/// Se usa tanto para `Function.prototype.bind` como para la invocación
/// del wrapper resultante.
pub const BoundFunctionInfo = struct {
    target: Types.Value,
    bound_this: Types.Value,
    bound_args: []const Types.Value,
};

fn callableNode(value: Types.Value) ?*Ast.Node {
    return switch (value) {
        .function => |f| @ptrCast(@alignCast(f)),
        .closure => |c| @ptrCast(@alignCast(c.func_node)),
        .generator => |g| @ptrCast(@alignCast(g.func_node)),
        else => null,
    };
}

/// Effective `name` of a callable value, including inferred names stored in
/// the function property bag (e.g. `const g = () => {}; g.name === "g"`).
fn functionName(env: *Types.Environment, value: Types.Value) []const u8 {
    if (callableNode(value)) |node| {
        const declared: []const u8 = switch (node.*) {
            .FunctionDeclaration => |f| f.name,
            .GeneratorDeclaration => |f| f.name,
            else => "",
        };
        if (declared.len > 0) return declared;
        if (env.getFunctionProperty(node, "name")) |n| {
            if (n == .string) return n.string;
        }
        return "";
    }
    if (value == .js_object) {
        if (value.js_object.properties.get("name")) |n| {
            if (n == .string) return n.string;
        }
        if (extractBoundFunction(value.js_object)) |info| return functionName(env, info.target);
        return "";
    }
    if (value == .object) {
        const impl: *const Types.BuiltinObjectImpl = @ptrCast(@alignCast(value.object));
        return impl.name;
    }
    return "";
}

fn nodeLength(env: *Types.Environment, node: *Ast.Node) i64 {
    const params: []const []const u8 = switch (node.*) {
        .FunctionDeclaration => |f| f.parameters,
        .ArrowFunction => |f| f.parameters,
        .GeneratorDeclaration => |f| f.parameters,
        else => return 0,
    };
    const defaults: []const ?*Ast.Node = switch (node.*) {
        .FunctionDeclaration => |f| f.param_defaults,
        .ArrowFunction => |f| f.param_defaults,
        .GeneratorDeclaration => |f| f.param_defaults,
        else => return 0,
    };
    _ = env;
    var count: usize = 0;
    while (count < params.len) : (count += 1) {
        if (count < defaults.len and defaults[count] != null) break;
    }
    return @intCast(count);
}

fn functionLength(env: *Types.Environment, value: Types.Value) i64 {
    if (callableNode(value)) |node| {
        if (env.getFunctionProperty(node, "length")) |len| {
            switch (len) {
                .integer => |i| return i,
                .float => |f| return @intFromFloat(f),
                else => {},
            }
        }
        return nodeLength(env, node);
    }
    if (value == .js_object) {
        if (value.js_object.properties.get("length")) |len| {
            switch (len) {
                .integer => |i| return i,
                .float => |f| return @intFromFloat(f),
                else => {},
            }
        }
        if (extractBoundFunction(value.js_object)) |info| return functionLength(env, info.target);
        return 0;
    }
    return 0;
}

/// Crea un `js_object` wrapper que representa una función ligada
/// (resultado de `fn.bind(thisArg, ...boundArgs)`).
///
/// El wrapper tiene:
///   - `@@type`       = `"Function"`
///   - `@@target`     = la función original (puede ser `.function` o
///                      otro wrapper ligado, permitiendo `bind().bind()`)
///   - `@@bound_this` = el `this` fijado
///   - `@@bound_args` = array con los argumentos pre-fijados
pub fn makeBoundFunction(
    env: *Types.Environment,
    target: Types.Value,
    bound_this: Types.Value,
    bound_args: []const Types.Value,
) *Types.ObjectValue {
    const obj = Types.ObjectValue.init(env.allocator) catch {
        @panic("OOM in makeBoundFunction");
    };
    errdefer obj.deinit();

    const tag = env.allocator.dupe(u8, "Function") catch {
        @panic("OOM in makeBoundFunction");
    };
    errdefer env.allocator.free(tag);
    env.owned_strings.append(env.allocator, tag) catch {};

    obj.prototype = env.getBuiltinPrototype("Function");
    obj.properties.put("@@type", .{ .string = tag }) catch {};
    obj.properties.put("@@callable", .{ .boolean = true }) catch {};
    obj.properties.put("@@target", target) catch {};
    obj.properties.put("@@bound_this", bound_this) catch {};

    const target_name = functionName(env, target);
    const bound_name: []const u8 = blk: {
        const allocated = std.fmt.allocPrint(env.allocator, "bound {s}", .{target_name}) catch break :blk target_name;
        env.owned_strings.append(env.allocator, allocated) catch {};
        break :blk allocated;
    };
    obj.properties.put("name", .{ .string = bound_name }) catch {};
    const target_len = functionLength(env, target);
    const bound_len = if (target_len > @as(i64, @intCast(bound_args.len)))
        target_len - @as(i64, @intCast(bound_args.len))
    else
        0;
    obj.properties.put("length", .{ .integer = bound_len }) catch {};

    const arr = Ast.ArrayObject.init(env.allocator) catch {
        @panic("OOM in makeBoundFunction");
    };
    errdefer arr.deinit();
    env.arrays.append(env.allocator, arr) catch {};
    for (bound_args) |a| {
        arr.elements.append(env.allocator, a) catch {};
    }
    obj.properties.put("@@bound_args", .{ .array = arr }) catch {};

    env.objects.append(env.allocator, obj) catch {};
    return obj;
}

/// True si el objeto es un wrapper de función ligada.
pub fn isBoundFunction(obj: *const Types.ObjectValue) bool {
    const tag = obj.properties.get("@@type") orelse return false;
    if (tag != .string) return false;
    return std.mem.eql(u8, tag.string, "Function");
}

/// Extrae la información de un wrapper de función ligada. Retorna null
/// si el objeto no es un wrapper válido.
pub fn extractBoundFunction(obj: *const Types.ObjectValue) ?BoundFunctionInfo {
    if (!isBoundFunction(obj)) return null;
    const target = obj.properties.get("@@target") orelse return null;
    const maybe_this = obj.properties.get("@@bound_this");
    const bound_this: Types.Value = if (maybe_this) |v| v else .{ .void = {} };
    const bound_args_val = obj.properties.get("@@bound_args") orelse return null;
    if (bound_args_val != .array) return null;
    return .{
        .target = target,
        .bound_this = bound_this,
        .bound_args = bound_args_val.array.elements.items,
    };
}

const testing = std.testing;

test "makeBoundFunction + extractBoundFunction round trip" {
    var env = try @import("../../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    var fn_node: Ast.Node = .{ .FunctionDeclaration = .{
        .name = "",
        .parameters = &.{},
        .body = undefined,
    } };
    const target: Types.Value = .{ .function = @ptrCast(&fn_node) };
    const bound_this_obj = try Types.ObjectValue.init(testing.allocator);
    try env.objects.append(testing.allocator, bound_this_obj);
    const bound_this: Types.Value = .{ .js_object = bound_this_obj };
    const bound_args = [_]Types.Value{ .{ .integer = 1 }, .{ .integer = 2 } };

    const obj = makeBoundFunction(&env, target, bound_this, &bound_args);

    try testing.expect(isBoundFunction(obj));

    const info = extractBoundFunction(obj).?;
    try testing.expect(info.target == .function);
    try testing.expect(info.bound_this.js_object == bound_this.js_object);
    try testing.expectEqual(@as(usize, 2), info.bound_args.len);
    try testing.expectEqual(@as(i64, 1), info.bound_args[0].integer);
    try testing.expectEqual(@as(i64, 2), info.bound_args[1].integer);
}

test "extractBoundFunction returns null for non-function js_object" {
    var env = try @import("../../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const obj = try Types.ObjectValue.init(testing.allocator);
    env.objects.append(testing.allocator, obj) catch {};

    try testing.expect(extractBoundFunction(obj) == null);
    try testing.expect(!isBoundFunction(obj));
}

test "extractBoundFunction rejects other @@type" {
    var env = try @import("../../evaluator.zig").Environment.init(testing.allocator, null);
    defer env.deinit();

    const obj = try Types.ObjectValue.init(testing.allocator);
    env.objects.append(testing.allocator, obj) catch {};

    const tag = try testing.allocator.dupe(u8, "Set");
    env.owned_strings.append(testing.allocator, tag) catch {};
    try obj.properties.put("@@type", .{ .string = tag });

    try testing.expect(extractBoundFunction(obj) == null);
    try testing.expect(!isBoundFunction(obj));
}
