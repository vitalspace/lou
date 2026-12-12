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
    source.appendSlice(env.allocator, "\n) {\n") catch return .{ .value = .{ .void = {} } };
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
        if (stmt.* == .FunctionDeclaration) {
            // Created functions capture the global environment, not the
            // caller's scope or strictness.
            const closure = ast.ClosureValue.init(env.allocator, @ptrCast(@as(*anyopaque, stmt)), @ptrCast(root)) catch return .{ .value = .{ .void = {} } };
            return .{ .value = .{ .closure = closure } };
        }
    }
    _ = throwError(env, "SyntaxError", .{ .string = "Invalid function body" });
    return .{ .value = .{ .void = {} } };
}

const SourceSpan = struct {
    source: []const u8,
    start: usize,
    end: usize,
};

fn callableNode(value: Types.Value) ?*ast.Node {
    return switch (value) {
        .function => |f| @ptrCast(@alignCast(f)),
        .closure => |c| @ptrCast(@alignCast(c.func_node)),
        .generator => |g| @ptrCast(@alignCast(g.func_node)),
        else => null,
    };
}

fn nodeSpan(node: *ast.Node) ?SourceSpan {
    return switch (node.*) {
        .FunctionDeclaration => |f| if (f.source) |s| .{ .source = s, .start = f.source_start, .end = f.source_end } else null,
        .GeneratorDeclaration => |g| if (g.source) |s| .{ .source = s, .start = g.source_start, .end = g.source_end } else null,
        .ArrowFunction => |a| if (a.source) |s| .{ .source = s, .start = a.source_start, .end = a.source_end } else null,
        .ClassDeclaration => |c| if (c.source) |s| .{ .source = s, .start = c.source_start, .end = c.source_end } else null,
        .ClassExpression => |c| if (c.source) |s| .{ .source = s, .start = c.source_start, .end = c.source_end } else null,
        else => null,
    };
}

fn spanResult(env: *Types.Environment, span: SourceSpan) Types.BuiltinResult {
    if (span.start >= span.end or span.end > span.source.len) {
        return .{ .value = .{ .string = FUNCTION_SOURCE } };
    }
    const text = env.allocator.dupe(u8, span.source[span.start..span.end]) catch {
        return .{ .value = .{ .string = FUNCTION_SOURCE } };
    };
    env.owned_strings.append(env.allocator, text) catch {};
    return .{ .value = .{ .string = text } };
}

fn nativeResult(env: *Types.Environment, name: []const u8) Types.BuiltinResult {
    if (name.len == 0) return .{ .value = .{ .string = FUNCTION_SOURCE } };
    const text = std.fmt.allocPrint(env.allocator, "function {s}() {{ [native code] }}", .{name}) catch {
        return .{ .value = .{ .string = FUNCTION_SOURCE } };
    };
    env.owned_strings.append(env.allocator, text) catch {};
    return .{ .value = .{ .string = text } };
}

fn callableObject(obj: *ast.ObjectValue) bool {
    if (obj.slotGet("@@callable") != null) return true;
    if (obj.slotGet("@@class_node") != null) return true;
    if (obj.slotGet("@@target") != null) return true;
    if (obj.slotGet("@@method") != null) return true;
    if (obj.slotGet("@@helper") != null) return true;
    if (obj.slotGet("@@proxy_target")) |target| {
        return switch (target) {
            .js_object => |o| callableObject(o),
            .function, .closure, .generator, .object => true,
            else => false,
        };
    }
    if (obj.slotGet("@@native")) |native| {
        if (native == .string and std.mem.eql(u8, native.string, "ObjectProtoMethod")) return true;
    }
    return false;
}

/// `Function.prototype.toString` over `args[0]` (the receiver).
pub fn toStringValue(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) return .{ .value = .{ .string = FUNCTION_SOURCE } };
    const receiver = args[0];

    if (receiver == .js_object) {
        const obj = receiver.js_object;
        if (obj.slotGet("@@target") != null) return .{ .value = .{ .string = FUNCTION_SOURCE } };
        if (obj.slotGet("@@class_node")) |class_node| {
            if (class_node == .function) {
                if (nodeSpan(@ptrCast(@alignCast(class_node.function)))) |span| return spanResult(env, span);
            }
        }
        if (obj.slotGet("@@method")) |method| {
            if (method == .string) return nativeResult(env, method.string);
        }
        if (!callableObject(obj)) {
            _ = throwError(env, "TypeError", .{ .string = "Function.prototype.toString requires that 'this' be a Function" });
            return .{ .value = .{ .void = {} } };
        }
        return .{ .value = .{ .string = FUNCTION_SOURCE } };
    }

    const node = callableNode(receiver) orelse {
        _ = throwError(env, "TypeError", .{ .string = "Function.prototype.toString requires that 'this' be a Function" });
        return .{ .value = .{ .void = {} } };
    };
    if (nodeSpan(node)) |span| return spanResult(env, span);
    return .{ .value = .{ .string = FUNCTION_SOURCE } };
}

pub fn ToString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return toStringValue(args, env);
}

const FUNCTION_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "toString", .func = ToString },
};

pub const FUNCTION_OBJECT = Types.BuiltinObjectImpl{
    .name = "Function",
    .methods = &FUNCTION_METHODS,
};
