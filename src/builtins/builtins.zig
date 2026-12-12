const std = @import("std");
const Types = @import("../types/types.zig");
const Ast = @import("../ast.zig");
const BUILTIN_OBJECTS = @import("./builtinObjects.zig").BUILTIN_OBJECTS;
const SetConstructor = @import("./set/set.zig").SetConstructor;
const MapConstructor = @import("./map/map.zig").MapConstructor;
const BooleanConstructor = @import("./boolean/boolean.zig").BooleanConstructor;
const DateConstructor = @import("./date/constructor.zig").DateConstructor;
const DisposableStackConstructor = @import("./disposable/constructor.zig").DisposableStackConstructor;
const AsyncDisposableStackConstructor = @import("./disposable/constructor.zig").AsyncDisposableStackConstructor;
const iteratorConstructor = @import("./iterator.zig").iteratorConstructor;
const encodeUri = @import("./uri.zig").encodeUri;
const decodeUri = @import("./uri.zig").decodeUri;
const encodeUriComponent = @import("./uri.zig").encodeUriComponent;
const decodeUriComponent = @import("./uri.zig").decodeUriComponent;
const ErrorConstructor = @import("./error.zig").ErrorConstructor;
const TypeErrorConstructor = @import("./error.zig").TypeErrorConstructor;
const RangeErrorConstructor = @import("./error.zig").RangeErrorConstructor;
const ReferenceErrorConstructor = @import("./error.zig").ReferenceErrorConstructor;
const SyntaxErrorConstructor = @import("./error.zig").SyntaxErrorConstructor;
const EvalErrorConstructor = @import("./error.zig").EvalErrorConstructor;
const URIErrorConstructor = @import("./error.zig").URIErrorConstructor;
const AggregateErrorConstructor = @import("./error.zig").AggregateErrorConstructor;
const SuppressedErrorConstructor = @import("./error.zig").SuppressedErrorConstructor;
const DestructureToArray = @import("./destructure.zig").DestructureToArray;
const DestructureOpen = @import("./destructure_runtime.zig").DestructureOpen;
const DestructureNext = @import("./destructure_runtime.zig").DestructureNext;
const DestructureRest = @import("./destructure_runtime.zig").DestructureRest;
const DestructureClose = @import("./destructure_runtime.zig").DestructureClose;
const DestructureToPropertyKey = @import("./destructure_runtime.zig").DestructureToPropertyKey;
const FinalizationRegistryConstructor = @import("./finalization-registry.zig").FinalizationRegistryConstructor;
const WeakRefConstructor = @import("./weakref.zig").WeakRefConstructor;
const WeakMapConstructor = @import("./weak/weakmap.zig").WeakMapConstructor;
const WeakSetConstructor = @import("./weak/weakset.zig").WeakSetConstructor;
const NumberConstructorFn = @import("./number/number.zig").NumberConstructor;
const StringConstructorFn = @import("./string/string.zig").StringConstructor;
const isFiniteFn = @import("./isfinite-isnan.zig").isFinite;
const isNaNFn = @import("./isfinite-isnan.zig").isNaN;
const parseIntFn = @import("./parseint-parsefloat.zig").parseInt;
const parseFloatFn = @import("./parseint-parsefloat.zig").parseFloat;
const BigIntConstructorFn = @import("./bigint/bigint.zig").BigIntConstructor;
const IntlConstructorFn = @import("./intl/intl.zig").IntlConstructor;
const webUrl = @import("./web_url.zig");
const webText = @import("./web_text.zig");
const webAbort = @import("./web_abort.zig");
const webBlob = @import("./web_blob.zig");
const webFetch = @import("./web_fetch.zig");
const RegExpConstructorFn = @import("./regex/regexp_constructor.zig").RegExpConstructor;
const ProxyConstructorFn = @import("./proxy.zig").ProxyConstructor;
const typed = @import("./typedarray.zig");
const structuredCloneFn = @import("./structuredClone.zig").StructuredClone;
const FunctionConstructorFn = @import("./function.zig").FunctionConstructor;
const ObjectConstructorFn = @import("./object/constructor.zig").ObjectConstructor;
const eventLoop = @import("../event_loop.zig");
const platform = @import("../platform.zig");
const eventEmitter = @import("./events.zig");
const webSocket = @import("./web_socket.zig");

fn arrayConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0) {
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.arrays.append(env.allocator, arr) catch {};
        return .{ .value = .{ .array = arr } };
    }

    if (args.len == 1) {
        // ES: Array(n) with a numeric argument creates a length-n array of
        // holes; non-integer or out-of-range lengths throw RangeError.
        const is_num = args[0] == .integer or args[0] == .float;
        if (!is_num) {
            const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
            env.arrays.append(env.allocator, arr) catch {};
            arr.elements.append(env.allocator, args[0]) catch {};
            return .{ .value = .{ .array = arr } };
        }
        const f: f64 = switch (args[0]) {
            .integer => |i| @floatFromInt(i),
            .float => |x| x,
            else => unreachable,
        };
        const valid = !std.math.isNan(f) and f >= 0 and f == @trunc(f) and f <= 4294967295.0;
        if (!valid) {
            const throwError = @import("./error.zig").throwError;
            _ = throwError(env, "RangeError", .{ .string = "Invalid array length" });
            return .{ .value = .{ .void = {} } };
        }
        const len: usize = @intFromFloat(f);
        const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
        env.arrays.append(env.allocator, arr) catch {};
        arr.elements.ensureTotalCapacity(env.allocator, len) catch {};
        var i: usize = 0;
        while (i < len) : (i += 1) {
            arr.elements.appendAssumeCapacity(.{ .hole = {} });
        }
        return .{ .value = .{ .array = arr } };
    }

    const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch {};
    for (args) |arg| {
        arr.elements.append(env.allocator, arg) catch {};
    }
    return .{ .value = .{ .array = arr } };
}

const BUILTIN_FUNCTIONS = [_]struct { name: []const u8, func: Types.BuiltinFn }{
    .{ .name = "Object", .func = ObjectConstructorFn },
    .{ .name = "Function", .func = FunctionConstructorFn },
    .{ .name = "Array", .func = arrayConstructor },
    .{ .name = "Iterator", .func = iteratorConstructor },
    .{ .name = "Set", .func = SetConstructor },
    .{ .name = "Map", .func = MapConstructor },
    .{ .name = "Boolean", .func = BooleanConstructor },
    .{ .name = "Date", .func = DateConstructor },
    .{ .name = "DisposableStack", .func = DisposableStackConstructor },
    .{ .name = "AsyncDisposableStack", .func = AsyncDisposableStackConstructor },
    .{ .name = "encodeURI", .func = encodeUri },
    .{ .name = "decodeURI", .func = decodeUri },
    .{ .name = "encodeURIComponent", .func = encodeUriComponent },
    .{ .name = "decodeURIComponent", .func = decodeUriComponent },
    .{ .name = "Error", .func = ErrorConstructor },
    .{ .name = "TypeError", .func = TypeErrorConstructor },
    .{ .name = "RangeError", .func = RangeErrorConstructor },
    .{ .name = "ReferenceError", .func = ReferenceErrorConstructor },
    .{ .name = "SyntaxError", .func = SyntaxErrorConstructor },
    .{ .name = "EvalError", .func = EvalErrorConstructor },
    .{ .name = "URIError", .func = URIErrorConstructor },
    .{ .name = "AggregateError", .func = AggregateErrorConstructor },
    .{ .name = "SuppressedError", .func = SuppressedErrorConstructor },
    .{ .name = "FinalizationRegistry", .func = FinalizationRegistryConstructor },
    .{ .name = "WeakRef", .func = WeakRefConstructor },
    .{ .name = "WeakMap", .func = WeakMapConstructor },
    .{ .name = "WeakSet", .func = WeakSetConstructor },
    .{ .name = "Number", .func = NumberConstructorFn },
    .{ .name = "String", .func = StringConstructorFn },
    .{ .name = "isFinite", .func = isFiniteFn },
    .{ .name = "isNaN", .func = isNaNFn },
    .{ .name = "parseInt", .func = parseIntFn },
    .{ .name = "parseFloat", .func = parseFloatFn },
    .{ .name = "BigInt", .func = BigIntConstructorFn },
    .{ .name = "Intl", .func = IntlConstructorFn },
    .{ .name = "URL", .func = webUrl.URLConstructor },
    .{ .name = "URLSearchParams", .func = webUrl.URLSearchParamsConstructor },
    .{ .name = "TextEncoder", .func = webText.TextEncoderConstructor },
    .{ .name = "TextDecoder", .func = webText.TextDecoderConstructor },
    .{ .name = "btoa", .func = webText.Btoa },
    .{ .name = "atob", .func = webText.Atob },
    .{ .name = "AbortController", .func = webAbort.AbortControllerConstructor },
    .{ .name = "AbortSignal", .func = webAbort.AbortSignalConstructor },
    .{ .name = "Blob", .func = webBlob.BlobConstructor },
    .{ .name = "File", .func = webBlob.FileConstructor },
    .{ .name = "FormData", .func = webBlob.FormDataConstructor },
    .{ .name = "Headers", .func = webFetch.HeadersConstructor },
    .{ .name = "Request", .func = webFetch.RequestConstructor },
    .{ .name = "Response", .func = webFetch.ResponseConstructor },
    .{ .name = "fetch", .func = webFetch.Fetch },
    .{ .name = "RegExp", .func = RegExpConstructorFn },
    .{ .name = "Proxy", .func = ProxyConstructorFn },
    .{ .name = "structuredClone", .func = structuredCloneFn },
    .{ .name = "setTimeout", .func = eventLoop.SetTimeout },
    .{ .name = "setInterval", .func = eventLoop.SetInterval },
    .{ .name = "setImmediate", .func = eventLoop.SetImmediate },
    .{ .name = "clearTimeout", .func = eventLoop.ClearTimeout },
    .{ .name = "clearInterval", .func = eventLoop.ClearInterval },
    .{ .name = "clearImmediate", .func = eventLoop.ClearImmediate },
    .{ .name = "queueMicrotask", .func = eventLoop.QueueMicrotask },
    .{ .name = "process.nextTick", .func = eventLoop.ProcessNextTick },
    .{ .name = "process.exit", .func = eventLoop.ProcessExit },
    .{ .name = "process.cwd", .func = eventLoop.ProcessCwd },
    .{ .name = "process.stdout.write", .func = platform.StdoutWrite },
    .{ .name = "process.stderr.write", .func = platform.StderrWrite },
    .{ .name = "Buffer", .func = platform.BufferConstructor },
    .{ .name = "EventEmitter", .func = eventEmitter.EventEmitterConstructor },
    .{ .name = "WebSocket", .func = webSocket.WebSocketConstructor },
    .{ .name = "Buffer.from", .func = platform.BufferFrom },
    .{ .name = "Buffer.alloc", .func = platform.BufferAlloc },
    .{ .name = "Buffer.allocUnsafe", .func = platform.BufferAllocUnsafe },
    .{ .name = "Buffer.concat", .func = platform.BufferConcat },
    .{ .name = "Buffer.byteLength", .func = platform.BufferByteLength },
    .{ .name = "Buffer.isBuffer", .func = platform.BufferIsBuffer },
    .{ .name = "Buffer.compare", .func = platform.BufferCompareStatic },
    .{ .name = "ArrayBuffer", .func = typed.ArrayBufferConstructor },
    .{ .name = "SharedArrayBuffer", .func = typed.SharedArrayBufferConstructor },
    .{ .name = "DataView", .func = typed.DataViewConstructor },
    .{ .name = "Int8Array", .func = typed.Int8ArrayConstructor },
    .{ .name = "Uint8Array", .func = typed.Uint8ArrayConstructor },
    .{ .name = "Uint8ClampedArray", .func = typed.Uint8ClampedArrayConstructor },
    .{ .name = "Int16Array", .func = typed.Int16ArrayConstructor },
    .{ .name = "Uint16Array", .func = typed.Uint16ArrayConstructor },
    .{ .name = "Int32Array", .func = typed.Int32ArrayConstructor },
    .{ .name = "Uint32Array", .func = typed.Uint32ArrayConstructor },
    .{ .name = "Float32Array", .func = typed.Float32ArrayConstructor },
    .{ .name = "Float64Array", .func = typed.Float64ArrayConstructor },
    .{ .name = "Float16Array", .func = typed.Float16ArrayConstructor },
    .{ .name = "BigInt64Array", .func = typed.BigInt64ArrayConstructor },
    .{ .name = "BigUint64Array", .func = typed.BigUint64ArrayConstructor },
    .{ .name = "@@destructureToArray", .func = DestructureToArray },
    .{ .name = "@@destructureOpen", .func = DestructureOpen },
    .{ .name = "@@destructureNext", .func = DestructureNext },
    .{ .name = "@@destructureRest", .func = DestructureRest },
    .{ .name = "@@destructureClose", .func = DestructureClose },
    .{ .name = "@@toPropertyKey", .func = DestructureToPropertyKey },
};

pub fn initBuiltins(allocator: std.mem.Allocator) !std.StringHashMap(Types.BuiltinFn) {
    var funcs = std.StringHashMap(Types.BuiltinFn).init(allocator);
    comptime var i = 0;
    inline while (i < BUILTIN_FUNCTIONS.len) : (i += 1) {
        try funcs.put(BUILTIN_FUNCTIONS[i].name, BUILTIN_FUNCTIONS[i].func);
    }
    return funcs;
}

pub fn initBuiltinObjects(allocator: std.mem.Allocator) !std.StringHashMap(*const Types.BuiltinObjectImpl) {
    var objects = std.StringHashMap(*const Types.BuiltinObjectImpl).init(allocator);
    comptime var i = 0;
    inline while (i < BUILTIN_OBJECTS.len) : (i += 1) {
        try objects.put(BUILTIN_OBJECTS[i].name, BUILTIN_OBJECTS[i]);
    }
    return objects;
}
