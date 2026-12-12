const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("./builtins/builtins.zig");
const builtinsTypes = @import("./types/types.zig");
const proxyMod = @import("./builtins/proxy.zig");
const errorMod = @import("./builtins/error.zig");

pub const Io = std.Io;
pub const DEBUG_OPTIMIZATION = false;

pub const DEBUG_TRACE = false;

pub const tracePrint = struct {
    pub fn call(comptime fmt: []const u8, args: anytype) void {
        if (DEBUG_TRACE) std.debug.print(fmt, args);
    }
}.call;

pub inline fn debugPrint(comptime fmt: []const u8, args: anytype) void {
    if (DEBUG_OPTIMIZATION) {
        std.debug.print(fmt, args);
    }
}

inline fn freeValue(value: ast.Value) void {
    switch (value) {
        .array => |arr| arr.deinit(),
        .closure => |cl| cl.deinit(),
        .iterator => |it| it.deinit(),
        .js_object => |obj| obj.deinit(),
        .symbol => |sym| sym.deinit(),
        .hole => {},
        else => {},
    }
}

pub const TraceFrame = struct {
    name: []const u8,
    line: u32,
};

/// A value registered by a `using` declaration on an environment's
/// disposable stack; disposed (reverse order) when the owning block exits.
/// `method` is the resolved dispose/asyncDispose callable, or null to
/// delegate to the generic cleanup helper at disposal time.
pub const DisposableEntry = struct {
    value: ast.Value,
    method: ?ast.Value = null,
    is_async: bool = false,
};

pub const EventTimer = struct {
    id: u64,
    due_ms: f64,
    /// Original delay, used by handle.refresh().
    delay_ms: f64,
    /// null for one-shot timers; interval in ms otherwise.
    interval_ms: ?f64,
    callback: ast.Value,
    args: []ast.Value,
    cancelled: bool = false,
    ref: bool = true,
    /// setImmediate: runs in the check phase after due timers.
    is_immediate: bool = false,
};

pub const ModuleStatus = enum { evaluating, evaluated };

pub const ModuleCacheEntry = struct {
    exports: std.StringHashMap(ast.Value),
    functions: std.StringHashMap(*ast.Node),
    status: ModuleStatus = .evaluating,

    pub fn deinit(self: *ModuleCacheEntry) void {
        self.exports.deinit();
        self.functions.deinit();
    }
};

pub const CjsStatus = enum { loading, loaded };

/// One CommonJS module record. The cache owns the canonical filename key and
/// the record; `module` is owned by the root object list like every other
/// runtime object.
pub const CjsRecord = struct {
    filename: []const u8,
    module: *ast.ObjectValue,
    status: CjsStatus = .loading,
};

/// Opaque native resource (currently an ICU formatter) owned by an Intl
/// instance. The root environment closes every handle during teardown.
pub const IntlHandle = struct {
    ptr: *anyopaque,
    close: *const fn (*anyopaque) void,
};

/// A pollable IO source registered on the root environment (HTTP
/// servers, WebSocket clients). The event loop polls each active
/// handle once per iteration and stays alive while any is active.
pub const PollHandle = struct {
    ptr: *anyopaque,
    poll: *const fn (*anyopaque, *Environment) void,
    is_active: *const fn (*anyopaque) bool,
    close: *const fn (*anyopaque) void,
};

pub const Environment = struct {
    /// A loop's label set (`a: b: for (...)`): the innermost label plus
    /// any stacked outer labels, borrowed from the AST (no allocation).
    pub const LabelSet = struct {
        first: []const u8,
        rest: []const []const u8 = &.{},

        pub fn contains(ls: LabelSet, label: []const u8) bool {
            if (std.mem.eql(u8, ls.first, label)) return true;
            for (ls.rest) |candidate| {
                if (std.mem.eql(u8, candidate, label)) return true;
            }
            return false;
        }
    };

    allocator: std.mem.Allocator,
    io: ?std.Io,
    values: std.StringHashMap(ast.Value),
    /// Names introduced by let/const lexical declarations in this scope.
    lexical_names: std.StringHashMap(void),
    constants: std.StringHashMap(void),
    /// Non-strict immutable bindings (a named function expression's own name).
    sloppy_constants: std.StringHashMap(void),
    functions: std.StringHashMap(*ast.Node),
    builtins: std.StringHashMap(builtinsTypes.BuiltinFn),
    builtin_objects: std.StringHashMap(*const builtinsTypes.BuiltinObjectImpl),
    /// Root-only cache of builtin function stubs by name, so repeated
    /// reads of a builtin identifier return the identical object
    /// (`parseInt === parseInt`).
    builtin_stub_cache: ?std.StringHashMap(ast.Value) = null,
    timers: std.StringHashMap(i128),
    /// Root-only: first `performance.now()` timestamp, in nanoseconds.
    performance_origin_ns: i128 = 0,
    console_counts: std.StringHashMap(u64),
    console_group_depth: u32 = 0,
    /// Root-only: user-visible call frames for `console.trace`.
    trace_frames: std.ArrayList(TraceFrame),
    /// Root-only: queued Promise reactions drained after the top-level
    /// program finishes (microtask queue approximation).
    promise_jobs: std.ArrayList(ast.Value),
    /// Root-only: timers registered by setTimeout/setInterval/setImmediate.
    event_timers: std.ArrayList(EventTimer),
    /// Root-only: monotonic id source for timer handles.
    next_timer_id: u64 = 1,
    /// Root-only: virtual event-loop clock in milliseconds.
    event_now_ms: f64 = 0,
    /// Root-only: `process.nextTick` queue, drained before microtasks.
    next_tick_jobs: std.ArrayList(ast.Value),
    /// Per-block `using` registrations, disposed in reverse at block exit.
    disposables: std.ArrayList(DisposableEntry) = .empty,
    /// Set by `process.exit(code)`; the host exits with this status.
    exit_code: ?u8 = null,
    /// Root-only: true while a timer callback is running, so timers it
    /// registers are deferred to the next timers phase.
    in_timer_callback: bool = false,
    /// Root-only: true while `await` drains timers synchronously, so
    /// nested awaits do not reenter the timer loop.
    in_await_drain: bool = false,
    /// Root-only: name of the script currently being executed.
    source_name: []const u8 = "<script>",
    current_call_line: u32 = 0,
    /// JS call depth counter (only meaningful on the root environment).
    call_depth: u32 = 0,
    /// Root-only: `NO_COLOR`/`TERM=dumb` requested plain output.
    ansi_disabled: bool = false,
    arrays: std.ArrayList(*ast.ArrayObject),
    iterators: std.ArrayList(*ast.ArrayIterator),
    objects: std.ArrayList(*ast.ObjectValue),
    symbols: std.ArrayList(*ast.SymbolValue),
    /// Root-only: `Symbol.for` registry, keyed by description.
    symbol_registry: std.StringHashMapUnmanaged(*ast.SymbolValue) = .{},
    /// Root-only: monotonic id source for runtime-created symbols.
    next_symbol_id: u64 = 12,
    bigints: std.ArrayList(*ast.BigIntValue),
    regexp_objects: std.ArrayList(*ast.RegExpValue),
    /// Root-only shared cache of compiled regex programs. Stored as an
    /// opaque pointer to keep this module independent from the regex engine.
    regexp_cache: ?*anyopaque = null,
    regexp_cache_deinit: ?*const fn (*anyopaque, std.mem.Allocator) void = null,
    generators: std.ArrayList(*ast.GeneratorObject),
    /// Root-only: registered pollable IO sources (http servers).
    poll_handles: std.ArrayList(PollHandle) = .empty,
    /// Root-only: ICU formatter handles owned by Intl instances. Closed when
    /// the root environment is torn down.
    intl_handles: std.ArrayList(IntlHandle) = .empty,
    /// Root-only: cached default IANA time zone, owned by `owned_strings`.
    default_time_zone: ?[]const u8 = null,
    owned_strings: std.ArrayList([]const u8),
    /// Root-only legacy `RegExp` static properties (last exec state).
    regexp_static_input: []const u8 = "",
    regexp_static_last_match: []const u8 = "",
    regexp_static_last_paren: []const u8 = "",
    regexp_static_left_context: []const u8 = "",
    regexp_static_right_context: []const u8 = "",
    regexp_static_captures: [9][]const u8 = .{ "", "", "", "", "", "", "", "", "" },
    /// Heap-allocated sub-environments that must outlive the current
    /// scope — primarily per-iteration envs from `for (let/const ...)`
    /// loops, whose reference may be captured by closures created in
    /// the loop body. Each entry is deinit'd + destroyed during parent
    /// env teardown so closures continue to read valid memory after
    /// the loop has returned.
    iter_envs: std.ArrayList(*Environment),
    /// Heap-allocated closure captures. When an arrow/function/generator
    /// declaration is evaluated inside a function-or-block scope, we
    /// create a fresh heap-allocated block env as the closure's lexical
    /// scope so that the captured pointer remains valid after the
    /// enclosing scope returns. Tracked here for lifetime management.
    closure_envs: std.ArrayList(*Environment),
    /// Synthetic AST nodes created during testing / JSON parse.
    /// Tracked so deinit can run freeAst on them.
    synthetic_asts: std.ArrayList(*ast.Node),
    /// Object.prototype — singleton shared by all plain object literals.
    /// Holds stub dispatchers (toString, valueOf, hasOwnProperty) that
    /// vm.zig recognizes via the `@@native = "ObjectProtoMethod"` marker.
    /// Only set on the root environment so it outlives all derived
    /// object literals whose `.prototype` field points at it.
    object_prototype: ?*ast.ObjectValue = null,
    /// Builtin constructor prototypes created lazily on first access.
    /// The ObjectValue pointers are owned by `objects`; this list only
    /// records identity so `Array.prototype` stays stable.
    builtin_prototypes: std.ArrayList(*ast.ObjectValue) = .empty,
    /// Root-only: constructor name -> its prototype object.
    builtin_prototypes_by_name: std.StringHashMapUnmanaged(*ast.ObjectValue) = .{},
    array_prototype: ?*ast.ObjectValue = null,
    function_prototype: ?*ast.ObjectValue = null,
    /// Lazily-created `.prototype` objects for user function declarations.
    /// Keyed by AST node identity so `Foo.prototype` is stable.
    function_prototypes: std.AutoHashMapUnmanaged(*ast.Node, *ast.ObjectValue) = .{},
    /// Root-only: user-installed [[Prototype]] for callable values, keyed by
    /// AST node identity. Absence means the default Function.prototype.
    function_object_prototypes: std.AutoHashMapUnmanaged(*ast.Node, ?*ast.ObjectValue) = .{},
    /// Arbitrary own properties assigned to function objects (`f.x = ...`).
    /// Functions are runtime values, not ObjectValue instances, so their
    /// property bag lives in a side table keyed by AST node identity.
    function_properties: std.AutoHashMapUnmanaged(*ast.Node, *ast.ObjectValue) = .{},
    /// The global this object (js_object wrapper for the root environment).
    /// Only set on the root environment. Property reads/writes on this object
    /// are synchronized with the root environment's values map.
    global_this: ?*ast.ObjectValue = null,
    /// Active `with (obj)` environment object, if this scope is one.
    with_object: ?*ast.ObjectValue = null,
    /// Evaluator hook used to run Proxy `has` traps during `with` lookup.
    with_has: ?*const fn (*Environment, *ast.ObjectValue, []const u8) bool = null,
    /// Evaluator [[Get]] hook for the with object (Proxy get trap /
    /// ordinary getters). Null return means a throw is pending in
    /// throw_hit; a resolved undefined is returned as .void.
    with_get: ?*const fn (*Environment, *ast.ObjectValue, []const u8) ?ast.Value = null,
    /// Evaluator [[Set]] hook for the with object. False means failure;
    /// throw_hit distinguishes a thrown error from a silent failure.
    with_set: ?*const fn (*Environment, *ast.ObjectValue, []const u8, ast.Value) bool = null,
    /// Object of the `with` binding matched by the latest get() on this
    /// env, for call-site `this` binding without re-resolving.
    last_with_obj: ?*ast.ObjectValue = null,
    /// Builtin members removed by `delete` (e.g. JSON.stringify). Global
    /// builtins are represented lazily, so remember the removal on the root.
    deleted_builtin_properties: std.StringHashMapUnmanaged(void) = .{},
    outer: ?*Environment,
    scope_kind: enum { block, function } = .function,
    /// True for the parameter environment of a function with non-simple parameters.
    is_parameter_scope: bool = false,
    return_hit: bool = false,
    break_hit: bool = false,
    break_label: ?[]const u8 = null,
    continue_hit: bool = false,
    continue_label: ?[]const u8 = null,
    pending_loop_label: ?LabelSet = null,
    /// Set on a function frame that can service a tail call.
    tail_func_node: ?*ast.Node = null,
    tail_hit: bool = false,
    tail_target: ast.Value = .{ .void = {} },
    tail_this: ast.Value = .{ .void = {} },
    tail_args: ?*std.ArrayList(ast.Value) = null,
    /// Non-zero while evaluating a construct (currently try/finally)
    /// that must run cleanup before the call can be replaced.
    tail_forbid: usize = 0,
    throw_hit: bool = false,
    throw_value: ast.Value = .{ .void = {} },
    yield_hit: bool = false,
    /// True while evaluating a class field initializer (instance or static):
    /// `eval` inside must early-error on super/new.target (PerformEval rules).
    in_field_initializer: bool = false,
    yield_value: ast.Value = .{ .void = {} },
    yield_caught_by_loop: bool = false,
    /// Suspended destructuring state for generators. Kept inline so the
    /// generator environment needs no extra allocation or teardown.
    pattern_yield_sent: [8]ast.Value = undefined,
    pattern_yield_sent_len: usize = 0,
    pattern_yield_ordinal: usize = 0,
    pattern_yield_suspended: bool = false,
    pattern_records: [16]?*ast.ObjectValue = undefined,
    pattern_record_keys: [16]?[]const u8 = undefined,
    pattern_record_count: usize = 0,
    yield_star_gen: ?*ast.GeneratorObject = null,
    yield_star_array: ?*ast.ArrayObject = null,
    yield_star_index: usize = 0,
    yield_star_iterator: ?*ast.ArrayIterator = null,
    yield_star_string: ?[]const u8 = null,
    yield_star_js_iterator: ?*ast.ObjectValue = null,
    for_yield_node: ?*const anyopaque = null,
    /// Current per-iteration scope of the for-let loop that yielded.
    for_yield_iter_env: ?*anyopaque = null,
    for_of_gen: ?*ast.GeneratorObject = null,
    for_of_array: ?*ast.ArrayObject = null,
    for_of_array_index: usize = 0,
    exports: std.StringHashMap(ast.Value),
    module_dir: ?[]const u8,
    module_path: ?[]const u8 = null,
    /// Module environments are retained for the lifetime of the root so
    /// functions exported by a module can still resolve their bindings.
    module_envs: std.ArrayList(*Environment),
    module_contents: std.ArrayList([]const u8),
    module_arenas: std.ArrayList(*std.heap.ArenaAllocator),
    module_cache: std.StringHashMap(ModuleCacheEntry),
    /// Root-only: CommonJS module registry, separate from the ESM cache.
    cjs_cache: std.StringHashMap(*CjsRecord),
    /// Root-only: the object exposed as `require.cache`.
    cjs_cache_view: ?*ast.ObjectValue = null,
    /// Root-only: memoized Node builtin namespace objects (`require("fs")`).
    node_module_cache: std.StringHashMap(ast.Value),
    /// Root-only: mutable `EventEmitter.defaultMaxListeners` value.
    event_emitter_default_max_listeners: i64 = 10,
    /// Heap-allocated ClosureValue objects created by the per-iteration
    /// closure-capture logic. Each ClosureValue wraps an AST function node
    /// together with its captured environment. Tracked here so they are
    /// freed at scope teardown (the captured env is separately tracked in
    /// iter_envs/closure_envs, so we only destroy the ClosureValue wrapper).
    closures: std.ArrayList(*ast.ClosureValue),
    /// Mark this environment as a per-iteration env (heap-allocated by a
    /// for-let/for-of/for-in loop). Used by the closure-capture logic
    /// to decide whether to set `closure_env` on freshly-defined
    /// ArrowFunction / FunctionDeclaration / GeneratorDeclaration nodes
    /// — only heap-allocated iter envs are guaranteed to outlive their
    /// natural scope.
    is_iter_env: bool = false,
    /// Heap-owned scope (created by initHeap/initIterHeap/initClosureHeap).
    /// Only heap-owned scopes may be adopted by a closure; stack scopes get
    /// snapshotted by captureEnv().
    owned: bool = false,
    /// Set once a closure adopted this scope, so the call-site cleanup knows
    /// it must not free it anymore.
    captured: bool = false,
    /// Set when this scope's storage has already been released.
    deinited: bool = false,
    /// True when a heap env registered on the root (iter/closure env or a
    /// generator env) was parented to this scope. deinit() then reparents
    /// those children so their `outer` cannot dangle past this scope.
    has_registered_children: bool = false,
    /// This environment exists only as a captured lexical scope (it is not a
    /// call frame and is freed at program exit together with closure_envs).
    is_closure_env: bool = false,
    /// Strict-mode context for this scope. Scripts are sloppy by default;
    /// a function or program with a "use strict" directive marks its scope.
    strict: bool = false,
    /// Transient marker set while a callable `eval` stub is being invoked.
    /// evalFn consumes it to run indirect eval in the global scope.
    eval_indirect: bool = false,
    /// Set on the persistent environment of a running generator.
    is_generator: bool = false,
    /// Set when the running generator was declared with `async`.
    is_async_generator: bool = false,

    pub fn init(allocator: std.mem.Allocator, outer: ?*Environment) !Environment {
        return initWithIo(allocator, outer, if (outer) |o| o.io else null);
    }

    pub fn initModule(allocator: std.mem.Allocator, module_dir: []const u8) !Environment {
        var env = try initWithIo(allocator, null, null);
        env.module_dir = module_dir;
        return env;
    }

    pub fn initWithIo(allocator: std.mem.Allocator, outer: ?*Environment, io: ?std.Io) !Environment {
        const arrays = try std.ArrayList(*ast.ArrayObject).initCapacity(allocator, 0);
        const iterators = try std.ArrayList(*ast.ArrayIterator).initCapacity(allocator, 0);
        const objects = try std.ArrayList(*ast.ObjectValue).initCapacity(allocator, 0);
        const symbols = try std.ArrayList(*ast.SymbolValue).initCapacity(allocator, 0);
        const bigints = try std.ArrayList(*ast.BigIntValue).initCapacity(allocator, 0);
        const regexp_objects = try std.ArrayList(*ast.RegExpValue).initCapacity(allocator, 0);
        const generators = try std.ArrayList(*ast.GeneratorObject).initCapacity(allocator, 0);
        const owned_strings = try std.ArrayList([]const u8).initCapacity(allocator, 0);
        const iter_envs = try std.ArrayList(*Environment).initCapacity(allocator, 0);
        const closure_envs = try std.ArrayList(*Environment).initCapacity(allocator, 0);
        const synthetic_asts = try std.ArrayList(*ast.Node).initCapacity(allocator, 0);
        const closures = try std.ArrayList(*ast.ClosureValue).initCapacity(allocator, 0);
        const trace_frames = try std.ArrayList(TraceFrame).initCapacity(allocator, 0);

        const env = Environment{
            .allocator = allocator,
            .io = io,
            .values = std.StringHashMap(ast.Value).init(allocator),
            .lexical_names = std.StringHashMap(void).init(allocator),
            .constants = std.StringHashMap(void).init(allocator),
            .sloppy_constants = std.StringHashMap(void).init(allocator),
            .functions = std.StringHashMap(*ast.Node).init(allocator),
            .builtins = try builtins.initBuiltins(allocator),
            .builtin_objects = try builtins.initBuiltinObjects(allocator),
            .timers = std.StringHashMap(i128).init(allocator),
            .console_counts = std.StringHashMap(u64).init(allocator),
            .trace_frames = trace_frames,
            .promise_jobs = try std.ArrayList(ast.Value).initCapacity(allocator, 0),
            .event_timers = try std.ArrayList(EventTimer).initCapacity(allocator, 0),
            .next_tick_jobs = try std.ArrayList(ast.Value).initCapacity(allocator, 0),
            .arrays = arrays,
            .iterators = iterators,
            .objects = objects,
            .symbols = symbols,
            .bigints = bigints,
            .regexp_objects = regexp_objects,
            .generators = generators,
            .owned_strings = owned_strings,
            .iter_envs = iter_envs,
            .closure_envs = closure_envs,
            .synthetic_asts = synthetic_asts,
            .closures = closures,
            .global_this = null,
            .outer = outer,
            .exports = std.StringHashMap(ast.Value).init(allocator),
            .module_dir = null,
            .module_envs = try std.ArrayList(*Environment).initCapacity(allocator, 0),
            .module_contents = try std.ArrayList([]const u8).initCapacity(allocator, 0),
            .module_arenas = try std.ArrayList(*std.heap.ArenaAllocator).initCapacity(allocator, 0),
            .module_cache = std.StringHashMap(ModuleCacheEntry).init(allocator),
            .cjs_cache = std.StringHashMap(*CjsRecord).init(allocator),
            .node_module_cache = std.StringHashMap(ast.Value).init(allocator),
        };

        return env;
    }

    pub fn initHeap(allocator: std.mem.Allocator, outer: ?*Environment) !*Environment {
        const env_ptr = try allocator.create(Environment);
        env_ptr.* = try init(allocator, outer);
        env_ptr.owned = true;
        return env_ptr;
    }

    /// Scope a callback should see: closures keep their captured scope, any
    /// other callable falls back to the caller environment.
    pub fn callableScope(fn_val: ast.Value, fallback: *Environment) *Environment {
        return switch (fn_val) {
            .closure => |cl| @ptrCast(@alignCast(cl.env)),
            else => fallback,
        };
    }

    /// Like init(), but parented to a closure captured scope when the callee
    /// is a closure value. Returned by value so call sites keep their `defer
    /// deinit()` ownership.
    pub fn initCallable(allocator: std.mem.Allocator, fallback: *Environment, fn_val: ast.Value) !Environment {
        return init(allocator, callableScope(fn_val, fallback));
    }

    pub fn initIterHeap(allocator: std.mem.Allocator, outer: *Environment) !*Environment {
        const env_ptr = try allocator.create(Environment);
        env_ptr.* = try initBlock(allocator, outer);
        // Iteration scopes hold the loop's own let/const bindings; treat them
        // as a binding target so setVar() does not hoist them to the root.
        env_ptr.scope_kind = .function;
        env_ptr.owned = true;
        env_ptr.is_iter_env = true;
        // Register on the root so per-iteration scopes survive for the whole
        // program: a closure created in the loop body may be called long
        // after the enclosing function returned.
        try outer.root().iter_envs.append(allocator, env_ptr);
        outer.has_registered_children = true;
        return env_ptr;
    }

    /// Heap-allocate a lexical scope that lives until program exit. Used as
    /// the call frame of functions whose body creates closures, so those
    /// closures can adopt it safely.
    pub fn initClosureHeap(allocator: std.mem.Allocator, outer: *Environment) !*Environment {
        const env_ptr = try allocator.create(Environment);
        env_ptr.* = try init(allocator, outer);
        env_ptr.owned = true;
        env_ptr.is_closure_env = true;
        try outer.root().closure_envs.append(allocator, env_ptr);
        outer.has_registered_children = true;
        return env_ptr;
    }

    /// Heap-allocated block scope, mirroring initHeap for function frames:
    /// closures created inside the block adopt this exact environment via
    /// captureEnv(), so later mutations of its `let` bindings stay shared
    /// with the enclosing code. Callers destroy it at scope exit unless
    /// `captured` was set (captureEnv registers it on the root then).
    pub fn initBlockHeap(allocator: std.mem.Allocator, outer: *Environment) !*Environment {
        const env_ptr = try allocator.create(Environment);
        env_ptr.* = try initBlock(allocator, outer);
        env_ptr.owned = true;
        return env_ptr;
    }

    /// Return a heap-lifetime scope to store in a closure. Root, per-iteration
    /// and captured scopes already qualify; other heap scopes are registered
    /// for teardown at program exit; stack scopes are snapshotted (their
    /// bindings are copied so the closure never dangles).
    /// Mark every heap-owned env on the chain starting at `start` as
    /// captured and register the not-yet-registered ones on the root's
    /// closure_envs, outermost first. Root teardown drains the list in
    /// reverse, so registration order must match creation order (parent
    /// before child) for children to be torn down before their parents;
    /// closure/iter envs are already on their own root lists and are
    /// only marked (appending them here too would destroy them twice).
    fn registerOwnedChain(self: *Environment, start: ?*Environment) !void {
        var chain: std.ArrayList(*Environment) = .empty;
        defer chain.deinit(self.allocator);
        var anc = start;
        while (anc) |a| {
            if (!a.owned) break;
            try chain.append(self.allocator, a);
            anc = a.outer;
        }
        var i: usize = chain.items.len;
        while (i > 0) {
            i -= 1;
            const a = chain.items[i];
            if (!a.captured) {
                a.captured = true;
                if (!a.is_closure_env and !a.is_iter_env) {
                    if (a.outer) |o| o.has_registered_children = true;
                    try a.root().closure_envs.append(self.allocator, a);
                }
            }
        }
    }

    pub fn captureEnv(self: *Environment) !*Environment {
        if (self.outer == null) return self; // program-lifetime root
        if (self.is_iter_env or self.is_closure_env) return self;
        // An owned env whose ancestor chain crosses a stack scope (e.g.
        // an eval env parented to a stack block env) cannot be adopted
        // directly — the stack ancestor would dangle. Fall through to
        // the snapshot flattening below in that case.
        var chain_owned = self.owned;
        if (chain_owned) {
            var anc = self.outer;
            while (anc) |a| {
                if (a.outer == null) break; // root: program-lifetime, safe
                if (!a.owned and !a.is_closure_env and !a.is_iter_env) {
                    chain_owned = false;
                    break;
                }
                anc = a.outer;
            }
        }
        if (chain_owned) {
            // The closure's lexical chain must stay alive as a whole:
            // register every heap-owned ancestor (outermost first, so
            // teardown order is children-before-parents), then self, or
            // a frame defer would destroy an ancestor scope the closure
            // still resolves through.
            try self.registerOwnedChain(self.outer);
            if (!self.captured) {
                self.captured = true;
                if (self.outer) |o| o.has_registered_children = true;
                try self.root().closure_envs.append(self.allocator, self);
            }
            return self;
        }
        const outer = self.outer.?;
        // Stack ancestors die with their frame and the copy would be
        // reparented past them, losing their bindings (the eval-env case:
        // closures created by eval code capture bindings from the caller's
        // block scopes). Flatten every stack ancestor into the copy and
        // parent it to the first heap-owned (or root) ancestor instead.
        var heap_parent = outer;
        {
            var anc = outer;
            while (!anc.owned and !anc.is_closure_env and !anc.is_iter_env) {
                const next = anc.outer orelse break;
                heap_parent = next;
                anc = next;
            }
        }
        // The copy is parented to heap_parent, so every heap-owned ancestor
        // on that chain must stay alive as a captured scope. Without this, a
        // function scope whose block created the closure is freed on return
        // and the copy's parent chain dangles.
        try self.registerOwnedChain(heap_parent);
        const heap = try initClosureHeap(self.allocator, heap_parent);
        var src: ?*Environment = self;
        while (src) |s| {
            if (s == heap_parent) break;
            var it = s.values.iterator();
            while (it.next()) |entry| {
                if (!heap.values.contains(entry.key_ptr.*)) {
                    heap.values.put(entry.key_ptr.*, entry.value_ptr.*) catch {};
                }
            }
            var fit = s.functions.iterator();
            while (fit.next()) |entry| {
                if (!heap.functions.contains(entry.key_ptr.*)) {
                    heap.functions.put(entry.key_ptr.*, entry.value_ptr.*) catch {};
                }
            }
            var cit = s.constants.iterator();
            while (cit.next()) |entry| {
                if (!heap.constants.contains(entry.key_ptr.*)) {
                    heap.constants.put(entry.key_ptr.*, {}) catch {};
                }
            }
            src = s.outer;
        }
        // A captured module scope must keep resolving relative requires from
        // the module's directory, not from the caller's cwd.
        heap.module_path = self.module_path;
        heap.module_dir = self.module_dir;
        return heap;
    }

    /// Return the `.prototype` object for a user function, creating it on
    /// first access. Arrow functions have no prototype (callers check).
    pub fn getFunctionPrototype(self: *Environment, fn_node: *ast.Node) !*ast.ObjectValue {
        const root_env = self.root();
        if (root_env.function_prototypes.get(fn_node)) |proto| return proto;
        const proto = try ast.ObjectValue.initWithProto(self.allocator, root_env.object_prototype);
        errdefer proto.deinit();
        try root_env.objects.append(self.allocator, proto);
        try proto.properties.put("constructor", .{ .function = @ptrCast(fn_node) });
        try root_env.function_prototypes.put(self.allocator, fn_node, proto);
        return proto;
    }

    pub fn setFunctionPrototype(self: *Environment, fn_node: *ast.Node, proto: *ast.ObjectValue) !void {
        try self.root().function_prototypes.put(self.allocator, fn_node, proto);
    }

    /// Return (and lazily create) the property bag for a user function.
    /// The bag inherits from Function.prototype so inherited methods remain
    /// available, while own properties such as `f.valueOf = ...` live here.
    pub fn getFunctionProperties(self: *Environment, fn_node: *ast.Node) !*ast.ObjectValue {
        const root_env = self.root();
        if (root_env.function_properties.get(fn_node)) |obj| return obj;
        const proto = root_env.function_prototype orelse root_env.object_prototype;
        const obj = try ast.ObjectValue.initWithProto(self.allocator, proto);
        errdefer obj.deinit();
        try root_env.objects.append(self.allocator, obj);
        try root_env.function_properties.put(self.allocator, fn_node, obj);
        return obj;
    }

    /// Own-property lookup on a function object. Returns null when absent.
    pub fn getFunctionProperty(self: *Environment, fn_node: *ast.Node, name: []const u8) ?ast.Value {
        if (self.isFunctionPropertyDeleted(fn_node, name)) return null;
        const root_env = self.root();
        const obj = root_env.function_properties.get(fn_node) orelse return null;
        return obj.properties.get(name);
    }

    pub fn setFunctionProperty(self: *Environment, fn_node: *ast.Node, name: []const u8, value: ast.Value) !void {
        const obj = try self.getFunctionProperties(fn_node);
        try obj.properties.put(name, value);
    }

    pub fn isFunctionPropertyDeleted(self: *Environment, fn_node: *ast.Node, name: []const u8) bool {
        const root_env = self.root();
        const obj = root_env.function_properties.get(fn_node) orelse return false;
        const key = std.fmt.allocPrint(self.allocator, "@@deleted:{s}", .{name}) catch return false;
        defer self.allocator.free(key);
        return obj.slotHas(key);
    }

    pub fn deleteFunctionProperty(self: *Environment, fn_node: *ast.Node, name: []const u8) bool {
        const root_env = self.root();
        const obj = root_env.function_properties.get(fn_node) orelse return false;
        if (obj.properties.remove(name)) {
            // `name`/`length` have virtual fallbacks, so remember that
            // the own property was deleted instead of resurrecting it.
            if (std.mem.eql(u8, name, "name") or std.mem.eql(u8, name, "length")) {
                const key = std.fmt.allocPrint(self.allocator, "@@deleted:{s}", .{name}) catch return true;
                root_env.owned_strings.append(self.allocator, key) catch return true;
                obj.slotSet(key, .{ .boolean = true }) catch {};
            }
            return true;
        }
        if (!std.mem.eql(u8, name, "name") and !std.mem.eql(u8, name, "length")) return false;
        const key = std.fmt.allocPrint(self.allocator, "@@deleted:{s}", .{name}) catch return false;
        root_env.owned_strings.append(self.allocator, key) catch return false;
        obj.slotSet(key, .{ .boolean = true }) catch return false;
        return true;
    }

    pub fn retain(self: *Environment) void {
        // Placeholder for shared-ownership semantics. Currently each
        // heap-iter-env has exactly one owner (its parent, via iter_envs).
        _ = self;
    }

    pub fn release(self: *Environment) void {
        self.deinit();
        self.allocator.destroy(self);
    }

    pub fn initBlock(allocator: std.mem.Allocator, outer: *Environment) !Environment {
        const owned_strings = try std.ArrayList([]const u8).initCapacity(allocator, 0);
        const iter_envs = try std.ArrayList(*Environment).initCapacity(allocator, 0);
        const closure_envs = try std.ArrayList(*Environment).initCapacity(allocator, 0);
        const closures = try std.ArrayList(*ast.ClosureValue).initCapacity(allocator, 0);
        const synthetic_asts = try std.ArrayList(*ast.Node).initCapacity(allocator, 0);
        const trace_frames = try std.ArrayList(TraceFrame).initCapacity(allocator, 0);
        const env = Environment{
            .allocator = allocator,
            .io = outer.io,
            .values = std.StringHashMap(ast.Value).init(allocator),
            .lexical_names = std.StringHashMap(void).init(allocator),
            .constants = std.StringHashMap(void).init(allocator),
            .sloppy_constants = std.StringHashMap(void).init(allocator),
            .functions = std.StringHashMap(*ast.Node).init(allocator),
            .builtins = std.StringHashMap(builtinsTypes.BuiltinFn).init(allocator),
            .builtin_objects = std.StringHashMap(*const builtinsTypes.BuiltinObjectImpl).init(allocator),
            .timers = std.StringHashMap(i128).init(allocator),
            .console_counts = std.StringHashMap(u64).init(allocator),
            .trace_frames = trace_frames,
            .promise_jobs = try std.ArrayList(ast.Value).initCapacity(allocator, 0),
            .event_timers = try std.ArrayList(EventTimer).initCapacity(allocator, 0),
            .next_tick_jobs = try std.ArrayList(ast.Value).initCapacity(allocator, 0),
            .arrays = try std.ArrayList(*ast.ArrayObject).initCapacity(allocator, 0),
            .iterators = try std.ArrayList(*ast.ArrayIterator).initCapacity(allocator, 0),
            .objects = try std.ArrayList(*ast.ObjectValue).initCapacity(allocator, 0),
            .symbols = try std.ArrayList(*ast.SymbolValue).initCapacity(allocator, 0),
            .bigints = try std.ArrayList(*ast.BigIntValue).initCapacity(allocator, 0),
            .regexp_objects = try std.ArrayList(*ast.RegExpValue).initCapacity(allocator, 0),
            .generators = try std.ArrayList(*ast.GeneratorObject).initCapacity(allocator, 0),
            .owned_strings = owned_strings,
            .iter_envs = iter_envs,
            .closure_envs = closure_envs,
            .synthetic_asts = synthetic_asts,
            .closures = closures,
            .global_this = null,
            .outer = outer,
            .scope_kind = .block,
            .exports = std.StringHashMap(ast.Value).init(allocator),
            .module_dir = null,
            .module_envs = try std.ArrayList(*Environment).initCapacity(allocator, 0),
            .module_contents = try std.ArrayList([]const u8).initCapacity(allocator, 0),
            .module_arenas = try std.ArrayList(*std.heap.ArenaAllocator).initCapacity(allocator, 0),
            .module_cache = std.StringHashMap(ModuleCacheEntry).init(allocator),
            .cjs_cache = std.StringHashMap(*CjsRecord).init(allocator),
            .node_module_cache = std.StringHashMap(ast.Value).init(allocator),
        };
        return env;
    }

    /// True when a name resolves to a value, function, builtin object or
    /// global-object property. Used by `typeof` to avoid materialising a
    /// ReferenceError for undeclared identifiers.
    pub fn registerBuiltinPrototype(self: *Environment, name: []const u8, proto: *ast.ObjectValue) !void {
        try self.builtin_prototypes.append(self.allocator, proto);
        try self.builtin_prototypes_by_name.put(self.allocator, name, proto);
    }

    /// True when `name` has a prototype explicitly registered as a
    /// constructor prototype (not one materialized lazily for method lookup).
    /// Namespace objects (Math, JSON, console, crypto, …) have no constructor
    /// prototype and therefore no `.prototype` property.
    pub fn isExplicitBuiltinPrototype(self: *Environment, name: []const u8) bool {
        if (self.builtin_prototypes_by_name.get(name)) |proto| {
            return proto.slotGet("@@lazy_proto") == null;
        }
        if (self.outer) |outer| return outer.isExplicitBuiltinPrototype(name);
        return false;
    }

    pub fn getBuiltinPrototype(self: *Environment, name: []const u8) ?*ast.ObjectValue {
        if (self.builtin_prototypes_by_name.get(name)) |proto| return proto;
        if (self.outer) |outer| return outer.getBuiltinPrototype(name);
        // Lazily materialize a prototype for environments that were not
        // bootstrapped by main (unit tests, embedded contexts). This keeps
        // method resolution on the prototype chain instead of @@type.
        const impl = self.getBuiltinObject(name) orelse return null;
        return self.createLazyBuiltinPrototype(impl) catch null;
    }

    fn createLazyBuiltinPrototype(self: *Environment, impl: *const builtinsTypes.BuiltinObjectImpl) !*ast.ObjectValue {
        const objectPrototypeMod = @import("./builtins/object/prototype.zig");
        const proto = try objectPrototypeMod.createBuiltinPrototype(self.allocator, &self.objects, self.object_prototype, impl.name);
        errdefer proto.deinit();
        try proto.slotSet("@@lazy_proto", .{ .boolean = true });
        try self.builtin_prototypes.append(self.allocator, proto);
        try self.builtin_prototypes_by_name.put(self.allocator, impl.name, proto);
        const method_names = try self.allocator.alloc([]const u8, impl.methods.len);
        defer self.allocator.free(method_names);
        var method_lengths = try self.allocator.alloc(?u8, impl.methods.len);
        defer self.allocator.free(method_lengths);
        var method_count: usize = 0;
        for (impl.methods) |method| {
            if (!method.on_prototype) continue;
            method_names[method_count] = method.name;
            method_lengths[method_count] = method.length;
            method_count += 1;
        }
        try objectPrototypeMod.addMethodStubsWithLengths(self.allocator, proto, &self.objects, impl.name, method_names[0..method_count], method_lengths[0..method_count]);
        if (std.mem.eql(u8, impl.name, "Date")) {
            if (proto.properties.get("toUTCString")) |utc_stub| {
                try proto.properties.put("toGMTString", utc_stub);
                try proto.setDescriptor("toGMTString", .{ .writable = true, .enumerable = false, .configurable = true });
            }
        }
        try proto.properties.put("constructor", .{ .object = @ptrCast(@alignCast(impl)) });
        if (builtinsTypes.errorPrototypeName(impl.name)) |err_name| {
            try proto.properties.put("name", .{ .string = err_name });
            try proto.setDescriptor("name", .{ .writable = true, .enumerable = false, .configurable = true });
            try proto.properties.put("message", .{ .string = "" });
            try proto.setDescriptor("message", .{ .writable = true, .enumerable = false, .configurable = true });
        }
        return proto;
    }

    /// The single Object.prototype owned by the root environment. Derived
    /// scopes (function/block/module frames) keep their prototype fields
    /// null; resolving through the root guarantees that literals created
    /// in any scope link to the same singleton.
    pub fn objectPrototype(self: *Environment) ?*ast.ObjectValue {
        return self.root().object_prototype;
    }

    pub fn arrayPrototype(self: *Environment) ?*ast.ObjectValue {
        return self.root().array_prototype;
    }

    pub fn functionPrototype(self: *Environment) ?*ast.ObjectValue {
        return self.root().function_prototype;
    }

    /// Observable [[Prototype]] of a callable value. Defaults to the shared
    /// Function.prototype unless Object.setPrototypeOf installed another one.
    pub fn getFunctionObjectPrototype(self: *Environment, fn_node: *ast.Node) ?*ast.ObjectValue {
        const rt = self.root();
        if (rt.function_object_prototypes.get(fn_node)) |entry| return entry;
        return rt.function_prototype;
    }

    pub fn hasCustomFunctionObjectPrototype(self: *Environment, fn_node: *ast.Node) bool {
        return self.root().function_object_prototypes.contains(fn_node);
    }

    pub fn setFunctionObjectPrototype(self: *Environment, fn_node: *ast.Node, proto: ?*ast.ObjectValue) !void {
        try self.root().function_object_prototypes.put(self.allocator, fn_node, proto);
    }

    /// Nearest environment that owns generator execution state.
    pub fn generatorEnv(self: *Environment) *Environment {
        var e = self;
        while (true) {
            if (e.is_generator) return e;
            e = e.outer orelse return self;
        }
    }

    pub fn hasBinding(self: *Environment, name: []const u8) bool {
        if (self.get(name) != null) return true;
        if (self.getFunction(name) != null) return true;
        if (self.getBuiltin(name) != null) return true;
        if (self.getBuiltinObject(name) != null) return true;
        if (self.globalObject()) |g| return g.properties.contains(name);
        return false;
    }

    pub fn getFunction(self: *Environment, name: []const u8) ?*ast.Node {
        var cur: ?*Environment = self;
        while (cur) |env| {
            if (env.functions.get(name)) |node| return node;
            cur = env.outer;
        }
        return null;
    }

    pub fn getFunctionWithModuleFallback(self: *Environment, name: []const u8) ?*ast.Node {
        if (self.getFunction(name)) |node| return node;
        var root_env = self;
        while (root_env.outer) |outer| root_env = outer;
        var it = root_env.module_cache.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.functions.get(name)) |node| return node;
        }
        return null;
    }

    pub fn setFunction(self: *Environment, name: []const u8, node: *ast.Node) !void {
        var env = self;
        while (env.scope_kind == .block) {
            if (env.outer) |outer| {
                env = outer;
            } else {
                break;
            }
        }
        try env.functions.put(name, node);
    }

    /// Allocate a fresh runtime symbol id (well-known symbols reserve 0..11).
    pub fn createSymbol(self: *Environment, description: []const u8) !*ast.SymbolValue {
        const rt = self.root();
        const sym = try ast.SymbolValue.init(rt.allocator, rt.next_symbol_id, description);
        errdefer sym.deinit();
        rt.next_symbol_id += 1;
        try rt.symbols.append(rt.allocator, sym);
        return sym;
    }

    /// `Symbol.for`: reuse the process-wide symbol for a description.
    pub fn getOrCreateRegisteredSymbol(self: *Environment, description: []const u8) !*ast.SymbolValue {
        const rt = self.root();
        if (rt.symbol_registry.get(description)) |sym| return sym;
        const sym = try rt.createSymbol(description);
        try rt.symbol_registry.put(rt.allocator, sym.description, sym);
        return sym;
    }

    /// `Symbol.keyFor`: only symbols created through `Symbol.for` qualify.
    pub fn getRegisteredSymbolKey(self: *Environment, sym: *ast.SymbolValue) ?[]const u8 {
        const rt = self.root();
        const registered = rt.symbol_registry.get(sym.description) orelse return null;
        if (registered.id != sym.id) return null;
        return sym.description;
    }

    pub fn getBuiltin(self: *Environment, name: []const u8) ?builtinsTypes.BuiltinFn {
        if (self.builtins.get(name)) |fn_ptr| {
            return fn_ptr;
        }
        if (self.outer) |outer| {
            return outer.getBuiltin(name);
        }
        return null;
    }

    pub fn getBuiltinObject(self: *Environment, name: []const u8) ?*const builtinsTypes.BuiltinObjectImpl {
        if (self.builtin_objects.get(name)) |obj| {
            return obj;
        }
        if (self.outer) |outer| {
            return outer.getBuiltinObject(name);
        }
        return null;
    }

    /// Legacy static properties on the `RegExp` constructor, updated after
    /// every successful builtin exec. Both long names and `$` aliases resolve
    /// here. Returns null for properties this table does not own.
    pub fn getRegExpLegacyProperty(self: *Environment, name: []const u8) ?ast.Value {
        const rt = self.root();
        if (std.mem.eql(u8, name, "input") or std.mem.eql(u8, name, "$_")) {
            return .{ .string = rt.regexp_static_input };
        }
        if (std.mem.eql(u8, name, "lastMatch") or std.mem.eql(u8, name, "$&")) {
            return .{ .string = rt.regexp_static_last_match };
        }
        if (std.mem.eql(u8, name, "lastParen") or std.mem.eql(u8, name, "$+")) {
            return .{ .string = rt.regexp_static_last_paren };
        }
        if (std.mem.eql(u8, name, "leftContext") or std.mem.eql(u8, name, "$`")) {
            return .{ .string = rt.regexp_static_left_context };
        }
        if (std.mem.eql(u8, name, "rightContext") or std.mem.eql(u8, name, "$'")) {
            return .{ .string = rt.regexp_static_right_context };
        }
        if (name.len == 2 and name[0] == '$' and name[1] >= '1' and name[1] <= '9') {
            return .{ .string = rt.regexp_static_captures[name[1] - '1'] };
        }
        return null;
    }

    pub fn getTimer(self: *Environment, name: []const u8) ?i64 {
        if (self.timers.get(name)) |t| {
            return t;
        }
        if (self.outer) |outer| {
            return outer.getTimer(name);
        }
        return null;
    }

    pub fn setTimer(self: *Environment, name: []const u8, value: i64) !void {
        var env = self;
        while (env.scope_kind == .block) {
            if (env.outer) |outer| {
                env = outer;
            } else {
                break;
            }
        }
        try env.timers.put(name, value);
    }

    /// Reset per-call state so a tail-call loop can reuse one function
    /// frame without allocating a fresh set of hash maps for every
    /// iteration. Outer scope, global bindings and metadata stay intact.
    pub fn resetCall(self: *Environment) void {
        self.values.clearRetainingCapacity();
        self.lexical_names.clearRetainingCapacity();
        self.functions.clearRetainingCapacity();
        self.constants.clearRetainingCapacity();
        self.sloppy_constants.clearRetainingCapacity();
        self.return_hit = false;
        self.break_hit = false;
        self.break_label = null;
        self.continue_hit = false;
        self.continue_label = null;
        self.throw_hit = false;
        self.throw_value = .{ .void = {} };
        self.tail_hit = false;
        self.tail_args = null;
        self.tail_forbid = 0;
    }

    pub fn setVar(self: *Environment, name: []const u8, value: ast.Value) !void {
        var env = self;
        while (env.scope_kind == .block) {
            if (env.outer) |outer| {
                env = outer;
            } else {
                break;
            }
        }
        if (env.constants.contains(name)) {
            return error.ConstantReassignment;
        }
        try env.values.put(name, value);
        if (env.outer == null) {
            // Script-level `var` bindings become non-configurable global
            // object properties, unlike implicit globals created by
            // assignment.
            if (env.global_this) |g| {
                g.properties.put(name, value) catch {};
                g.setDescriptor(name, .{ .writable = true, .enumerable = true, .configurable = false }) catch {};
            }
        }
    }

    pub fn setLet(self: *Environment, name: []const u8, value: ast.Value) !void {
        if (self.values.get(name)) |existing| {
            if (existing != .hole) return error.LetRedeclaration;
        }
        if (self.constants.contains(name)) {
            return error.ConstantReassignment;
        }
        try self.values.put(name, value);
    }

    /// Reserve a lexical binding at scope entry. It reads as a TDZ sentinel
    /// until its declaration statement initializes it.
    pub fn declareLexical(self: *Environment, name: []const u8) !void {
        self.lexical_names.put(name, {}) catch {};
        if (!self.values.contains(name)) {
            try self.values.put(name, .{ .hole = {} });
        }
    }

    pub fn isUninitialized(self: *Environment, name: []const u8) bool {
        return if (self.values.get(name)) |value| value == .hole else false;
    }

    pub fn deinit(self: *Environment) void {
        if (self.deinited) return;
        // Capture the root before severing a dead outer: the reparenting
        // sweep below needs the real root's env lists even when this
        // scope's parent is already being torn down (e.g. the root's own
        // deinited flag is set while it drains closure_envs, and a parent
        // frame drained before its captured child scope). Computing
        // root() after nulling outer would return `self`, the sweep would
        // scan the wrong lists, and the child would keep a dangling outer.
        var root_env: ?*Environment = null;
        if (self.has_registered_children or self.outer == null) root_env = self.root();
        if (self.outer) |outer| {
            if (outer.deinited) self.outer = null;
        }
        self.deinited = true;
        // Reparent heap envs registered on the root (and live generator
        // envs) whose lexical parent is this scope. Without this their
        // `outer` dangles once this scope is destroyed, and the promotion
        // appends below (and at root teardown) read freed memory: a
        // ReleaseFast-only segfault in async-generator teardown that the
        // debug allocator masks by leaving freed pages readable. The flag
        // (and the root case) keeps this O(1) for scopes that never
        // parented a registered env.
        if (root_env) |re| {
            const new_outer = self.outer;
            for (re.iter_envs.items) |child| {
                if (child.outer == self) {
                    child.outer = new_outer;
                    if (new_outer) |o| o.has_registered_children = true;
                }
            }
            for (re.closure_envs.items) |child| {
                if (child.outer == self) {
                    child.outer = new_outer;
                    if (new_outer) |o| o.has_registered_children = true;
                }
            }
            for (re.module_envs.items) |child| {
                if (child.outer == self) {
                    child.outer = new_outer;
                    if (new_outer) |o| o.has_registered_children = true;
                }
            }
            for (self.generators.items) |gen| {
                if (gen.gen_env) |env_ptr| {
                    const gen_env: *Environment = @ptrCast(@alignCast(env_ptr));
                    if (gen_env.outer == self) {
                        gen_env.outer = new_outer;
                        if (new_outer) |o| o.has_registered_children = true;
                    }
                }
            }
        }
        // Drain both heap-tracked env lists. These were kept alive past
        // their natural scope so closures could safely reference them.
        // We deinit each one (their own lists are drained recursively)
        // and free the backing memory.
        // Reverse creation order: a nested scope's parent was always created
        // before it, so children are torn down before their parents.
        // Pop before destroying: a child's deinit sweep scans these lists
        // for scopes to reparent, and must never observe an env that has
        // already been destroyed.
        while (self.iter_envs.pop()) |iter_env| {
            iter_env.deinit();
            self.allocator.destroy(iter_env);
        }
        self.iter_envs.deinit(self.allocator);

        while (self.closure_envs.pop()) |closure_env| {
            closure_env.deinit();
            self.allocator.destroy(closure_env);
        }
        self.closure_envs.deinit(self.allocator);
        // Clean up generators FIRST so they can safely promote to outer
        // before outer's lists are freed.
        if (self.outer) |outer| {
            for (self.generators.items) |gen| {
                outer.generators.append(outer.allocator, gen) catch {};
            }
        } else {
            // Drain with popOrNull: inner generators promoted via gen_env.deinit()
            // (which appends to self.generators) are also caught.
            while (self.generators.pop()) |gen| {
                if (@hasField(@TypeOf(gen.*), "gen_env")) {
                    if (gen.gen_env) |env_ptr| {
                        const env: *Environment = @ptrCast(@alignCast(env_ptr));
                        env.deinit();
                        gen.allocator.destroy(env);
                    }
                }
                gen.deinit();
            }
        }
        self.generators.deinit(self.allocator);

        if (self.outer) |outer| {
            for (self.intl_handles.items) |handle| {
                outer.intl_handles.append(outer.allocator, handle) catch {};
            }
        } else {
            for (self.intl_handles.items) |handle| handle.close(handle.ptr);
        }
        self.intl_handles.deinit(self.allocator);

        for (self.poll_handles.items) |handle| handle.close(handle.ptr);
        self.poll_handles.deinit(self.allocator);

        if (self.outer) |outer| {
            for (self.owned_strings.items) |s| {
                outer.owned_strings.append(outer.allocator, s) catch {};
            }
        } else {
            for (self.owned_strings.items) |s| {
                self.allocator.free(s);
            }
        }
        self.owned_strings.deinit(self.allocator);

        if (self.outer) |outer| {
            for (self.arrays.items) |arr| {
                outer.arrays.append(outer.allocator, arr) catch {};
            }
        } else {
            for (self.arrays.items) |array_obj| {
                array_obj.deinit();
            }
        }
        self.arrays.deinit(self.allocator);

        if (self.outer) |outer| {
            for (self.iterators.items) |it| {
                outer.iterators.append(outer.allocator, it) catch {};
            }
        } else {
            for (self.iterators.items) |it| {
                it.deinit();
            }
        }
        self.iterators.deinit(self.allocator);

        if (self.outer) |outer| {
            for (self.objects.items) |obj| {
                outer.objects.append(outer.allocator, obj) catch {};
            }
        } else {
            for (self.objects.items) |obj| {
                obj.deinit();
            }
        }
        self.objects.deinit(self.allocator);
        self.builtin_prototypes.deinit(self.allocator);
        self.builtin_prototypes_by_name.deinit(self.allocator);
        self.function_prototypes.deinit(self.allocator);
        self.function_object_prototypes.deinit(self.allocator);
        self.function_properties.deinit(self.allocator);
        self.deleted_builtin_properties.deinit(self.allocator);

        if (self.outer) |outer| {
            for (self.symbols.items) |sym| {
                outer.symbols.append(outer.allocator, sym) catch {};
            }
        } else {
            for (self.symbols.items) |sym| {
                sym.deinit();
            }
        }
        self.symbols.deinit(self.allocator);
        if (self.outer == null) self.symbol_registry.deinit(self.allocator);

        if (self.outer) |outer| {
            for (self.bigints.items) |bi| {
                outer.bigints.append(outer.allocator, bi) catch {};
            }
        } else {
            for (self.bigints.items) |bi| {
                bi.deinit();
            }
        }
        self.bigints.deinit(self.allocator);
        if (self.outer) |outer| {
            for (self.regexp_objects.items) |r| {
                outer.regexp_objects.append(outer.allocator, r) catch {};
            }
        } else {
            for (self.regexp_objects.items) |r| {
                r.deinit();
            }
        }
        self.regexp_objects.deinit(self.allocator);
        if (self.regexp_cache) |cache| {
            if (self.regexp_cache_deinit) |cleanup| cleanup(cache, self.allocator);
            self.regexp_cache = null;
            self.regexp_cache_deinit = null;
        }

        for (self.synthetic_asts.items) |node| {
            ast.freeAst(self.allocator, node);
        }
        self.synthetic_asts.deinit(self.allocator);

        // Free ClosureValue wrappers (the captured envs they point to
        // are tracked separately in iter_envs/closure_envs).
        for (self.closures.items) |cv| {
            self.allocator.destroy(cv);
        }
        self.closures.deinit(self.allocator);

        self.exports.deinit();
        self.values.deinit();
        self.lexical_names.deinit();
        self.constants.deinit();
        self.sloppy_constants.deinit();
        self.functions.deinit();
        self.builtins.deinit();
        self.builtin_objects.deinit();
        if (self.builtin_stub_cache) |*cache| cache.deinit();
        self.timers.deinit();
        self.console_counts.deinit();
        if (self.outer) |outer| {
            for (self.promise_jobs.items) |job| {
                outer.promise_jobs.append(outer.allocator, job) catch {};
            }
        }
        self.promise_jobs.deinit(self.allocator);
        for (self.event_timers.items) |timer| {
            self.allocator.free(timer.args);
        }
        self.event_timers.deinit(self.allocator);
        self.next_tick_jobs.deinit(self.allocator);
        self.disposables.deinit(self.allocator);
        self.trace_frames.deinit(self.allocator);

        for (self.module_contents.items) |c| {
            self.allocator.free(c);
        }
        self.module_contents.deinit(self.allocator);

        for (self.module_arenas.items) |a| {
            a.deinit();
            self.allocator.destroy(a);
        }
        self.module_arenas.deinit(self.allocator);

        for (self.module_envs.items) |module_env| {
            module_env.deinit();
            self.allocator.destroy(module_env);
        }
        self.module_envs.deinit(self.allocator);

        var cache_it = self.module_cache.iterator();
        while (cache_it.next()) |entry| {
            entry.value_ptr.deinit();
            self.allocator.free(entry.key_ptr.*);
        }
        self.module_cache.deinit();

        var cjs_it = self.cjs_cache.iterator();
        while (cjs_it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.destroy(entry.value_ptr.*);
        }
        self.cjs_cache.deinit();
        self.node_module_cache.deinit();
    }

    pub fn markBuiltinPropertyDeleted(self: *Environment, builtin_name: []const u8, property: []const u8) !void {
        const root_env = self.root();
        const key = try std.fmt.allocPrint(root_env.allocator, "{s}.{s}", .{ builtin_name, property });
        try root_env.owned_strings.append(root_env.allocator, key);
        try root_env.deleted_builtin_properties.put(root_env.allocator, key, {});
    }

    pub fn isBuiltinPropertyDeleted(self: *Environment, builtin_name: []const u8, property: []const u8) bool {
        const root_env = self.root();
        var buf: [512]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}.{s}", .{ builtin_name, property }) catch return false;
        return root_env.deleted_builtin_properties.contains(key);
    }

    pub fn root(self: *Environment) *Environment {
        var env_ptr = self;
        while (env_ptr.outer) |outer| env_ptr = outer;
        return env_ptr;
    }

    /// JS call depth on the root environment (RangeError guard in the
    /// evaluator/VM entry points so deep recursion fails gracefully
    /// instead of overflowing the native stack).
    pub fn enterCall(self: *Environment) bool {
        const rt = self.root();
        rt.call_depth += 1;
        if (rt.call_depth > 3000) {
            rt.call_depth -= 1;
            return false;
        }
        return true;
    }

    pub fn exitCall(self: *Environment) void {
        const rt = self.root();
        if (rt.call_depth > 0) rt.call_depth -= 1;
    }

    /// Record a new user-visible call frame. The root owns the stack so every
    /// nested environment pushes to the same place; builtins never call this.
    pub fn pushTraceFrame(self: *Environment, name: []const u8, line: u32) void {
        const rt = self.root();
        rt.trace_frames.append(rt.allocator, .{ .name = name, .line = line }) catch {};
    }

    /// Update the line of the frame currently executing. Call sites emit this
    /// before invoking a function, so the caller frame reports the line of the
    /// call expression (matching Node's stack frames).
    pub fn setTraceLine(self: *Environment, line: u32) void {
        if (line == 0) return;
        const rt = self.root();
        rt.current_call_line = line;
        if (rt.trace_frames.items.len > 0) {
            rt.trace_frames.items[rt.trace_frames.items.len - 1].line = line;
        }
    }

    pub fn popTraceFrame(self: *Environment) void {
        const rt = self.root();
        if (rt.trace_frames.items.len > 0) {
            _ = rt.trace_frames.pop();
        }
    }

    /// [[Get]] on a with-object through the evaluator hook when present
    /// (Proxy trap / ordinary getters, throws propagate via throw_hit
    /// on `entry`, the env the lookup started from); falls back to a
    /// direct prototype-chain read for hookless envs. Null means: a
    /// throw is pending (hook), or the property is absent (fallback) —
    /// callers distinguish via throw_hit.
    fn withGetValue(entry: *Environment, owner: *Environment, obj: *ast.ObjectValue, name: []const u8) ?ast.Value {
        if (owner.with_get) |hook| return hook(entry, obj, name);
        var cur: ?*ast.ObjectValue = obj;
        while (cur) |o| {
            if (o.properties.get(name)) |value| return value;
            cur = o.prototype;
        }
        return null;
    }

    /// Object Environment Record HasBinding unscopables step: read
    /// @@unscopables (and the entry) with full [[Get]] semantics.
    /// Errors from getters/traps propagate via throw_hit on `entry`.
    pub fn withUnscopablesBlocked(entry: *Environment, owner: *Environment, obj: *ast.ObjectValue, name: []const u8) bool {
        const unscopables = withGetValue(entry, owner, obj, "@@unscopables") orelse return false;
        if (unscopables == .void or unscopables == .null) return false;
        if (unscopables != .js_object) return false;
        const entry_val = withGetValue(entry, owner, unscopables.js_object, name) orelse return false;
        return switch (entry_val) {
            .boolean => |b| b,
            .void, .null => false,
            .integer => |i| i != 0,
            .float => |f| f != 0.0,
            .string => |s| s.len > 0,
            else => true,
        };
    }

    /// HasProperty on a with object (Proxy has trap or chain walk),
    /// invoked with the entry env so throws land on the caller.
    fn withHas(entry: *Environment, owner: *Environment, obj: *ast.ObjectValue, name: []const u8) bool {
        if (owner.with_has) |hook| return hook(entry, obj, name);
        if (proxyMod.isProxy(.{ .js_object = obj })) return false;
        return obj.hasPropertyInChain(name);
    }

    fn throwBindingReferenceError(self: *Environment, name: []const u8) void {
        const allocated = std.fmt.allocPrint(self.allocator, "{s} is not defined", .{name}) catch null;
        if (allocated) |msg| {
            self.root().owned_strings.append(self.allocator, msg) catch {};
        }
        _ = errorMod.throwError(self, "ReferenceError", .{ .string = allocated orelse "Identifier is not defined" });
    }

    pub fn get(self: *Environment, name: []const u8) ?ast.Value {
        self.last_with_obj = null;
        // A stale throw_hit from an already-handled error must not be
        // mistaken for a throw from this lookup's hooks/traps.
        const had_throw = self.throw_hit;
        // Iterative walk: the scope chain grows with JS call depth, and
        // recursive lookup would multiply native stack usage per call.
        var cur_env: ?*Environment = self;
        while (cur_env) |env| {
            if (env.with_object) |obj| {
                // Compiler-generated destructuring temporaries are not visible to
                // user code and must not trigger Proxy `has` traps.
                const internal = std.mem.startsWith(u8, name, "@@");
                if (!internal) {
                    // HasBinding: HasProperty, then the @@unscopables block check.
                    const has = withHas(self, env, obj, name);
                    if (!had_throw and self.throw_hit) return null;
                    if (has) {
                        const blocked = withUnscopablesBlocked(self, env, obj, name);
                        if (!had_throw and self.throw_hit) return null;
                        if (!blocked) {
                            // GetBindingValue re-checks HasProperty.
                            const has2 = withHas(self, env, obj, name);
                            if (!had_throw and self.throw_hit) return null;
                            if (!has2) {
                                if (self.isStrict()) {
                                    self.throwBindingReferenceError(name);
                                    return null;
                                }
                                self.last_with_obj = obj;
                                return .{ .void = {} };
                            }
                            const value = withGetValue(self, env, obj, name);
                            if (!had_throw and self.throw_hit) return null;
                            self.last_with_obj = obj;
                            return value orelse .{ .void = {} };
                        }
                    }
                }
            }
            if (env.values.get(name)) |value| {
                return value;
            }
            cur_env = env.outer;
        }
        return null;
    }

    /// Return the nearest `with` base object that owns `name`
    /// (HasBinding semantics: HasProperty + @@unscopables check).
    /// Null with throw_hit set means a getter/trap threw.
    pub fn withBase(self: *Environment, name: []const u8) ?*ast.ObjectValue {
        return self.withBaseFrom(self, name);
    }

    fn withBaseFrom(self: *Environment, entry: *Environment, name: []const u8) ?*ast.ObjectValue {
        if (self.with_object) |obj| {
            if (withHas(entry, self, obj, name)) {
                if (entry.throw_hit) return null;
                if (!withUnscopablesBlocked(entry, self, obj, name) and !entry.throw_hit) return obj;
                if (entry.throw_hit) return null;
            } else if (entry.throw_hit) {
                return null;
            }
        }
        if (self.outer) |outer| return outer.withBaseFrom(entry, name);
        return null;
    }

    pub fn findEnv(self: *Environment, name: []const u8) ?*Environment {
        if (self.values.contains(name)) {
            return self;
        }
        // Function declarations are stored in the function table rather than
        // the value table. Their name is still a mutable binding, so resolve
        // it here before falling back to the enclosing scope.
        if (self.functions.contains(name)) {
            return self;
        }
        if (self.outer) |outer| {
            return outer.findEnv(name);
        }
        return null;
    }

    /// SetMutableBinding on an already-resolved with binding (compound
    /// assignment / update expressions): re-checks HasProperty only
    /// (no second @@unscopables read), then [[Set]] on the object.
    pub fn setResolvedWithBinding(self: *Environment, obj: *ast.ObjectValue, name: []const u8, value: ast.Value) !void {
        var owner: ?*Environment = null;
        var cur: ?*Environment = self;
        while (cur) |e| {
            if (e.with_object == obj) {
                owner = e;
                break;
            }
            cur = e.outer;
        }
        const has2 = if (owner) |o| withHas(self, o, obj, name) else obj.hasPropertyInChain(name);
        if (self.throw_hit) return error.Thrown;
        if (!has2 and self.isStrict()) {
            self.throwBindingReferenceError(name);
            return error.Thrown;
        }
        if (owner) |o| {
            if (o.with_set) |hook| {
                if (!hook(self, obj, name, value) and self.throw_hit) return error.Thrown;
                return;
            }
        }
        try obj.properties.put(name, value);
    }

    /// Write through a binding resolved before an expression with side
    /// effects (the assignment reference must not be re-resolved).
    pub fn setResolved(self: *Environment, name: []const u8, value: ast.Value) !void {
        if (self.constants.contains(name)) return error.ConstantReassignment;
        try self.values.put(name, value);
        if (self.outer == null) self.syncExistingGlobalProperty(name, value);
    }

    /// PutValue for a reference that had no binding when it was created.
    pub fn setUndeclared(self: *Environment, name: []const u8, value: ast.Value) !void {
        if (self.isStrict()) return error.UndefinedVariable;
        const rt = self.root();
        if (rt.constants.contains(name)) return error.ConstantReassignment;
        try rt.values.put(name, value);
        if (rt.global_this) |g| g.properties.put(name, value) catch {};
    }

    pub fn setInScope(self: *Environment, name: []const u8, value: ast.Value) !void {
        const had_throw = self.throw_hit;
        if (self.withBase(name)) |obj| {
            if (!had_throw and self.throw_hit) return error.Thrown;
            // SetMutableBinding re-checks HasProperty on the binding
            // object (it may have been deleted by an @@unscopables
            // getter during resolution).
            var owner: ?*Environment = null;
            {
                var cur: ?*Environment = self;
                while (cur) |e| {
                    if (e.with_object == obj) {
                        owner = e;
                        break;
                    }
                    cur = e.outer;
                }
            }
            const has2 = if (owner) |o| withHas(self, o, obj, name) else obj.hasPropertyInChain(name);
            if (!had_throw and self.throw_hit) return error.Thrown;
            if (!has2 and self.isStrict()) {
                self.throwBindingReferenceError(name);
                return error.Thrown;
            }
            if (owner) |o| {
                if (o.with_set) |hook| {
                    if (!hook(self, obj, name, value) and !had_throw and self.throw_hit) return error.Thrown;
                    return;
                }
            }
            try obj.properties.put(name, value);
            return;
        }
        if (!had_throw and self.throw_hit) return error.Thrown;
        if (self.findEnv(name)) |target| {
            if (target.constants.contains(name)) {
                if (target.sloppy_constants.contains(name) and !self.isStrict()) return;
                return error.ConstantReassignment;
            }
            if (target.values.get(name)) |existing| {
                if (existing == .hole) return error.UninitializedVariable;
            }
            try target.values.put(name, value);
            if (target.outer == null) target.syncExistingGlobalProperty(name, value);
        } else if (!self.isStrict()) {
            // Sloppy-mode assignment to an unresolvable name creates a
            // property on the global object (and a matching binding),
            // unless the global already has a non-writable data
            // property under that name (e.g. NaN/Infinity).
            if (self.root().globalObject()) |g| {
                if (g.properties.contains(name) and !g.descriptorOf(name).writable) return;
            }
            const rt = self.root();
            if (!rt.constants.contains(name)) {
                rt.values.put(name, value) catch return error.OutOfMemory;
                if (rt.global_this) |g| g.properties.put(name, value) catch {};
            }
        } else {
            return error.UndefinedVariable;
        }
    }

    /// True when this scope or any enclosing scope is strict.
    pub fn isStrict(self: *Environment) bool {
        if (self.strict) return true;
        if (self.outer) |outer| return outer.isStrict();
        return false;
    }

    pub fn set(self: *Environment, name: []const u8, value: ast.Value) !void {
        if (self.isConstant(name)) {
            return error.ConstantReassignment;
        }
        try self.values.put(name, value);
    }

    pub fn setConstant(self: *Environment, name: []const u8, value: ast.Value) !void {
        if (self.values.get(name)) |existing| {
            if (existing != .hole) return error.ConstantReassignment;
        }
        try self.values.put(name, value);
        try self.constants.put(name, {});
    }

    pub fn isConstant(self: *Environment, name: []const u8) bool {
        if (self.constants.contains(name)) {
            return true;
        }
        if (self.outer) |outer| {
            return outer.isConstant(name);
        }
        return false;
    }

    /// The `globalThis` object when the CLI initialized this chain.
    pub fn globalObject(self: *Environment) ?*ast.ObjectValue {
        return self.root().global_this;
    }

    /// Mirror a root binding into the `globalThis` object.
    fn syncGlobalProperty(self: *Environment, name: []const u8, value: ast.Value) void {
        const g = self.global_this orelse return;
        g.properties.put(name, value) catch {};
    }

    /// Keep an existing `globalThis` property in sync with its binding.
    /// Declarations do not create new global-object properties (Node module
    /// semantics), but assignments to names created via `globalThis.x` must
    /// update both views.
    fn syncExistingGlobalProperty(self: *Environment, name: []const u8, value: ast.Value) void {
        const g = self.global_this orelse return;
        if (g.properties.contains(name)) g.properties.put(name, value) catch {};
    }

    /// Remove a `globalThis` property and its binding (e.g. `delete globalThis.x`).
    pub fn removeGlobalProperty(self: *Environment, name: []const u8) void {
        const rt = self.root();
        if (rt.global_this) |g| _ = g.properties.remove(name);
        if (!rt.constants.contains(name)) _ = rt.values.remove(name);
    }

    /// Write a property on the global object and expose it as a binding.
    pub fn setGlobalProperty(self: *Environment, name: []const u8, value: ast.Value) void {
        const rt = self.root();
        if (!rt.constants.contains(name)) {
            rt.values.put(name, value) catch {};
        }
        if (rt.global_this) |g| g.properties.put(name, value) catch {};
    }
};

test "globalThis writes are visible as bindings" {
    const allocator = std.testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    const obj = try ast.ObjectValue.init(allocator);
    try env.objects.append(allocator, obj);
    env.global_this = obj;

    env.setGlobalProperty("g", .{ .integer = 7 });
    try std.testing.expectEqual(@as(?ast.Value, .{ .integer = 7 }), env.get("g"));
    try std.testing.expect(obj.properties.get("g") != null);

    env.setGlobalProperty("g", .{ .integer = 9 });
    try std.testing.expectEqual(@as(?ast.Value, .{ .integer = 9 }), env.get("g"));
    try std.testing.expectEqual(@as(?ast.Value, .{ .integer = 9 }), obj.properties.get("g"));

    env.removeGlobalProperty("g");
    try std.testing.expect(env.get("g") == null);
    try std.testing.expect(obj.properties.get("g") == null);
}

test "function declarations get a stable prototype object" {
    const allocator = std.testing.allocator;
    var env = try Environment.init(allocator, null);
    defer env.deinit();

    var empty_body = ast.Node{ .EmptyStatement = {} };
    var fn_node = ast.Node{ .FunctionDeclaration = .{
        .name = "Foo",
        .parameters = &[_][]const u8{},
        .body = &empty_body,
    } };

    const first = try env.getFunctionPrototype(&fn_node);
    const second = try env.getFunctionPrototype(&fn_node);
    try std.testing.expect(first == second);
    try std.testing.expect(first.prototype == env.object_prototype);

    const ctor = first.properties.get("constructor").?;
    try std.testing.expect(ctor == .function);
    try std.testing.expectEqual(@intFromPtr(&fn_node), @intFromPtr(ctor.function));
}
