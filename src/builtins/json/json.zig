const std = @import("std");
const Types = @import("../../types/types.zig");
const Stringify = @import("stringify.zig").Stringify;
const Parse = @import("parse.zig").Parse;
const throwError = @import("../error.zig").throwError;
const coercion = @import("../../coercion.zig");

/// `JSON.rawJSON(text)` — wraps a JSON text in a RawJSON object whose own
/// enumerable `rawJSON` property holds the text. The text is coerced with
/// ToString and must be valid JSON with no surrounding whitespace;
/// matching Node/V8, top-level objects and arrays are rejected.
pub fn RawJSON(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const fail: Types.BuiltinResult = .{ .value = .{ .void = {} } };
    const arg: Types.Value = if (args.len > 0) args[0] else .{ .void = {} };
    const text_owned: []const u8 = blk: {
        if (arg == .string) break :blk arg.string;
        const s = coercion.toStringValue(env.allocator, arg) orelse break :blk "undefined";
        env.owned_strings.append(env.allocator, s) catch {};
        break :blk s;
    };
    const syntaxFail = struct {
        fn f(env2: *Types.Environment, text: []const u8, token: ?u8) void {
            const msg = if (token) |t| std.fmt.allocPrint(env2.allocator, "Unexpected token '{c}', \"{s}\" is not valid JSON", .{ t, text }) catch {
                _ = throwError(env2, "SyntaxError", .{ .string = "not valid JSON" });
                return;
            } else std.fmt.allocPrint(env2.allocator, "\"{s}\" is not valid JSON", .{text}) catch {
                _ = throwError(env2, "SyntaxError", .{ .string = "not valid JSON" });
                return;
            };
            env2.owned_strings.append(env2.allocator, msg) catch {};
            _ = throwError(env2, "SyntaxError", .{ .string = msg });
        }
    }.f;
    if (text_owned.len == 0) {
        syntaxFail(env, text_owned, null);
        return fail;
    }
    if (text_owned[0] == ' ' or text_owned[0] == '\t' or text_owned[0] == '\n' or text_owned[0] == '\r') {
        syntaxFail(env, text_owned, text_owned[0]);
        return fail;
    }
    if (text_owned[text_owned.len - 1] == ' ' or text_owned[text_owned.len - 1] == '\t' or text_owned[text_owned.len - 1] == '\n' or text_owned[text_owned.len - 1] == '\r') {
        syntaxFail(env, text_owned, text_owned[text_owned.len - 1]);
        return fail;
    }
    // Validate with the JSON parser, then reject top-level aggregates
    // the way Node/V8 does.
    const parsed = Parse(&[_]Types.Value{.{ .string = text_owned }}, env);
    if (env.throw_hit) return fail;
    if (parsed == .value) {
        switch (parsed.value) {
            .array => {
                syntaxFail(env, text_owned, '[');
                return fail;
            },
            .js_object => {
                syntaxFail(env, text_owned, '{');
                return fail;
            },
            else => {},
        }
    }
    const obj = Types.ObjectValue.init(env.allocator) catch return fail;
    errdefer obj.deinit();
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return fail;
    };
    obj.slotSet("@@rawJSON", .{ .string = text_owned }) catch {};
    obj.properties.put("rawJSON", .{ .string = text_owned }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

/// `JSON.isRawJSON(value)` — brand check for RawJSON objects.
pub fn IsRawJSON(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .boolean = false } };
    const slot = args[0].js_object.slotGet("@@rawJSON") orelse return .{ .value = .{ .boolean = false } };
    return .{ .value = .{ .boolean = slot == .string } };
}

const JSON_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "stringify", .func = Stringify },
    .{ .name = "parse", .func = Parse },
    .{ .name = "rawJSON", .func = RawJSON },
    .{ .name = "isRawJSON", .func = IsRawJSON },
};

pub const JSON_OBJECT = Types.BuiltinObjectImpl{
    .name = "JSON",
    .methods = &JSON_METHODS,
    .properties = &.{.{ .name = "@@toStringTag", .value = .{ .string = "JSON" } }},
};
