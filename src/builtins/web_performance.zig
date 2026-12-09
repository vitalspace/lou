const std = @import("std");
const Types = @import("../types/types.zig");

fn nowNs(env: *Types.Environment) i128 {
    const io = env.io orelse return 0;
    return std.Io.Timestamp.now(io, .awake).toNanoseconds();
}

fn originNs(env: *Types.Environment) i128 {
    const root = env.root();
    if (root.performance_origin_ns == 0) root.performance_origin_ns = nowNs(env);
    return root.performance_origin_ns;
}

/// `performance.now()`: milliseconds (with fraction) since the first call.
pub fn Now(_: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const origin = originNs(env);
    const elapsed = nowNs(env) - origin;
    return .{ .value = .{ .float = @as(f64, @floatFromInt(elapsed)) / 1_000_000.0 } };
}

const PERFORMANCE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "now", .func = Now },
};

pub const PERFORMANCE_OBJECT = Types.BuiltinObjectImpl{
    .name = "performance",
    .methods = &PERFORMANCE_METHODS,
};
