const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const Environment = @import("../../evaluator.zig").Environment;
const typedArrayMod = @import("../typedarray.zig");

pub fn Keys(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) {
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.arrays.append(env.allocator, arr) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
        return .{ .value = .{ .array = arr } };
    }

    const obj = args[0];
    if (obj == .array) {
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.arrays.append(env.allocator, arr) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
        for (obj.array.elements.items, 0..) |element, i| {
            if (element == .hole) continue;
            const key = std.fmt.allocPrint(env.allocator, "{d}", .{i}) catch return .{ .value = .{ .void = {} } };
            env.owned_strings.append(env.allocator, key) catch {};
            arr.elements.append(env.allocator, .{ .string = key }) catch return .{ .value = .{ .void = {} } };
        }
        if (obj.array.extras) |extras| {
            var it = extras.properties.iterator();
            while (it.next()) |entry| {
                const key = entry.key_ptr.*;
                if (key.len >= 2 and std.mem.eql(u8, key[0..2], "@@")) continue;
                if (!extras.descriptorOf(key).enumerable) continue;
                const owned = env.allocator.dupe(u8, key) catch return .{ .value = .{ .void = {} } };
                env.owned_strings.append(env.allocator, owned) catch {};
                arr.elements.append(env.allocator, .{ .string = owned }) catch return .{ .value = .{ .void = {} } };
            }
        }
        return .{ .value = .{ .array = arr } };
    }
    if (obj == .regexp) {
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.arrays.append(env.allocator, arr) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
        // Own enumerable extras only (`lastIndex` is non-enumerable).
        if (obj.regexp.extras) |extras| {
            const ordered = extras.getOwnKeys(env.allocator, &env.arrays) catch return .{ .value = .{ .array = arr } };
            for (ordered.elements.items) |kv| {
                if (kv != .string) continue;
                if (!extras.descriptorOf(kv.string).enumerable) continue;
                const owned = env.allocator.dupe(u8, kv.string) catch continue;
                env.owned_strings.append(env.allocator, owned) catch {};
                arr.elements.append(env.allocator, .{ .string = owned }) catch {};
            }
        }
        return .{ .value = .{ .array = arr } };
    }
    if (obj != .js_object) {
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.arrays.append(env.allocator, arr) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
        return .{ .value = .{ .array = arr } };
    }

    if (typedArrayMod.isTypedArray(obj)) {
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.arrays.append(env.allocator, arr) catch {
            arr.deinit();
            return .{ .value = .{ .void = {} } };
        };
        typedArrayMod.appendForInKeys(obj, env, arr);
        return .{ .value = .{ .array = arr } };
    }

    const keys = obj.js_object.getForInKeys(env.allocator, &env.arrays) catch {
        return .{ .value = .{ .void = {} } };
    };

    return .{ .value = .{ .array = keys } };
}

const testing = std.testing;

test "Object.keys - basic object" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const obj = Ast.ObjectValue.init(allocator) catch return;
    defer obj.deinit();
    obj.properties.put("a", Types.Value{ .integer = 1 }) catch {};
    obj.properties.put("b", Types.Value{ .integer = 2 }) catch {};

    var args = [_]Types.Value{.{ .js_object = obj }};
    const result = Keys(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expectEqual(@as(usize, 2), result.value.array.elements.items.len);
}
test "Object.keys follows integer-first order" {
    const allocator = testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const obj = Ast.ObjectValue.init(allocator) catch return;
    defer obj.deinit();
    obj.properties.put("b", Types.Value{ .integer = 1 }) catch {};
    obj.properties.put("0", Types.Value{ .integer = 2 }) catch {};

    var args = [_]Types.Value{.{ .js_object = obj }};
    const result = Keys(&args, &env);

    try testing.expect(result == .value);
    try testing.expect(result.value == .array);
    try testing.expectEqual(@as(usize, 2), result.value.array.elements.items.len);
    try testing.expectEqualStrings("0", result.value.array.elements.items[0].string);
    try testing.expectEqualStrings("b", result.value.array.elements.items[1].string);
}
