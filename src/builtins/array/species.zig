const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");

fn constructorOf(proto: *Ast.ObjectValue) ?Types.Value {
    var cur: ?*Ast.ObjectValue = proto;
    while (cur) |o| {
        if (o.properties.get("constructor")) |v| return v;
        cur = o.prototype;
    }
    return null;
}

/// `SpeciesConstructor(source, Array)` reduced to the prototype used for the
/// result array. Returns null when the default (`Array.prototype`) applies.
pub fn speciesPrototype(env: *Types.Environment, source: *Ast.ArrayObject) ?*Ast.ObjectValue {
    _ = env;
    if (!source.prototype_set) return null;
    const proto = source.prototype orelse return null;
    const ctor = constructorOf(proto) orelse return null;
    if (ctor != .js_object) return null;

    var cur: ?*Ast.ObjectValue = ctor.js_object;
    while (cur) |o| {
        if (o.properties.get("@@species")) |species| {
            if (species == .js_object) {
                if (species.js_object.properties.get("prototype")) |p| {
                    if (p == .js_object) return p.js_object;
                }
            }
            break;
        }
        cur = o.prototype;
    }
    if (ctor.js_object.properties.get("prototype")) |p| {
        if (p == .js_object) return p.js_object;
    }
    return null;
}

/// Install the species-derived prototype on a freshly created result array.
pub fn apply(env: *Types.Environment, source: *Ast.ArrayObject, result: *Ast.ArrayObject) void {
    if (speciesPrototype(env, source)) |proto| {
        result.prototype = proto;
        result.prototype_set = true;
    }
}
