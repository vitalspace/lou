const std = @import("std");
const Types = @import("../../types/types.zig");
const Ast = @import("../../ast.zig");
const RegexEngine = @import("regex.zig");
const RegexCache = @import("cache.zig");
const Environment = @import("../../evaluator.zig").Environment;
const callFunctionValue = @import("../../evaluator.zig").callFunctionValue;
const coercion = @import("../../coercion.zig");
const errorMod = @import("../error.zig");

fn cachedRegexDeinit(ptr: *anyopaque, allocator: std.mem.Allocator) void {
    const re: *RegexEngine.Regex = @alignCast(@ptrCast(ptr));
    re.deinit();
    allocator.destroy(re);
}

fn cachedEntryDeinit(ptr: *anyopaque, allocator: std.mem.Allocator) void {
    _ = allocator;
    const entry: *RegexCache.Cache.Entry = @alignCast(@ptrCast(ptr));
    entry.release();
}

/// Lazily attach the root environment's shared compile cache to a new
/// RegExpValue. Missing the cache is not fatal: the value falls back to its
/// own private compiled Regex.
pub fn attachCache(env: *Environment, regexp: *Types.RegExpValue) void {
    const root = env.root();
    if (root.regexp_cache) |cache_ptr| {
        regexp.cache = cache_ptr;
        return;
    }
    const cache = RegexCache.Cache.init(root.allocator) catch return;
    root.regexp_cache = @ptrCast(cache);
    root.regexp_cache_deinit = RegexCache.deinitThunk;
    regexp.cache = @ptrCast(cache);
}

fn getOrCompile(regexp: *Types.RegExpValue) !*RegexEngine.Regex {
    if (regexp.cached) |c| {
        if (regexp.cache != null) {
            return &@as(*RegexCache.Cache.Entry, @alignCast(@ptrCast(c))).regex;
        }
        return @as(*RegexEngine.Regex, @alignCast(@ptrCast(c)));
    }

    const regex_flags = RegexEngine.Flags{
        .global = regexp.global,
        .ignore_case = regexp.ignore_case,
        .multiline = regexp.multiline,
        .dot_all = regexp.dot_all,
        .unicode = regexp.unicode,
        .unicode_sets = regexp.unicode_sets,
        .sticky = regexp.sticky,
        .has_indices = regexp.has_indices,
    };

    if (regexp.cache) |cache_ptr| {
        const cache: *RegexCache.Cache = @alignCast(@ptrCast(cache_ptr));
        if (cache.acquire(regexp.pattern, regexp.flags, regex_flags) catch null) |entry| {
            regexp.cached = @ptrCast(entry);
            regexp.cached_deinit = cachedEntryDeinit;
            return &entry.regex;
        }
        // Cache allocation failed: compile privately and stop treating this
        // value as a cache owner, since its cached pointer is a plain Regex.
        regexp.cache = null;
    }

    const compiled = try regexp.allocator.create(RegexEngine.Regex);
    errdefer regexp.allocator.destroy(compiled);
    compiled.* = try RegexEngine.Regex.compile(regexp.allocator, regexp.pattern, regex_flags);
    regexp.cached = @ptrCast(compiled);
    regexp.cached_deinit = cachedRegexDeinit;
    return compiled;
}

pub const CaptureInfo = struct {
    idx: usize,
    len: usize,
    /// Whether the group participated. A participating group can still have
    /// length zero, which must produce "" rather than undefined.
    matched: bool = false,
};

pub const NamedCaptureInfo = struct {
    name: []const u8,
    idx: usize,
    len: usize,
    matched: bool = false,
};

pub const ExecResult = struct {
    idx: usize,
    len: usize,
    captures: []CaptureInfo,
    named: ?[]NamedCaptureInfo,
    indices: ?[]?CaptureInfo, // null = capture didn't participate

    pub fn deinit(self: *ExecResult, allocator: std.mem.Allocator) void {
        for (self.captures) |_| {}
        allocator.free(self.captures);
        if (self.named) |n| {
            for (n) |nc| {
                allocator.free(nc.name);
            }
            allocator.free(n);
        }
        if (self.indices) |idx| {
            allocator.free(idx);
        }
    }
};

fn legacyCopy(env: *Types.Environment, text: []const u8) []const u8 {
    const rt = env.root();
    const owned = rt.allocator.dupe(u8, text) catch return "";
    rt.owned_strings.append(rt.allocator, owned) catch return "";
    return owned;
}

/// Refresh the legacy `RegExp` static properties after a successful exec.
/// `captures` starts at group 1, so it maps directly to `$1`..`$9`.
pub fn recordLegacyRegExpState(env: *Types.Environment, input: []const u8, exec: *const ExecResult) void {
    const rt = env.root();
    rt.regexp_static_input = legacyCopy(env, input);
    rt.regexp_static_last_match = legacyCopy(env, input[exec.idx .. exec.idx + exec.len]);
    rt.regexp_static_left_context = legacyCopy(env, input[0..exec.idx]);
    rt.regexp_static_right_context = legacyCopy(env, input[exec.idx + exec.len ..]);

    var last_paren: []const u8 = "";
    var i: usize = 0;
    while (i < rt.regexp_static_captures.len) : (i += 1) {
        if (i < exec.captures.len) {
            const cap = exec.captures[i];
            const text = input[cap.idx .. cap.idx + cap.len];
            rt.regexp_static_captures[i] = legacyCopy(env, text);
            if (cap.len > 0) last_paren = text;
        } else {
            rt.regexp_static_captures[i] = "";
        }
    }
    rt.regexp_static_last_paren = legacyCopy(env, last_paren);
}

fn vmFlagsFrom(f: RegexEngine.Flags) RegexEngine.VmFlags {
    return .{
        .global = f.global,
        .ignore_case = f.ignore_case,
        .multiline = f.multiline,
        .dot_all = f.dot_all,
        .unicode = f.unicode or f.unicode_sets,
        .unicode_sets = f.unicode_sets,
        .sticky = f.sticky,
        .has_indices = f.has_indices,
    };
}

pub fn findMatch(input: []const u8, start: usize, regexp: *Types.RegExpValue) ?struct { idx: usize, len: usize } {
    var re = getOrCompile(regexp) catch return null;

    var state = RegexEngine.ExecState{};
    state.last_index = @as(u32, @intCast(start));
    const flags = RegexEngine.Flags{
        .global = true,
        .ignore_case = regexp.ignore_case,
        .multiline = regexp.multiline,
        .dot_all = regexp.dot_all,
        .unicode = regexp.unicode,
        .unicode_sets = regexp.unicode_sets,
        .sticky = regexp.sticky,
    };
    const vm_flags = vmFlagsFrom(flags);
    var result = re.vm.exec(input, &state, vm_flags) catch return null;
    if (result) |_| {
        var m = &result.?;
        defer m.deinit(regexp.allocator);
        return .{ .idx = m.span.start, .len = m.span.end - m.span.start };
    }
    return null;
}

pub fn execMatchAt(input: []const u8, start: usize, regexp: *Types.RegExpValue) ?ExecResult {
    return execAt(input, start, regexp, false);
}

/// Runs `regexp` at exactly `start` when `anchored` is set (used by split,
/// whose SplitMatcher is sticky), otherwise searches forward.
fn execAt(input: []const u8, start: usize, regexp: *Types.RegExpValue, anchored: bool) ?ExecResult {
    var re = getOrCompile(regexp) catch return null;

    var state = RegexEngine.ExecState{};
    state.last_index = @as(u32, @intCast(start));
    const flags = RegexEngine.Flags{
        .global = !anchored,
        .ignore_case = regexp.ignore_case,
        .multiline = regexp.multiline,
        .dot_all = regexp.dot_all,
        .unicode = regexp.unicode,
        .unicode_sets = regexp.unicode_sets,
        .sticky = anchored or regexp.sticky,
        .has_indices = regexp.has_indices,
    };
    const vm_flags = vmFlagsFrom(flags);
    var result = re.vm.exec(input, &state, vm_flags) catch return null;
    if (result) |_| {
        var m = &result.?;
        const allocator = regexp.allocator;
        const span_start = m.span.start;
        const span_end = m.span.end;
        // Copy captures
        var caps = allocator.alloc(CaptureInfo, m.captures.len) catch {
            m.deinit(allocator);
            return null;
        };
        for (m.captures, 0..) |cap, i| {
            if (cap.span) |s| {
                caps[i] = .{ .idx = s.start, .len = s.end - s.start, .matched = true };
            } else {
                caps[i] = .{ .idx = 0, .len = 0, .matched = false };
            }
        }
        // Copy named captures
        var named: ?[]NamedCaptureInfo = null;
        if (m.named) |nc| {
            named = allocator.alloc(NamedCaptureInfo, nc.len) catch {
                allocator.free(caps);
                m.deinit(allocator);
                return null;
            };
            for (nc, 0..) |n, i| {
                const name_dup = allocator.dupe(u8, n.name) catch {
                    allocator.free(caps);
                    if (named) |n2| allocator.free(n2);
                    m.deinit(allocator);
                    return null;
                };
                if (n.span) |s| {
                    named.?[i] = .{ .name = name_dup, .idx = s.start, .len = s.end - s.start, .matched = true };
                } else {
                    named.?[i] = .{ .name = name_dup, .idx = 0, .len = 0, .matched = false };
                }
            }
        }
        var match_indices: ?[]?CaptureInfo = null;
        if (m.indices != null) {
            const count = 1 + m.captures.len;
            match_indices = allocator.alloc(?CaptureInfo, count) catch {
                allocator.free(caps);
                if (named) |n| {
                    for (n) |nc| allocator.free(nc.name);
                    allocator.free(n);
                }
                m.deinit(allocator);
                return null;
            };
            match_indices.?[0] = CaptureInfo{ .idx = span_start, .len = span_end - span_start, .matched = true };
            for (m.captures, 0..) |cap, j| {
                if (cap.span) |s| {
                    match_indices.?[j + 1] = CaptureInfo{ .idx = s.start, .len = s.end - s.start, .matched = true };
                } else {
                    match_indices.?[j + 1] = null;
                }
            }
        }

        m.deinit(allocator);
        return ExecResult{
            .idx = span_start,
            .len = span_end - span_start,
            .captures = caps,
            .named = named,
            .indices = match_indices,
        };
    }
    return null;
}

pub fn execMatch(input: []const u8, regexp: *Types.RegExpValue) ?ExecResult {
    return execMatchAt(input, 0, regexp);
}

pub fn testMatch(input: []const u8, regexp: *Types.RegExpValue) ?usize {
    var re = getOrCompile(regexp) catch return null;
    const flags = RegexEngine.Flags{
        .global = regexp.global,
        .ignore_case = regexp.ignore_case,
        .multiline = regexp.multiline,
        .dot_all = regexp.dot_all,
        .unicode = regexp.unicode or regexp.unicode_sets,
        .unicode_sets = regexp.unicode_sets,
        .sticky = regexp.sticky,
        .has_indices = regexp.has_indices,
    };
    return if (re.testMatch(input, flags) catch false) 1 else null;
}

/// Returns the RegExp flags string (e.g. "gi" for /pattern/gi).
/// The slice points into the owned flags buffer, not a stack local.
fn flagsString(re: *Types.RegExpValue) []const u8 {
    return re.flags;
}

/// Get a RegExp property value (source, flags, global, lastIndex, etc.)
pub fn getProperty(regexp: *Types.RegExpValue, prop: []const u8) Types.Value {
    if (std.mem.eql(u8, prop, "source")) {
        return .{ .string = regexp.source };
    }
    if (std.mem.eql(u8, prop, "flags")) {
        return .{ .string = flagsString(regexp) };
    }
    if (std.mem.eql(u8, prop, "global")) {
        return .{ .boolean = regexp.global };
    }
    if (std.mem.eql(u8, prop, "ignoreCase")) {
        return .{ .boolean = regexp.ignore_case };
    }
    if (std.mem.eql(u8, prop, "multiline")) {
        return .{ .boolean = regexp.multiline };
    }
    if (std.mem.eql(u8, prop, "dotAll")) {
        return .{ .boolean = regexp.dot_all };
    }
    if (std.mem.eql(u8, prop, "unicode")) {
        return .{ .boolean = regexp.unicode };
    }
    if (std.mem.eql(u8, prop, "unicodeSets")) {
        return .{ .boolean = regexp.unicode_sets };
    }
    if (std.mem.eql(u8, prop, "sticky")) {
        return .{ .boolean = regexp.sticky };
    }
    if (std.mem.eql(u8, prop, "hasIndices")) {
        return .{ .boolean = regexp.has_indices };
    }
    if (std.mem.eql(u8, prop, "lastIndex")) {
        return .{ .integer = @as(i64, @intCast(regexp.lastIndex())) };
    }
    return .{ .void = {} };
}

/// Set a RegExp property (currently only lastIndex is supported)
pub fn setProperty(regexp: *Types.RegExpValue, prop: []const u8, val: Types.Value) !void {
    if (std.mem.eql(u8, prop, "lastIndex")) {
        const idx = switch (val) {
            .integer => |i| @as(u32, @intCast(i)),
            .float => |f| @as(u32, @intFromFloat(f)),
            else => return error.InvalidAssignment,
        };
        regexp.setLastIndex(idx);
        return;
    }
    return error.InvalidAssignment;
}

/// RegExp.prototype.toString() — returns "/source/flags"
pub fn toString(regexp: *Types.RegExpValue, allocator: std.mem.Allocator, env: *Environment) Types.Value {
    const total = 1 + regexp.source.len + 1 + regexp.flags.len;
    const buf = allocator.alloc(u8, total) catch return .{ .string = regexp.source };
    buf[0] = '/';
    @memcpy(buf[1..][0..regexp.source.len], regexp.source);
    buf[1 + regexp.source.len] = '/';
    @memcpy(buf[2 + regexp.source.len ..], regexp.flags);
    env.owned_strings.append(allocator, buf) catch {};
    return .{ .string = buf };
}

/// Build the match array result for regex exec()
fn buildMatchArray(allocator: std.mem.Allocator, env: *Environment, input: []const u8, exec: *const ExecResult) !*Ast.ArrayObject {
    var arr = try Ast.ArrayObject.initExtras(allocator);
    errdefer {
        arr.deinit();
        allocator.destroy(arr);
    }
    // Push full match first
    const full_str = input[exec.idx .. exec.idx + exec.len];
    const full_owned = try allocator.dupe(u8, full_str);
    try env.owned_strings.append(allocator, full_owned);
    try arr.elements.append(allocator, .{ .string = full_owned });

    // Push captures
    for (exec.captures) |cap| {
        if (cap.matched) {
            const cap_str = input[cap.idx .. cap.idx + cap.len];
            const cap_owned = try allocator.dupe(u8, cap_str);
            try env.owned_strings.append(allocator, cap_owned);
            try arr.elements.append(allocator, .{ .string = cap_owned });
        } else {
            try arr.elements.append(allocator, .{ .void = {} });
        }
    }

    // extras: index, input, groups
    try arr.extras.?.properties.put("index", .{ .integer = @as(i64, @intCast(exec.idx)) });
    const input_owned = try allocator.dupe(u8, input);
    try env.owned_strings.append(allocator, input_owned);
    try arr.extras.?.properties.put("input", .{ .string = input_owned });
    try arr.extras.?.properties.put("groups", .{ .void = {} });

    if (exec.named) |nc| {
        if (nc.len > 0) {
            const groups = try Ast.ObjectValue.init(allocator);
            for (nc) |n| {
                const name_owned = try allocator.dupe(u8, n.name);
                try env.owned_strings.append(allocator, name_owned);
                if (n.matched) {
                    const n_str = input[n.idx .. n.idx + n.len];
                    const n_owned = try allocator.dupe(u8, n_str);
                    try env.owned_strings.append(allocator, n_owned);
                    try groups.properties.put(name_owned, .{ .string = n_owned });
                } else {
                    try groups.properties.put(name_owned, .{ .void = {} });
                }
            }
            try env.objects.append(allocator, groups);
            try arr.extras.?.properties.put("groups", .{ .js_object = groups });
        }
    }

    // Build indices array for /d flag
    if (exec.indices) |idxv| {
        const indices_arr = try Ast.ArrayObject.initExtras(allocator);
        try indices_arr.extras.?.properties.put("groups", .{ .void = {} });
        for (idxv) |entry| {
            if (entry) |ei| {
                const inner = try Ast.ArrayObject.init(allocator);
                try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(ei.idx)) });
                try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(ei.idx + ei.len)) });
                try env.arrays.append(allocator, inner);
                try indices_arr.elements.append(allocator, .{ .array = inner });
            } else {
                try indices_arr.elements.append(allocator, .{ .void = {} });
            }
        }
        // Build indices.groups for named captures
        if (exec.named) |nc| {
            if (nc.len > 0) {
                const indices_groups = try Ast.ObjectValue.init(allocator);
                for (nc) |n| {
                    const name_owned = try allocator.dupe(u8, n.name);
                    try env.owned_strings.append(allocator, name_owned);
                    if (n.matched) {
                        const inner = try Ast.ArrayObject.init(allocator);
                        try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(n.idx)) });
                        try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(n.idx + n.len)) });
                        try env.arrays.append(allocator, inner);
                        try indices_groups.properties.put(name_owned, .{ .array = inner });
                    } else {
                        try indices_groups.properties.put(name_owned, .{ .void = {} });
                    }
                }
                try env.objects.append(allocator, indices_groups);
                try indices_arr.extras.?.properties.put("groups", .{ .js_object = indices_groups });
            }
        }
        try env.arrays.append(allocator, indices_arr);
        try arr.extras.?.properties.put("indices", .{ .array = indices_arr });
    }

    try env.arrays.append(allocator, arr);
    return arr;
}

/// Implements RegExp.prototype.test()
pub fn callTest(args: []Types.Value, env: *Environment) anyerror!Types.Value {
    const re_val = args[0];
    const input = if (args.len > 1) switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    } else "";

    // For global/sticky regexps, use lastIndex like exec
    if (re_val.regexp.global or re_val.regexp.sticky) {
        const start = re_val.regexp.lastIndex();
        const result = execMatchAt(input, start, re_val.regexp);
        if (result) |exec| {
            var mutable_exec = exec;
            defer mutable_exec.deinit(env.allocator);
            recordLegacyRegExpState(env, input, &mutable_exec);
            re_val.regexp.setLastIndex(@intCast(mutable_exec.idx + mutable_exec.len));
            return .{ .boolean = true };
        } else {
            re_val.regexp.setLastIndex(@as(u32, 0));
            return .{ .boolean = false };
        }
    }

    if (execMatchAt(input, 0, re_val.regexp)) |exec| {
        var mutable_exec = exec;
        defer mutable_exec.deinit(env.allocator);
        recordLegacyRegExpState(env, input, &mutable_exec);
        return .{ .boolean = true };
    }
    return .{ .boolean = false };
}

/// Implements RegExp.prototype.exec()
pub fn callExec(args: []Types.Value, env: *Environment) anyerror!Types.Value {
    const re_val = args[0];
    const input = if (args.len > 1) switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    } else "";

    // Per JS spec: non-global, non-sticky exec ignores lastIndex
    const use_lastindex = re_val.regexp.global or re_val.regexp.sticky;
    const start = if (use_lastindex) re_val.regexp.lastIndex() else 0;
    const result = execMatchAt(input, start, re_val.regexp);
    if (result) |exec| {
        var mutable_exec = exec;
        defer mutable_exec.deinit(env.allocator);
        recordLegacyRegExpState(env, input, &mutable_exec);
        // Update lastIndex for global/sticky regexps
        if (use_lastindex) {
            re_val.regexp.setLastIndex(@intCast(mutable_exec.idx + mutable_exec.len));
        }
        const arr = try buildMatchArray(env.allocator, env, input, &mutable_exec);
        return .{ .array = arr };
    }
    // No match: reset lastIndex for global/sticky
    if (use_lastindex) {
        re_val.regexp.setLastIndex(@as(u32, 0));
    }
    return .{ .null = {} };
}

// --- BuiltinFn wrappers for registration as prototype methods ---

/// Wrapper that matches Types.BuiltinFn signature for RegExp.prototype.test
fn RegExpTest(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return .{ .value = callTest(args, env) catch return .{ .value = .{ .void = {} } } };
}

/// Wrapper that matches Types.BuiltinFn signature for RegExp.prototype.exec
fn RegExpExec(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    return .{ .value = callExec(args, env) catch return .{ .value = .{ .null = {} } } };
}

/// Wrapper that matches Types.BuiltinFn signature for RegExp.prototype.toString
fn RegExpToString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .regexp) {
        return .{ .value = .{ .string = "/(?:)/" } };
    }
    return .{ .value = toString(args[0].regexp, env.allocator, env) };
}

/// RegExp.prototype[@@match](string)
/// For non-global: returns exec match array or null.
/// For global: finds all matches, returns array of matched strings or null.
pub fn RegExpMatch(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .regexp) return .{ .value = .{ .null = {} } };
    const re = args[0].regexp;
    const input = switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    };

    if (re.global) {
        // Global match: find all matches, collect full match strings
        const results = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .null = {} } };
        env.arrays.append(env.allocator, results) catch return .{ .value = .{ .null = {} } };
        var pos: usize = 0;
        while (pos <= input.len) {
            if (findMatch(input, pos, re)) |match| {
                const matched = input[match.idx .. match.idx + match.len];
                const owned = env.allocator.dupe(u8, matched) catch return .{ .value = .{ .null = {} } };
                env.owned_strings.append(env.allocator, owned) catch return .{ .value = .{ .null = {} } };
                results.elements.append(env.allocator, .{ .string = owned }) catch return .{ .value = .{ .null = {} } };
                if (match.len == 0) {
                    if (match.idx >= input.len) break;
                    pos = match.idx + 1;
                } else {
                    pos = match.idx + match.len;
                }
            } else {
                break;
            }
        }
        if (results.elements.items.len == 0) return .{ .value = .{ .null = {} } };
        return .{ .value = .{ .array = results } };
    }

    // Non-global: same as exec
    if (execMatch(input, re)) |exec| {
        var mutable_exec = exec;
        defer mutable_exec.deinit(env.allocator);
        recordLegacyRegExpState(env, input, &mutable_exec);
        const arr = buildMatchArray(env.allocator, env, input, &mutable_exec) catch return .{ .value = .{ .null = {} } };
        return .{ .value = .{ .array = arr } };
    }
    return .{ .value = .{ .null = {} } };
}

/// `String.prototype.replace` with a callable replacement: invoke it with
/// (match, ...captures, offset, input, groups) and append its ToString result.
fn replaceWithCallback(re: *Types.RegExpValue, input: []const u8, cb: Types.Value, env: *Types.Environment) Types.BuiltinResult {
    var buf = std.ArrayList(u8).initCapacity(env.allocator, input.len) catch return .{ .value = .{ .string = "" } };
    defer buf.deinit(env.allocator);
    var pos: usize = 0;
    while (pos <= input.len) {
        var exec = execMatchAt(input, pos, re) orelse {
            buf.appendSlice(env.allocator, input[pos..]) catch return .{ .value = .{ .string = "" } };
            break;
        };
        defer exec.deinit(env.allocator);
        buf.appendSlice(env.allocator, input[pos..exec.idx]) catch return .{ .value = .{ .string = "" } };
        const match_arr = buildMatchArray(env.allocator, env, input, &exec) catch return .{ .value = .{ .string = "" } };
        var cb_args = std.ArrayList(Types.Value).initCapacity(env.allocator, match_arr.elements.items.len + 3) catch return .{ .value = .{ .string = "" } };
        defer cb_args.deinit(env.allocator);
        for (match_arr.elements.items) |element| cb_args.append(env.allocator, element) catch return .{ .value = .{ .string = "" } };
        cb_args.append(env.allocator, .{ .integer = @as(i64, @intCast(exec.idx)) }) catch return .{ .value = .{ .string = "" } };
        cb_args.append(env.allocator, .{ .string = input }) catch return .{ .value = .{ .string = "" } };
        const groups: Types.Value = if (match_arr.extras) |extras| extras.properties.get("groups") orelse .{ .void = {} } else .{ .void = {} };
        cb_args.append(env.allocator, groups) catch return .{ .value = .{ .string = "" } };
        const replaced = callFunctionValue(cb, cb_args.items, env, .{ .void = {} }) catch return .{ .value = .{ .void = {} } };
        coercion.appendToString(env.allocator, &buf, replaced) catch return .{ .value = .{ .string = "" } };
        pos = exec.idx + exec.len;
        if (!re.global) {
            buf.appendSlice(env.allocator, input[pos..]) catch return .{ .value = .{ .string = "" } };
            break;
        }
        if (exec.len == 0) {
            if (pos >= input.len) break;
            buf.append(env.allocator, input[pos]) catch return .{ .value = .{ .string = "" } };
            pos += 1;
        }
    }
    const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .string = "" } };
    env.owned_strings.append(env.allocator, result) catch {};
    return .{ .value = .{ .string = result } };
}

fn appendNamedReplacement(allocator: std.mem.Allocator, buf: *std.ArrayList(u8), input: []const u8, exec: *const ExecResult, name: []const u8) void {
    if (exec.named) |named| {
        for (named) |nc| {
            if (std.mem.eql(u8, nc.name, name)) {
                if (nc.len > 0) buf.appendSlice(allocator, input[nc.idx .. nc.idx + nc.len]) catch {};
                return;
            }
        }
    }
}

/// RegExp.prototype[@@replace](string, replacement)
pub fn RegExpReplace(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .regexp) return .{ .value = .{ .string = "" } };
    const re = args[0].regexp;
    const input = switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    };
    const replacement = if (args.len >= 3) switch (args[2]) {
        .string => |r| r,
        else => "",
    } else "";

    if (args.len >= 3 and (args[2] == .function or args[2] == .closure)) {
        return replaceWithCallback(re, input, args[2], env);
    }

    // Simple replacement (no capture refs) can use findMatch
    // Capture refs need execMatch
    const has_refs = std.mem.indexOf(u8, replacement, "$") != null;

    if (re.global) {
        var buf = std.ArrayList(u8).initCapacity(env.allocator, input.len) catch return .{ .value = .{ .string = "" } };
        var pos: usize = 0;
        while (pos <= input.len) {
            if (has_refs) {
                if (execMatchAt(input, pos, re)) |exec| {
                    var mutable_exec = exec;
                    defer mutable_exec.deinit(env.allocator);
                    buf.appendSlice(env.allocator, input[pos..mutable_exec.idx]) catch {};
                    // Expand $ refs
                    var ri: usize = 0;
                    while (ri < replacement.len) {
                        if (replacement[ri] == '$' and ri + 1 < replacement.len) {
                            const next = replacement[ri + 1];
                            if (next == '$') { buf.append(env.allocator, '$') catch {}; ri += 2; }
                            else if (next == '&') { buf.appendSlice(env.allocator, input[mutable_exec.idx..mutable_exec.idx + mutable_exec.len]) catch {}; ri += 2; }
                            else if (next == '`') { buf.appendSlice(env.allocator, input[0..mutable_exec.idx]) catch {}; ri += 2; }
                            else if (next == '\'') { buf.appendSlice(env.allocator, input[mutable_exec.idx + mutable_exec.len ..]) catch {}; ri += 2; }
                            else if (next == '<') {
                                if (std.mem.indexOfScalar(u8, replacement[ri + 2 ..], '>')) |rel| {
                                    appendNamedReplacement(env.allocator, &buf, input, &mutable_exec, replacement[ri + 2 .. ri + 2 + rel]);
                                    ri += 2 + rel + 1;
                                } else { buf.append(env.allocator, replacement[ri]) catch {}; ri += 1; }
                            }
                            else if (std.ascii.isDigit(next)) {
                                var num: usize = next - '0';
                                ri += 2;
                                while (ri < replacement.len and std.ascii.isDigit(replacement[ri])) {
                                    num = num * 10 + (replacement[ri] - '0');
                                    ri += 1;
                                }
                                if (num > 0 and num - 1 < mutable_exec.captures.len) {
                                    const cap = mutable_exec.captures[num - 1];
                                    if (cap.len > 0) buf.appendSlice(env.allocator, input[cap.idx..cap.idx + cap.len]) catch {};
                                }
                            } else { buf.append(env.allocator, replacement[ri]) catch {}; ri += 1; }
                        } else { buf.append(env.allocator, replacement[ri]) catch {}; ri += 1; }
                    }
                    pos = mutable_exec.idx + mutable_exec.len;
                    if (mutable_exec.len == 0) {
                        if (mutable_exec.idx >= input.len) break;
                        buf.append(env.allocator, input[mutable_exec.idx]) catch {};
                        pos = mutable_exec.idx + 1;
                    }
                } else {
                    buf.appendSlice(env.allocator, input[pos..]) catch {};
                    break;
                }
            } else {
                if (findMatch(input, pos, re)) |match| {
                    buf.appendSlice(env.allocator, input[pos..match.idx]) catch {};
                    buf.appendSlice(env.allocator, replacement) catch {};
                    pos = match.idx + match.len;
                    if (match.len == 0) {
                        if (match.idx >= input.len) break;
                        buf.append(env.allocator, input[match.idx]) catch {};
                        pos = match.idx + 1;
                    }
                } else {
                    buf.appendSlice(env.allocator, input[pos..]) catch {};
                    break;
                }
            }
        }
        const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .string = "" } };
        env.owned_strings.append(env.allocator, result) catch {};
        return .{ .value = .{ .string = result } };
    } else {
        // Non-global: replace first match
        if (has_refs) {
            if (execMatchAt(input, 0, re)) |exec| {
                var mutable_exec = exec;
                defer mutable_exec.deinit(env.allocator);
                var buf = std.ArrayList(u8).initCapacity(env.allocator, input.len) catch return .{ .value = .{ .string = "" } };
                buf.appendSlice(env.allocator, input[0..mutable_exec.idx]) catch {};
                // Expand $ refs
                var ri: usize = 0;
                while (ri < replacement.len) {
                    if (replacement[ri] == '$' and ri + 1 < replacement.len) {
                        const next = replacement[ri + 1];
                        if (next == '$') { buf.append(env.allocator, '$') catch {}; ri += 2; }
                        else if (next == '&') { buf.appendSlice(env.allocator, input[mutable_exec.idx..mutable_exec.idx + mutable_exec.len]) catch {}; ri += 2; }
                        else if (next == '`') { buf.appendSlice(env.allocator, input[0..mutable_exec.idx]) catch {}; ri += 2; }
                        else if (next == '\'') { buf.appendSlice(env.allocator, input[mutable_exec.idx + mutable_exec.len ..]) catch {}; ri += 2; }
                        else if (next == '<') {
                            if (std.mem.indexOfScalar(u8, replacement[ri + 2 ..], '>')) |rel| {
                                appendNamedReplacement(env.allocator, &buf, input, &mutable_exec, replacement[ri + 2 .. ri + 2 + rel]);
                                ri += 2 + rel + 1;
                            } else { buf.append(env.allocator, replacement[ri]) catch {}; ri += 1; }
                        }
                        else if (std.ascii.isDigit(next)) {
                            var num: usize = next - '0';
                            ri += 2;
                            while (ri < replacement.len and std.ascii.isDigit(replacement[ri])) {
                                num = num * 10 + (replacement[ri] - '0');
                                ri += 1;
                            }
                            if (num > 0 and num - 1 < mutable_exec.captures.len) {
                                const cap = mutable_exec.captures[num - 1];
                                if (cap.len > 0) buf.appendSlice(env.allocator, input[cap.idx..cap.idx + cap.len]) catch {};
                            }
                        } else { buf.append(env.allocator, replacement[ri]) catch {}; ri += 1; }
                    } else { buf.append(env.allocator, replacement[ri]) catch {}; ri += 1; }
                }
                buf.appendSlice(env.allocator, input[mutable_exec.idx + mutable_exec.len ..]) catch {};
                const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .string = "" } };
                env.owned_strings.append(env.allocator, result) catch {};
                return .{ .value = .{ .string = result } };
            }
            const result = env.allocator.dupe(u8, input) catch return .{ .value = .{ .string = "" } };
            env.owned_strings.append(env.allocator, result) catch {};
            return .{ .value = .{ .string = result } };
        } else {
            if (findMatch(input, 0, re)) |match| {
                var buf = std.ArrayList(u8).initCapacity(env.allocator, input.len) catch return .{ .value = .{ .string = "" } };
                buf.appendSlice(env.allocator, input[0..match.idx]) catch {};
                buf.appendSlice(env.allocator, replacement) catch {};
                buf.appendSlice(env.allocator, input[match.idx + match.len ..]) catch {};
                const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .string = "" } };
                env.owned_strings.append(env.allocator, result) catch {};
                return .{ .value = .{ .string = result } };
            }
            const result = env.allocator.dupe(u8, input) catch return .{ .value = .{ .string = "" } };
            env.owned_strings.append(env.allocator, result) catch {};
            return .{ .value = .{ .string = result } };
        }
    }
}

/// RegExp.prototype[@@search](string) — returns index of first match or -1
pub fn RegExpSearch(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    if (args.len < 2 or args[0] != .regexp) return .{ .value = .{ .integer = -1 } };
    const re = args[0].regexp;
    const input = switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    };

    if (findMatch(input, 0, re)) |match| {
        return .{ .value = .{ .integer = @as(i64, @intCast(match.idx)) } };
    }
    return .{ .value = .{ .integer = -1 } };
}

/// RegExp.prototype[@@split](string, limit) — splits string by regex matches
pub fn RegExpSplit(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .regexp) return .{ .value = .{ .void = {} } };
    const re = args[0].regexp;
    const input = switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    };

    const limit: ?usize = if (args.len >= 3) switch (args[2]) {
        .integer => |i| if (i < 0) null else @as(usize, @intCast(i)),
        .float => |f| if (f < 0) null else @as(usize, @intCast(@as(i64, @intFromFloat(f)))),
        .void, .null => null,
        else => null,
    } else null;

    const arr = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch return .{ .value = .{ .void = {} } };

    if (re.pattern.len == 0) {
        // Empty regex: split into characters
        if (input.len == 0) {
            return .{ .value = .{ .array = arr } };
        } else {
            for (input, 0..) |_, i| {
                if (limit) |lim| { if (arr.elements.items.len >= lim) break; }
                const char = input[i .. i + 1];
                const owned = env.allocator.dupe(u8, char) catch return .{ .value = .{ .array = arr } };
                env.owned_strings.append(env.allocator, owned) catch {};
                arr.elements.append(env.allocator, .{ .string = owned }) catch {};
            }
        }
        return .{ .value = .{ .array = arr } };
    }

    // ES 22.2.6.14 step 11: on an empty string, a matching separator yields
    // an empty array; a non-matching one yields [""].
    if (input.len == 0) {
        if (execAt(input, 0, re, false)) |match0| {
            var m = match0;
            m.deinit(env.allocator);
            return .{ .value = .{ .array = arr } };
        }
        if (limit == null or limit.? > 0) _ = appendSplitPart(env, arr, "");
        return .{ .value = .{ .array = arr } };
    }

    var p: usize = 0;
    var q: usize = 0;
    while (q < input.len) {
        var match = execAt(input, q, re, true) orelse {
            q += 1;
            continue;
        };
        defer match.deinit(env.allocator);
        const e = @min(q + match.len, input.len);
        if (e == p) {
            // Empty match at the current split position: advance the search.
            q += 1;
            continue;
        }
        // Segment before the match.
        if (limit) |lim| {
            if (arr.elements.items.len >= lim) break;
        }
        if (!appendSplitPart(env, arr, input[p..q])) return .{ .value = .{ .array = arr } };
        // Capturing groups are inserted after the segment (ES 22.1.3.23).
        var limit_hit = false;
        for (match.captures) |cap| {
            if (limit) |lim| {
                if (arr.elements.items.len >= lim) {
                    limit_hit = true;
                    break;
                }
            }
            if (cap.matched) {
                if (!appendSplitPart(env, arr, input[cap.idx .. cap.idx + cap.len])) {
                    return .{ .value = .{ .array = arr } };
                }
            } else {
                arr.elements.append(env.allocator, .{ .void = {} }) catch {};
            }
        }
        if (limit_hit) return .{ .value = .{ .array = arr } };
        p = e;
        q = p;
    }
    if (input.len != 0) {
        if (limit == null or arr.elements.items.len < limit.?) {
            _ = appendSplitPart(env, arr, input[p..]);
        }
    }

    return .{ .value = .{ .array = arr } };
}

fn appendSplitPart(env: *Types.Environment, arr: *Ast.ArrayObject, s: []const u8) bool {
    const owned = env.allocator.dupe(u8, s) catch return false;
    env.owned_strings.append(env.allocator, owned) catch {
        env.allocator.free(owned);
        return false;
    };
    arr.elements.append(env.allocator, .{ .string = owned }) catch return false;
    return true;
}

/// RegExp.prototype[@@matchAll](string) — returns an iterator over all matches
/// Each match is a full exec-style array with captures, index, input, and groups.
pub fn RegExpMatchAll(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .regexp) return .{ .value = .{ .void = {} } };
    const re = args[0].regexp;
    if (!re.global) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "String.prototype.matchAll called with a non-global RegExp argument" });
        return .{ .value = .{ .void = {} } };
    }
    const input = switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    };

    const results = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, results) catch return .{ .value = .{ .void = {} } };

    var pos: usize = 0;
    while (pos <= input.len) {
        if (execMatchAt(input, pos, re)) |match| {
            var mutable_exec = match;
            defer mutable_exec.deinit(env.allocator);
            const match_arr = buildMatchArray(env.allocator, env, input, &mutable_exec) catch return .{ .value = .{ .void = {} } };
            results.elements.append(env.allocator, .{ .array = match_arr }) catch return .{ .value = .{ .void = {} } };
            pos = mutable_exec.idx + mutable_exec.len;
            if (mutable_exec.len == 0) {
                pos += 1;
            }
        } else {
            break;
        }
    }

    var iter = Ast.ArrayIterator.initValues(env.allocator, results) catch return .{ .value = .{ .void = {} } };
    env.iterators.append(env.allocator, iter) catch {
        iter.deinit();
        return .{ .value = .{ .void = {} } };
    };
    return .{ .value = .{ .iterator = iter } };
}

fn isRegExpEscapeSpace(cp: u21) bool {
    return switch (cp) {
        ' ', '\t', '\n', 0x0B, 0x0C, '\r',
        0x00A0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => true,
        else => false,
    };
}

/// `RegExp.escape(string)` (ES2025): makes a string safe to embed in a
/// RegExp pattern.
fn RegExpEscape(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .string) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "input argument must be a string" });
        return .{ .value = .{ .void = {} } };
    }
    const input = args[0].string;
    const allocator = env.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var first = true;
    var i: usize = 0;
    while (i < input.len) {
        const len = std.unicode.utf8ByteSequenceLength(input[i]) catch 1;
        const cp: u21 = if (len > 1 and i + len <= input.len)
            std.unicode.utf8Decode(input[i..][0..len]) catch input[i]
        else
            input[i];
        var buf: [8]u8 = undefined;
        switch (cp) {
            '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/' => {
                out.append(allocator, '\\') catch {};
                out.append(allocator, @intCast(cp)) catch {};
            },
            '\n' => out.appendSlice(allocator, "\\n") catch {},
            '\r' => out.appendSlice(allocator, "\\r") catch {},
            '\t' => out.appendSlice(allocator, "\\t") catch {},
            0x0B => out.appendSlice(allocator, "\\v") catch {},
            0x0C => out.appendSlice(allocator, "\\f") catch {},
            else => {
                const ascii: u8 = if (cp < 128) @intCast(cp) else 0;
                if (first and cp < 128 and std.ascii.isAlphanumeric(ascii)) {
                    out.appendSlice(allocator, std.fmt.bufPrint(&buf, "\\x{x:0>2}", .{cp}) catch "") catch {};
                } else if (cp < 128 and (std.ascii.isAlphanumeric(ascii) or ascii == '_')) {
                    out.append(allocator, ascii) catch {};
                } else if (isRegExpEscapeSpace(cp)) {
                    if (cp <= 0xFF) {
                        out.appendSlice(allocator, std.fmt.bufPrint(&buf, "\\x{x:0>2}", .{cp}) catch "") catch {};
                    } else {
                        out.appendSlice(allocator, std.fmt.bufPrint(&buf, "\\u{x:0>4}", .{cp}) catch "") catch {};
                    }
                } else if (cp < 128) {
                    out.appendSlice(allocator, std.fmt.bufPrint(&buf, "\\x{x:0>2}", .{cp}) catch "") catch {};
                } else {
                    out.appendSlice(allocator, input[i .. i + len]) catch {};
                }
            },
        }
        first = false;
        i += len;
    }
    const owned = out.toOwnedSlice(allocator) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(allocator, owned) catch {};
    return .{ .value = .{ .string = owned } };
}

const REGEXP_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "test", .func = RegExpTest },
    .{ .name = "exec", .func = RegExpExec },
    .{ .name = "toString", .func = RegExpToString },
    .{ .name = "@@match", .func = RegExpMatch },
    .{ .name = "@@matchAll", .func = RegExpMatchAll },
    .{ .name = "@@replace", .func = RegExpReplace },
    .{ .name = "@@search", .func = RegExpSearch },
    .{ .name = "@@split", .func = RegExpSplit },
};

pub const REGEXP_OBJECT = Types.BuiltinObjectImpl{
    .name = "RegExp",
    .methods = &REGEXP_METHODS,
    .statics = &[_]Types.BuiltinMethod{
        .{ .name = "escape", .func = RegExpEscape },
    },
};

const testing = std.testing;

test "inline modifiers apply globally and scoped" {
    const global_i = try Types.RegExpValue.init(testing.allocator, "(?i)abc", "");
    defer global_i.deinit();
    try testing.expect(testMatch("ABC", global_i) != null);
    try testing.expect(testMatch("AbC", global_i) != null);
    try testing.expect(testMatch("abd", global_i) == null);

    const scoped = try Types.RegExpValue.init(testing.allocator, "(?i:a)b", "");
    defer scoped.deinit();
    try testing.expect(testMatch("Ab", scoped) != null);
    try testing.expect(testMatch("AB", scoped) == null);

    const toggle = try Types.RegExpValue.init(testing.allocator, "(?i)a(?-i)b", "");
    defer toggle.deinit();
    try testing.expect(testMatch("Ab", toggle) != null);
    try testing.expect(testMatch("AB", toggle) == null);
}

test "inline dotall and multiline modifiers" {
    const dotall = try Types.RegExpValue.init(testing.allocator, "(?s)a.b", "");
    defer dotall.deinit();
    try testing.expect(testMatch("a\nb", dotall) != null);

    const no_dotall = try Types.RegExpValue.init(testing.allocator, "(?s:a.b)(?-s:c.d)", "");
    defer no_dotall.deinit();
    try testing.expect(testMatch("a\nbcxd", no_dotall) != null);

    const multiline = try Types.RegExpValue.init(testing.allocator, "(?m)^b$", "");
    defer multiline.deinit();
    try testing.expect(testMatch("a\nb\nc", multiline) != null);
}

test "empty participating captures stay matched" {
    const re = try Types.RegExpValue.init(testing.allocator, "(a*)b", "");
    defer re.deinit();

    var result = execMatchAt("b", 0, re).?;
    defer result.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), result.captures.len);
    try testing.expect(result.captures[0].matched);
    try testing.expectEqual(@as(usize, 0), result.captures[0].len);
}

test "empty repeats terminate and empty classes behave" {
    const empty_repeat = try Types.RegExpValue.init(testing.allocator, "(a?)*", "");
    defer empty_repeat.deinit();
    var repeat_result = execMatchAt("b", 0, empty_repeat).?;
    defer repeat_result.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), repeat_result.len);

    const empty_class = try Types.RegExpValue.init(testing.allocator, "[]", "");
    defer empty_class.deinit();
    try testing.expect(testMatch("a", empty_class) == null);

    const negated_empty = try Types.RegExpValue.init(testing.allocator, "[^]", "");
    defer negated_empty.deinit();
    try testing.expect(testMatch("\n", negated_empty) != null);
}

test "dollar matches before final newline and empty backrefs match" {
    const dollar = try Types.RegExpValue.init(testing.allocator, "foo$", "");
    defer dollar.deinit();
    try testing.expect(testMatch("foo\n", dollar) != null);
    try testing.expect(testMatch("foo\r\n", dollar) != null);
    try testing.expect(testMatch("foo\nbar", dollar) == null);

    const backref = try Types.RegExpValue.init(testing.allocator, "(a)?b\\1", "");
    defer backref.deinit();
    try testing.expect(testMatch("b", backref) != null);
    try testing.expect(testMatch("ab", backref) != null);
    try testing.expect(testMatch("ac", backref) == null);
}

test "unicode sets intersection and unicodeSets property" {
    const re = try Types.RegExpValue.init(testing.allocator, "[\\p{ASCII}&&\\p{Letter}]", "v");
    defer re.deinit();

    try testing.expect(re.unicode_sets);
    try testing.expect(!re.unicode);
    try testing.expect(testMatch("a", re) != null);
    try testing.expect(testMatch("1", re) == null);
    try testing.expect(testMatch("α", re) == null);
}

test "unicode sets difference and q strings" {
    const diff = try Types.RegExpValue.init(testing.allocator, "[\\p{Letter}--\\p{ASCII}]", "v");
    defer diff.deinit();
    try testing.expect(testMatch("a", diff) == null);
    try testing.expect(testMatch("α", diff) != null);

    const q = try Types.RegExpValue.init(testing.allocator, "[\\q{a|b}]", "v");
    defer q.deinit();
    try testing.expect(testMatch("a", q) != null);
    try testing.expect(testMatch("b", q) != null);
    try testing.expect(testMatch("c", q) == null);
}

test "unicode sets nested union" {
    const re = try Types.RegExpValue.init(testing.allocator, "[[\\p{ASCII}&&\\p{Letter}]\\p{Nd}]", "v");
    defer re.deinit();
    try testing.expect(testMatch("a", re) != null);
    try testing.expect(testMatch("1", re) != null);
    try testing.expect(testMatch(" ", re) == null);
}

