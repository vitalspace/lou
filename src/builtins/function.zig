const std = @import("std");
const Types = @import("../types/types.zig");
const ast = @import("../ast.zig");
const Lexer = @import("../lexer.zig").Lexer;
const Parser = @import("../parser.zig").Parser;
const throwError = @import("error.zig").throwError;

const FUNCTION_SOURCE = "function () { [native code] }";

/// `Function(...args)` / `new Function(...args)`. The last argument is the
/// body; preceding arguments are parameter names. The generated AST lives in
/// the root module arena, so the returned `.function` stays valid after the
/// constructor returns.
pub fn FunctionConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const caller = @as(*Types.Environment, @ptrCast(env));
    const root = caller.root();

    var source = std.ArrayList(u8).initCapacity(env.allocator, 64) catch return .{ .value = .{ .void = {} } };
    defer source.deinit(env.allocator);
    source.appendSlice(env.allocator, "function anonymous(") catch return .{ .value = .{ .void = {} } };
    if (args.len > 1) {
        for (args[0 .. args.len - 1], 0..) |arg, i| {
            if (i > 0) source.append(env.allocator, ',') catch return .{ .value = .{ .void = {} } };
            if (arg != .string) {
                _ = throwError(env, "TypeError", .{ .string = "Function parameter must be a string" });
                return .{ .value = .{ .void = {} } };
            }
            source.appendSlice(env.allocator, arg.string) catch return .{ .value = .{ .void = {} } };
        }
    }
    source.appendSlice(env.allocator, ") {\n") catch return .{ .value = .{ .void = {} } };
    if (args.len > 0) {
        const body = args[args.len - 1];
        if (body != .string) {
            _ = throwError(env, "TypeError", .{ .string = "Function body must be a string" });
            return .{ .value = .{ .void = {} } };
        }
        source.appendSlice(env.allocator, body.string) catch return .{ .value = .{ .void = {} } };
    }
    source.appendSlice(env.allocator, "\n}") catch return .{ .value = .{ .void = {} } };

    const owned = source.toOwnedSlice(env.allocator) catch return .{ .value = .{ .void = {} } };
    root.owned_strings.append(root.allocator, owned) catch {
        root.allocator.free(owned);
        return .{ .value = .{ .void = {} } };
    };

    var lexer = Lexer.initWithAllocator(owned, env.allocator);
    var parser = Parser.init(&lexer, env.allocator) catch return .{ .value = .{ .void = {} } };
    const program = parser.parseProgram() catch {
        parser.deinit();
        _ = throwError(env, "SyntaxError", .{ .string = "Invalid function body" });
        return .{ .value = .{ .void = {} } };
    };
    root.module_arenas.append(root.allocator, parser.arena) catch {
        parser.deinit();
        return .{ .value = .{ .void = {} } };
    };

    for (program) |stmt| {
        if (stmt.* == .FunctionDeclaration) return .{ .value = .{ .function = @ptrCast(stmt) } };
    }
    _ = throwError(env, "SyntaxError", .{ .string = "Invalid function body" });
    return .{ .value = .{ .void = {} } };
}

pub fn ToString(_: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    return .{ .value = .{ .string = FUNCTION_SOURCE } };
}

const FUNCTION_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "toString", .func = ToString },
};

pub const FUNCTION_OBJECT = Types.BuiltinObjectImpl{
    .name = "Function",
    .methods = &FUNCTION_METHODS,
};
