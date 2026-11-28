const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const Environment = @import("../../evaluator.zig").Environment;
const Static = @import("static.zig");

pub fn Create(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    // Object.create(proto[, propertiesObject])
    if (args.len == 0) {
        _ = @import("../error.zig").throwError(env, "TypeError", .{ .string = "Object.create requires a prototype argument" });
        return .{ .value = .{ .void = {} } };
    }

    const proto: ?*Ast.ObjectValue = switch (args[0]) {
        .null => null,
        .js_object => |p| p,
        else => {
            _ = @import("../error.zig").throwError(env, "TypeError", .{ .string = "Object prototype may only be an Object or null" });
            return .{ .value = .{ .void = {} } };
        },
    };

    const obj = Ast.ObjectValue.initWithProto(env.allocator, proto) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };

    if (args.len > 1 and args[1] == .js_object) {
        if (!Static.definePropertiesFrom(env, obj, args[1].js_object)) {
            return .{ .value = .{ .void = {} } };
        }
    }

    return .{ .value = .{ .js_object = obj } };
}

const testing = std.testing;

test "Object.create - null prototype" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    var args = [_]Types.Value{Types.Value{ .null = {} }};
    const result = Create(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .js_object);
}