const std = @import("std");
const Types = @import("../../types/types.zig");

fn toNumber(v: Types.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) 1 else 0,
        .null => 0,
        .string => |s| std.fmt.parseFloat(f64, std.mem.trim(u8, s, " \t\n\r\u{00a0}")) catch std.math.nan(f64),
        else => std.math.nan(f64),
    };
}

/// `Math.f16round(x)` — round to the nearest binary16 value (ES2025).
pub fn F16round(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    if (args.len == 0) return .{ .value = .{ .float = std.math.nan(f64) } };
    const x = toNumber(args[0]);
    const f: f16 = @floatCast(x);
    return .{ .value = .{ .float = @as(f64, f) } };
}
