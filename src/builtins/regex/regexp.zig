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

fn isAccessorMarker(v: Types.Value) bool {
    if (v != .js_object) return false;
    const tag = v.js_object.slotGet("@@native") orelse return false;
    return tag == .string and std.mem.eql(u8, tag.string, "Accessor");
}

fn accessorPartOf(v: Types.Value, part: []const u8) ?Types.Value {
    if (!isAccessorMarker(v)) return null;
    // Installed prototype accessors store an explicit undefined for the
    // missing half; treat that as absent.
    const part_val = v.js_object.properties.get(part) orelse return null;
    if (part_val == .void) return null;
    return part_val;
}

/// Lazily create the own-property store of a RegExp value. Owned by the
/// value (freed in RegExpValue.deinit), like ArrayObject.extras.
pub fn ensureExtras(env: *Environment, regexp: *Types.RegExpValue) ?*Ast.ObjectValue {
    if (regexp.extras) |e| return e;
    const extras = Ast.ObjectValue.init(regexp.allocator) catch return null;
    _ = env;
    regexp.extras = extras;
    return extras;
}

/// Own-property test: `lastIndex` always, plus anything in extras.
pub fn hasOwn(regexp: *Types.RegExpValue, prop: []const u8) bool {
    if (std.mem.eql(u8, prop, "lastIndex")) return true;
    if (regexp.extras) |e| return e.properties.contains(prop);
    return false;
}

/// Read an own property (extras only), invoking accessors. Null when the
/// property is not own. JS getter throws propagate as error.Thrown.
pub fn getOwnPropertyEnv(env: *Environment, regexp: *Types.RegExpValue, prop: []const u8) !?Types.Value {
    const extras = regexp.extras orelse return null;
    const v = extras.properties.get(prop) orelse return null;
    if (accessorPartOf(v, "get")) |getter| {
        if (getter == .js_object or getter == .function or getter == .closure) {
            return try callFunctionValue(getter, &[_]Types.Value{}, env, .{ .regexp = regexp });
        }
        return .{ .void = {} };
    }
    if (isAccessorMarker(v)) return .{ .void = {} };
    return v;
}

fn isSlotAccessorName(prop: []const u8) bool {
    return std.mem.eql(u8, prop, "source") or std.mem.eql(u8, prop, "flags") or
        std.mem.eql(u8, prop, "global") or std.mem.eql(u8, prop, "ignoreCase") or
        std.mem.eql(u8, prop, "multiline") or std.mem.eql(u8, prop, "dotAll") or
        std.mem.eql(u8, prop, "unicode") or std.mem.eql(u8, prop, "unicodeSets") or
        std.mem.eql(u8, prop, "sticky") or std.mem.eql(u8, prop, "hasIndices");
}

/// Whether a resolved property value is the intrinsic RegExp.prototype
/// method stub for `method` (vs a user-defined override found earlier
/// in the effective prototype chain).
pub fn isBuiltinMethodStub(v: Types.Value, method: []const u8) bool {
    if (v != .js_object) return false;
    const bn = v.js_object.slotGet("@@builtin") orelse return false;
    const mn = v.js_object.slotGet("@@method") orelse return false;
    return bn == .string and std.mem.eql(u8, bn.string, "RegExp") and mn == .string and std.mem.eql(u8, mn.string, method);
}

/// Effective [[Prototype]] of a RegExp value: a user-installed prototype
/// (RegExp subclass instances, Object.setPrototypeOf) wins over the
/// intrinsic RegExp.prototype.
pub fn effectivePrototype(env: *Environment, regexp: *Types.RegExpValue) ?*Ast.ObjectValue {
    if (regexp.prototype_set) return regexp.prototype;
    return env.getBuiltinPrototype("RegExp");
}

/// Full [[Get]] for a RegExp value: own properties (extras) first, then
/// the internal slots behind the RegExp.prototype accessors (`flags`
/// composes from the individual flags, as the spec getter does), then
/// the prototype chain. JS throws from getters propagate.
pub fn getPropertyEnv(env: *Environment, regexp: *Types.RegExpValue, prop: []const u8) !Types.Value {
    if (try getOwnPropertyEnv(env, regexp, prop)) |v| return v;
    if (std.mem.eql(u8, prop, "lastIndex")) return getProperty(regexp, prop);
    if (isSlotAccessorName(prop)) {
        if (std.mem.eql(u8, prop, "flags")) {
            var flags_args = [_]Types.Value{.{ .regexp = regexp }};
            const r = getFlagsAccessor(flags_args[0..], env);
            return switch (r) {
                .value => |v| v,
                .void => .{ .void = {} },
            };
        }
        return getProperty(regexp, prop);
    }
    var cur: ?*Ast.ObjectValue = effectivePrototype(env, regexp);
    while (cur) |o| {
        if (o.properties.get(prop)) |v| {
            if (accessorPartOf(v, "get")) |getter| {
                if (getter == .js_object or getter == .function or getter == .closure) {
                    return try callFunctionValue(getter, &[_]Types.Value{}, env, .{ .regexp = regexp });
                }
                return .{ .void = {} };
            }
            if (isAccessorMarker(v)) return .{ .void = {} };
            return v;
        }
        cur = o.prototype;
    }
    return .{ .void = {} };
}

/// OrdinarySet for a RegExp value. Returns false when the assignment
/// must fail (getter-only accessor, non-writable own data, or
/// non-extensible); sloppy-mode callers ignore that, strict callers
/// turn it into a TypeError. Setter throws propagate.
pub fn setPropertyEnv(env: *Environment, regexp: *Types.RegExpValue, prop: []const u8, val: Types.Value) !bool {
    if (std.mem.eql(u8, prop, "lastIndex")) {
        if (!regexp.last_index_writable) return false;
        try setProperty(regexp, prop, val);
        return true;
    }
    if (regexp.extras) |extras| {
        if (extras.properties.get(prop)) |existing| {
            if (accessorPartOf(existing, "set")) |setter| {
                if (setter == .js_object or setter == .function or setter == .closure) {
                    var setter_args = [_]Types.Value{val};
                    _ = try callFunctionValue(setter, setter_args[0..], env, .{ .regexp = regexp });
                }
                return true;
            }
            if (isAccessorMarker(existing)) return false;
            if (!extras.descriptorOf(prop).writable) return false;
            extras.properties.put(prop, val) catch return false;
            return true;
        }
    }
    // Setter/getter-only accessor anywhere on the prototype chain wins
    // over creating an own property.
    var cur: ?*Ast.ObjectValue = effectivePrototype(env, regexp);
    while (cur) |o| {
        if (o.properties.get(prop)) |v| {
            if (accessorPartOf(v, "set")) |setter| {
                if (setter == .js_object or setter == .function or setter == .closure) {
                    var setter_args = [_]Types.Value{val};
                    _ = try callFunctionValue(setter, setter_args[0..], env, .{ .regexp = regexp });
                }
                return true;
            }
            if (isAccessorMarker(v)) return false;
            break; // data property on the prototype: shadow with own below
        }
        cur = o.prototype;
    }
    const extras = ensureExtras(env, regexp) orelse return false;
    if (!extras.extensible) return false;
    if (isSlotAccessorName(prop)) return false; // unreachable: prototype accessors found above
    extras.properties.put(prop, val) catch return false;
    return true;
}

/// Get a RegExp property value (source, flags, global, lastIndex, etc.).
/// Pure slot read: own data properties in extras shadow the slots, but
/// own accessors cannot be invoked without an environment (callers that
/// need spec [[Get]] semantics use getPropertyEnv).
pub fn getProperty(regexp: *Types.RegExpValue, prop: []const u8) Types.Value {
    if (regexp.extras) |extras| {
        if (extras.properties.get(prop)) |v| {
            if (!isAccessorMarker(v)) return v;
            if (!isSlotAccessorName(prop) and !std.mem.eql(u8, prop, "lastIndex")) return .{ .void = {} };
        }
    }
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
        // The user-visible value is whatever was last assigned (or the
        // numeric index written by exec); conversion happens in exec.
        return regexp.last_index_raw;
    }
    return .{ .void = {} };
}

/// Set a RegExp property (currently only lastIndex is supported).
/// The assigned value is coerced with ToNumber and stored raw; exec
/// applies ToLength when reading it back.
pub fn setProperty(regexp: *Types.RegExpValue, prop: []const u8, val: Types.Value) !void {
    if (std.mem.eql(u8, prop, "lastIndex")) {
        const num: f64 = switch (val) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            .boolean => |b| if (b) @as(f64, 1) else 0,
            .null => 0,
            .void => std.math.nan(f64),
            .string => |s| blk: {
                const trimmed = std.mem.trim(u8, s, " \t\r\n\x0b\x0c\u{00a0}");
                if (trimmed.len == 0) break :blk @as(f64, 0);
                if (std.mem.startsWith(u8, trimmed, "0x") or std.mem.startsWith(u8, trimmed, "0X")) {
                    break :blk @floatFromInt(std.fmt.parseInt(i64, trimmed[2..], 16) catch break :blk std.math.nan(f64));
                }
                break :blk std.fmt.parseFloat(f64, trimmed) catch std.math.nan(f64);
            },
            .big_int => std.math.nan(f64),
            else => std.math.nan(f64),
        };
        regexp.last_index = num;
        regexp.last_index_raw = val;
        return;
    }
    // Pure-context write (no environment to invoke a setter with):
    // store as own data unless an own accessor shadows the name.
    if (regexp.extras) |extras| {
        if (extras.properties.get(prop)) |existing| {
            if (isAccessorMarker(existing)) return error.InvalidAssignment;
            if (!extras.descriptorOf(prop).writable) return error.InvalidAssignment;
        }
    }
    const extras = regexp.extras orelse blk: {
        const created = Ast.ObjectValue.init(regexp.allocator) catch return error.InvalidAssignment;
        regexp.extras = created;
        break :blk created;
    };
    extras.properties.put(prop, val) catch return error.InvalidAssignment;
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

/// Decode one UTF-8 code point at `pos` by kind bits (surrogate
/// halves encoded as CESU-8 decode to their own code unit, matching
/// the JS string model). Returns the code point and byte length.
fn decodeCpAt(input: []const u8, pos: usize) struct { cp: u32, len: usize } {
    const b = input[pos];
    if (b < 0x80) return .{ .cp = b, .len = 1 };
    const len: usize = if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else return .{ .cp = b, .len = 1 };
    if (pos + len > input.len) return .{ .cp = b, .len = 1 };
    var cp: u32 = b & (if (len == 4) @as(u32, 0x07) else if (len == 3) @as(u32, 0x0F) else @as(u32, 0x1F));
    for (input[pos + 1 .. pos + len]) |cont| {
        if (cont & 0xC0 != 0x80) return .{ .cp = b, .len = 1 };
        cp = (cp << 6) | (cont & 0x3F);
    }
    return .{ .cp = cp, .len = len };
}

/// UTF-16 code-unit index corresponding to a byte offset in the
/// UTF-8 input (JS indices count code units, astral code points 2).
fn codeUnitIndexForByte(input: []const u8, byte_pos: usize) usize {
    var units: usize = 0;
    var pos: usize = 0;
    const end = @min(byte_pos, input.len);
    while (pos < end) {
        const d = decodeCpAt(input, pos);
        if (pos + d.len > end) {
            // Span ends mid-code-point (non-Unicode byte matching):
            // count the partial code point as one code unit.
            units += 1;
            break;
        }
        units += if (d.cp > 0xFFFF) @as(usize, 2) else 1;
        pos += d.len;
    }
    return units;
}

/// Byte offset corresponding to a UTF-16 code-unit index.
fn byteOffsetForCodeUnit(input: []const u8, cu_index: usize) usize {
    var units: usize = 0;
    var pos: usize = 0;
    while (pos < input.len) {
        const d = decodeCpAt(input, pos);
        const w: usize = if (d.cp > 0xFFFF) 2 else 1;
        if (units + w > cu_index) {
            // A code-unit index strictly inside a surrogate pair has no
            // byte boundary in Lou's UTF-8 model; round up to the pair
            // end so searches progress instead of restarting at the pair
            // start (which loops forever on empty matches when
            // AdvanceStringIndex lands mid-pair).
            if (cu_index > units and w == 2) return pos + d.len;
            return pos;
        }
        units += w;
        pos += d.len;
    }
    return input.len;
}

fn appendCesuHalf(allocator: std.mem.Allocator, out: *std.ArrayList(u8), cp16: u32) !void {
    try out.append(allocator, @intCast(0xE0 | (cp16 >> 12)));
    try out.append(allocator, @intCast(0x80 | ((cp16 >> 6) & 0x3F)));
    try out.append(allocator, @intCast(0x80 | (cp16 & 0x3F)));
}

/// Slice a match span, transcoding astral halves (non-Unicode `.`
/// stops mid-pair) to CESU-8 surrogate halves so the resulting
/// string's length and code units match JS semantics.
fn matchSlice(allocator: std.mem.Allocator, input: []const u8, start: usize, len: usize) ![]u8 {
    const end = start + len;
    const aligned = (start == 0 or start >= input.len or (input[start] & 0xC0) != 0x80) and
        (end == 0 or end >= input.len or (input[end] & 0xC0) != 0x80);
    if (aligned) return allocator.dupe(u8, input[start..end]);
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    var pos: usize = 0;
    // Find the code point containing `start` when it is mid-sequence.
    while (pos < end) {
        const d = decodeCpAt(input, pos);
        const cs = pos;
        const ce = pos + d.len;
        pos = ce;
        if (ce <= start or cs >= end) continue;
        if (d.cp <= 0xFFFF) {
            try out.appendSlice(allocator, input[cs..ce]);
            continue;
        }
        const hi: u32 = 0xD800 + ((d.cp - 0x10000) >> 10);
        const lo: u32 = 0xDC00 + ((d.cp - 0x10000) & 0x3FF);
        if (start <= cs and end >= ce) {
            try out.appendSlice(allocator, input[cs..ce]);
        } else if (start <= cs) {
            // Span covers only the first half (high surrogate).
            try appendCesuHalf(allocator, &out, hi);
        } else {
            // Span covers only the second half (low surrogate).
            try appendCesuHalf(allocator, &out, lo);
        }
    }
    return out.toOwnedSlice(allocator);
}

/// Build the match array result for regex exec()
fn buildMatchArray(allocator: std.mem.Allocator, env: *Environment, input: []const u8, exec: *const ExecResult) !*Ast.ArrayObject {
    var arr = try Ast.ArrayObject.initExtras(allocator);
    errdefer {
        arr.deinit();
        allocator.destroy(arr);
    }
    // Push full match first
    const full_owned = try matchSlice(allocator, input, exec.idx, exec.len);
    try env.owned_strings.append(allocator, full_owned);
    try arr.elements.append(allocator, .{ .string = full_owned });

    // Push captures
    for (exec.captures) |cap| {
        if (cap.matched) {
            const cap_owned = try matchSlice(allocator, input, cap.idx, cap.len);
            try env.owned_strings.append(allocator, cap_owned);
            try arr.elements.append(allocator, .{ .string = cap_owned });
        } else {
            try arr.elements.append(allocator, .{ .void = {} });
        }
    }

    // extras: index, input, groups
    try arr.extras.?.properties.put("index", .{ .integer = @as(i64, @intCast(codeUnitIndexForByte(input, exec.idx))) });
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
                    const n_owned = try matchSlice(allocator, input, n.idx, n.len);
                    try env.owned_strings.append(allocator, n_owned);
                    try groups.properties.put(name_owned, .{ .string = n_owned });
                } else if (!groups.properties.contains(name_owned)) {
                    // Duplicate names across alternatives: the matched
                    // branch wins; don't let an unmatched later entry
                    // overwrite it with undefined.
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
                try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(codeUnitIndexForByte(input, ei.idx))) });
                try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(codeUnitIndexForByte(input, ei.idx + ei.len))) });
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
                        try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(codeUnitIndexForByte(input, n.idx))) });
                        try inner.elements.append(allocator, .{ .integer = @as(i64, @intCast(codeUnitIndexForByte(input, n.idx + n.len))) });
                        try env.arrays.append(allocator, inner);
                        try indices_groups.properties.put(name_owned, .{ .array = inner });
                    } else if (!indices_groups.properties.contains(name_owned)) {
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
/// ToLength(Get(R, "lastIndex")) for RegExpBuiltinExec: always
/// performed (valueOf side effects are observable even when the value
/// is then ignored for non-global/non-sticky). Null with throw_hit set
/// on failure.
fn lastIndexToLength(env: *Environment, re: *Types.RegExpValue) ?u32 {
    const raw = re.last_index_raw;
    if (raw == .integer or raw == .float) return re.lastIndex();
    const f = toLengthArg(env, raw) orelse return null;
    if (f >= @as(f64, std.math.maxInt(u32))) return std.math.maxInt(u32);
    return @intFromFloat(f);
}

/// Set(R, "lastIndex", value, true) from RegExpBuiltinExec: a
/// non-writable lastIndex makes exec/test throw TypeError.
fn builtinWriteLastIndex(env: *Environment, re: *Types.RegExpValue, cu_index: usize) !void {
    if (!re.last_index_writable) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot set property lastIndex of RegExp object" });
        return error.Thrown;
    }
    re.setLastIndexValue(@floatFromInt(cu_index));
}

pub fn callTest(args: []Types.Value, env: *Environment) anyerror!Types.Value {
    if (args.len == 0 or args[0] != .regexp) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype.test called on non-RegExp object" });
        return error.Thrown;
    }
    const re_val = args[0];
    const input = toStringArg(env, if (args.len > 1) args[1] else .{ .void = {} }) orelse return error.Thrown;
    const li = lastIndexToLength(env, re_val.regexp) orelse return error.Thrown;
    const use_lastindex = re_val.regexp.global or re_val.regexp.sticky;
    const start = if (use_lastindex) byteOffsetForCodeUnit(input, li) else 0;

    // lastIndex beyond the string: no match (and reset when global/sticky).
    if (use_lastindex and li > utf16LenOf(input)) {
        try builtinWriteLastIndex(env, re_val.regexp, 0);
        return .{ .boolean = false };
    }
    if (execMatchAt(input, start, re_val.regexp)) |exec| {
        var mutable_exec = exec;
        defer mutable_exec.deinit(env.allocator);
        recordLegacyRegExpState(env, input, &mutable_exec);
        if (use_lastindex) {
            try builtinWriteLastIndex(env, re_val.regexp, codeUnitIndexForByte(input, mutable_exec.idx + mutable_exec.len));
        }
        return .{ .boolean = true };
    }
    if (use_lastindex) {
        try builtinWriteLastIndex(env, re_val.regexp, 0);
    }
    return .{ .boolean = false };
}

/// Implements RegExp.prototype.exec()
pub fn callExec(args: []Types.Value, env: *Environment) anyerror!Types.Value {
    if (args.len == 0 or args[0] != .regexp) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype.exec called on non-RegExp object" });
        return error.Thrown;
    }
    const re_val = args[0];
    const input = toStringArg(env, if (args.len > 1) args[1] else .{ .void = {} }) orelse return error.Thrown;
    const li = lastIndexToLength(env, re_val.regexp) orelse return error.Thrown;

    // Per JS spec: non-global, non-sticky exec ignores lastIndex as the
    // start position (but still reads/converts it above).
    const use_lastindex = re_val.regexp.global or re_val.regexp.sticky;
    const start = if (use_lastindex) byteOffsetForCodeUnit(input, li) else 0;
    if (use_lastindex and li > utf16LenOf(input)) {
        try builtinWriteLastIndex(env, re_val.regexp, 0);
        return .{ .null = {} };
    }
    const result = execMatchAt(input, start, re_val.regexp);
    if (result) |exec| {
        var mutable_exec = exec;
        defer mutable_exec.deinit(env.allocator);
        recordLegacyRegExpState(env, input, &mutable_exec);
        // Update lastIndex for global/sticky regexps
        if (use_lastindex) {
            try builtinWriteLastIndex(env, re_val.regexp, codeUnitIndexForByte(input, mutable_exec.idx + mutable_exec.len));
        }
        const arr = try buildMatchArray(env.allocator, env, input, &mutable_exec);
        return .{ .array = arr };
    }
    // No match: reset lastIndex for global/sticky
    if (use_lastindex) {
        try builtinWriteLastIndex(env, re_val.regexp, 0);
    }
    return .{ .null = {} };
}

// --- BuiltinFn wrappers for registration as prototype methods ---

/// Wrapper that matches Types.BuiltinFn signature for RegExp.prototype.test
fn RegExpTest(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    // (throws propagate via env.throw_hit; see RegExpExec below)
    // A RegExp with an own `exec` goes through RegExpExec like any
    // other object; clean RegExps keep the intrinsic fast path.
    if (args.len >= 1 and args[0] == .regexp and hasOwn(args[0].regexp, "exec")) {
        const input = toStringArg(env, if (args.len >= 2) args[1] else .{ .void = {} }) orelse return .{ .void = {} };
        const result = callExecGeneric(env, args[0], input) orelse return .{ .void = {} };
        if (result != .null and !isObjectValue(result)) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
            return .{ .void = {} };
        }
        return .{ .value = .{ .boolean = result != .null } };
    }
    return .{ .value = callTest(args, env) catch return .{ .void = {} } };
}

/// Wrapper that matches Types.BuiltinFn signature for RegExp.prototype.exec
fn RegExpExec(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    // On error (JS throw or TypeError) return .void with throw_hit set
    // so the stub dispatchers rethrow instead of yielding null.
    return .{ .value = callExec(args, env) catch return .{ .void = {} } };
}

/// Wrapper that matches Types.BuiltinFn signature for RegExp.prototype.toString
fn RegExpToString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or !isObjectValue(args[0])) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype.toString called on incompatible receiver" });
        return .{ .void = {} };
    }
    const this = args[0];
    // Generic even for genuine RegExps: source/flags are read with Get,
    // so own properties shadowing them are observed.
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(env.allocator);
    buf.append(env.allocator, '/') catch {};
    const src_val = getGenericProp(env, this, "source");
    if (env.throw_hit) return .{ .void = {} };
    if (src_val == .void) {
        buf.appendSlice(env.allocator, "undefined") catch {};
    } else {
        coercion.appendToString(env.allocator, &buf, src_val) catch {};
    }
    buf.append(env.allocator, '/') catch {};
    const flags_val = getGenericProp(env, this, "flags");
    if (env.throw_hit) return .{ .void = {} };
    if (flags_val == .void) {
        buf.appendSlice(env.allocator, "undefined") catch {};
    } else {
        coercion.appendToString(env.allocator, &buf, flags_val) catch {};
    }
    const owned = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, owned) catch {};
    return .{ .value = .{ .string = owned } };
}

/// SpeciesConstructor approximation: resolve the constructor to use
/// for a matcher, then construct it with (source, flags). Falls back
/// to an intrinsic RegExp when no constructor is present.
fn speciesConstructMatcher(env: *Types.Environment, this: Types.Value, source_str: []const u8, flags_str: []const u8) ?Types.Value {
    // A genuine RegExp without an own `constructor` uses the intrinsic
    // RegExp as its species constructor; constructing through the stub
    // would only reproduce it. An own constructor goes through the
    // full SpeciesConstructor path below.
    var ctor_val: Types.Value = .{ .void = {} };
    if (this == .regexp) {
        ctor_val = (getOwnPropertyEnv(env, this.regexp, "constructor") catch return null) orelse .{ .void = {} };
        if (env.throw_hit) return null;
    } else {
        ctor_val = getGenericProp(env, this, "constructor");
        if (env.throw_hit) return null;
    }
    var ctor = ctor_val;
    if (ctor != .void) {
        const species = getGenericProp(env, ctor, "@@species");
        if (env.throw_hit) return null;
        if (species != .void) {
            if (!@import("../../evaluator.zig").isCallableValue(species)) {
                _ = errorMod.throwError(env, "TypeError", .{ .string = "SpeciesConstructor: @@species is not callable" });
                return null;
            }
            ctor = species;
        }
    }
    if (ctor == .void or ctor == .null) {
        const matcher = Types.RegExpValue.init(env.allocator, source_str, flags_str) catch {
            _ = errorMod.throwError(env, "SyntaxError", .{ .string = "Invalid RegExp pattern" });
            return null;
        };
        env.regexp_objects.append(env.allocator, matcher) catch {};
        _ = getOrCompile(matcher) catch {
            _ = errorMod.throwError(env, "SyntaxError", .{ .string = "Invalid RegExp pattern" });
            return null;
        };
        return .{ .regexp = matcher };
    }
    var construct_args = [_]Types.Value{ .{ .string = source_str }, .{ .string = flags_str } };
    const result = callFunctionValue(ctor, construct_args[0..], env, .{ .void = {} }) catch return null;
    if (env.throw_hit) return null;
    if (!isObjectValue(result)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "SpeciesConstructor: result is not an object" });
        return null;
    }
    return result;
}

/// Generic @@match for non-RegExp receivers, following the spec
/// order: ToString(arg), read flags, then RegExpExec directly
/// (non-global) or through a species-constructed matcher (global).
fn matchGeneric(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const this = args[0];
    if (!isObjectValue(this)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype[Symbol.match] called on incompatible receiver" });
        return .{ .void = {} };
    }
    const input = toStringArg(env, if (args.len >= 2) args[1] else .{ .void = {} }) orelse return .{ .void = {} };
    const flags_val = getGenericProp(env, this, "flags");
    if (env.throw_hit) return .{ .void = {} };
    const flags_str = toStringArg(env, flags_val) orelse return .{ .void = {} };
    const is_global = std.mem.indexOfScalar(u8, flags_str, 'g') != null;
    if (!is_global) {
        const result = callExecGeneric(env, this, input) orelse return .{ .void = {} };
        if (result != .null and !isObjectValue(result)) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
            return .{ .void = {} };
        }
        return .{ .value = result };
    }
    // Global @@match matches through the receiver itself
    // (RegExpExec(rx, S) in the loop; its own `exec` and `lastIndex`
    // are the observable ones). No species construction here.
    const matcher = this;
    if (!setPropGeneric(env, matcher, "lastIndex", .{ .integer = 0 })) return .{ .void = {} };
    const results = Ast.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, results) catch return .{ .value = .{ .void = {} } };
    const full_unicode = genericTruthy(getGenericProp(env, matcher, "unicode"));
    if (env.throw_hit) return .{ .void = {} };
    while (true) {
        const result = callExecGeneric(env, matcher, input) orelse return .{ .void = {} };
        if (result == .null) break;
        if (!isObjectValue(result)) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
            return .{ .void = {} };
        }
        const match_val = getGenericProp(env, result, "0");
        if (env.throw_hit) return .{ .void = {} };
        const matched_str = toStringArg(env, match_val) orelse return .{ .void = {} };
        const owned = env.allocator.dupe(u8, matched_str) catch return .{ .void = {} };
        env.owned_strings.append(env.allocator, owned) catch {};
        results.elements.append(env.allocator, .{ .string = owned }) catch {};
        if (owned.len == 0) {
            // Empty match: advance lastIndex by one code point/unit.
            // (lastIndex is read only here, never for non-empty matches.)
            const li_val = getGenericProp(env, matcher, "lastIndex");
            if (env.throw_hit) return .{ .void = {} };
            const li = toLengthArg(env, li_val) orelse return .{ .void = {} };
            const next_cu = advanceStringIndexCu(input, @intFromFloat(li), full_unicode);
            if (!setPropGeneric(env, matcher, "lastIndex", .{ .integer = @as(i64, @intCast(next_cu)) })) return .{ .void = {} };
        }
    }
    if (results.elements.items.len == 0) return .{ .value = .{ .null = {} } };
    return .{ .value = .{ .array = results } };
}

/// Generic @@search for non-RegExp receivers.
fn searchGeneric(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const this = args[0];
    if (!isObjectValue(this)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype[Symbol.search] called on incompatible receiver" });
        return .{ .void = {} };
    }
    const input = toStringArg(env, if (args.len >= 2) args[1] else .{ .void = {} }) orelse return .{ .void = {} };
    // previousLastIndex is the raw Get result; ToLength validates it.
    const prev_raw = getGenericProp(env, this, "lastIndex");
    if (env.throw_hit) return .{ .void = {} };
    _ = toLengthArg(env, prev_raw) orelse return .{ .void = {} };
    if (!sameValueLoose(prev_raw, .{ .integer = 0 })) {
        if (!setPropGeneric(env, this, "lastIndex", .{ .integer = 0 })) return .{ .void = {} };
    }
    // A throw from RegExpExec propagates without restoring lastIndex.
    const res = callExecGeneric(env, this, input) orelse return .{ .void = {} };
    if (res != .null and !isObjectValue(res)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
        return .{ .void = {} };
    }
    const current_raw = getGenericProp(env, this, "lastIndex");
    if (env.throw_hit) return .{ .void = {} };
    if (!sameValueLoose(current_raw, prev_raw)) {
        if (!setPropGeneric(env, this, "lastIndex", prev_raw)) return .{ .void = {} };
    }
    if (res == .null) return .{ .value = .{ .integer = -1 } };
    const index_val = getGenericProp(env, res, "index");
    if (env.throw_hit) return .{ .void = {} };
    const index_len = toLengthArg(env, index_val) orelse return .{ .void = {} };
    return .{ .value = .{ .integer = @as(i64, @intFromFloat(index_len)) } };
}

/// SameValue for the primitive-ish values lastIndex can hold (raw
/// previous vs current in @@search restore).
fn sameValueLoose(a: Types.Value, b: Types.Value) bool {
    const anum: ?f64 = switch (a) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
    const bnum: ?f64 = switch (b) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
    if (anum != null and bnum != null) {
        if (std.math.isNan(anum.?) and std.math.isNan(bnum.?)) return true;
        if (anum.? == 0 and bnum.? == 0) return std.math.signbit(anum.?) == std.math.signbit(bnum.?);
        return anum.? == bnum.?;
    }
    if (a == .string and b == .string) return std.mem.eql(u8, a.string, b.string);
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .null, .void => true,
        .boolean => a.boolean == b.boolean,
        .js_object => a.js_object == b.js_object,
        .array => a.array == b.array,
        .regexp => a.regexp == b.regexp,
        .function => a.function == b.function,
        .closure => a.closure == b.closure,
        else => false,
    };
}

/// RegExp.prototype[@@match](string)
/// For non-global: returns exec match array or null.
/// For global: finds all matches, returns array of matched strings or null.
pub fn RegExpMatch(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    // The spec algorithm is generic (ToString arg, Get flags, RegExpExec
    // or a species matcher); run it for every receiver so own properties
    // (custom exec, shadowed flags/global, throwing getters) and
    // argument coercion are observed. Clean RegExps resolve through the
    // intrinsic exec to the same results as the direct path.
    if (args.len >= 1) return matchGeneric(args, env);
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

/// GetSubstitution: expand `$` patterns in a replacement string for
/// one match. `$<name>` is part of the syntax only when the pattern
/// has named captures; an unknown name there is a SyntaxError.
fn expandReplacement(allocator: std.mem.Allocator, buf: *std.ArrayList(u8), input: []const u8, exec: *const ExecResult, replacement: []const u8) !void {
    var ri: usize = 0;
    while (ri < replacement.len) {
        if (replacement[ri] == '$' and ri + 1 < replacement.len) {
            const next = replacement[ri + 1];
            if (next == '$') {
                buf.append(allocator, '$') catch {};
                ri += 2;
            } else if (next == '&') {
                buf.appendSlice(allocator, input[exec.idx .. exec.idx + exec.len]) catch {};
                ri += 2;
            } else if (next == '`') {
                buf.appendSlice(allocator, input[0..exec.idx]) catch {};
                ri += 2;
            } else if (next == '\'') {
                buf.appendSlice(allocator, input[exec.idx + exec.len ..]) catch {};
                ri += 2;
            } else if (next == '<' and exec.named != null) {
                if (std.mem.indexOfScalar(u8, replacement[ri + 2 ..], '>')) |rel| {
                    const name = replacement[ri + 2 .. ri + 2 + rel];
                    // Unknown group names substitute the empty string.
                    for (exec.named.?) |nc| {
                        if (std.mem.eql(u8, nc.name, name)) {
                            if (nc.matched and nc.len > 0) buf.appendSlice(allocator, input[nc.idx .. nc.idx + nc.len]) catch {};
                            break;
                        }
                    }
                    ri += 2 + rel + 1;
                } else {
                    buf.append(allocator, replacement[ri]) catch {};
                    ri += 1;
                }
            } else if (std.ascii.isDigit(next)) {
                const d1: usize = next - '0';
                if (d1 == 0) {
                    buf.append(allocator, '$') catch {};
                    ri += 1;
                    continue;
                }
                var num = d1;
                var consumed: usize = 2;
                if (ri + 2 < replacement.len and std.ascii.isDigit(replacement[ri + 2])) {
                    const nn = d1 * 10 + (replacement[ri + 2] - '0');
                    if (nn >= 1 and nn <= exec.captures.len) {
                        num = nn;
                        consumed = 3;
                    }
                }
                if (num <= exec.captures.len) {
                    const cap = exec.captures[num - 1];
                    if (cap.matched and cap.len > 0) buf.appendSlice(allocator, input[cap.idx .. cap.idx + cap.len]) catch {};
                    ri += consumed;
                } else {
                    buf.append(allocator, '$') catch {};
                    ri += 1;
                }
            } else {
                buf.append(allocator, replacement[ri]) catch {};
                ri += 1;
            }
        } else {
            buf.append(allocator, replacement[ri]) catch {};
            ri += 1;
        }
    }
}

/// SpeciesConstructor(rx, %RegExp%): resolve the constructor to
/// construct with. Returns .void for the intrinsic default (construct
/// a fresh RegExpValue from the receiver's pattern), the resolved
/// constructor otherwise, or null with throw_hit set on failure.
fn resolveSpeciesCtor(env: *Types.Environment, this: Types.Value) ?Types.Value {
    var ctor_val: Types.Value = .{ .void = {} };
    if (this == .regexp) {
        ctor_val = (getOwnPropertyEnv(env, this.regexp, "constructor") catch return null) orelse .{ .void = {} };
        if (env.throw_hit) return null;
    } else {
        ctor_val = getGenericProp(env, this, "constructor");
        if (env.throw_hit) return null;
    }
    if (ctor_val == .void) return .{ .void = {} };
    if (!isObjectValue(ctor_val)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "SpeciesConstructor: constructor is not an object" });
        return null;
    }
    const species = getGenericProp(env, ctor_val, "@@species");
    if (env.throw_hit) return null;
    if (species == .void or species == .null) return .{ .void = {} };
    if (species == .object and ctor_val == .object and species.object == ctor_val.object) return .{ .void = {} };
    if (!@import("../../evaluator.zig").isCallableValue(species)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "SpeciesConstructor: @@species is not callable" });
        return null;
    }
    return species;
}

/// Construct the species matcher for @@matchAll/@@split:
/// Construct(C, [rx, flags]) with the intrinsic copy for the default
/// constructor. Returns null with throw_hit set on failure.
fn constructSpeciesMatcher(env: *Types.Environment, this: Types.Value, ctor: Types.Value, flags_str: []const u8) ?Types.Value {
    if (ctor == .void) {
        // Non-RegExp receivers go through the real RegExp constructor
        // (Construct(%RegExp%, R, flags)): its IsRegExp read and
        // ToString(pattern) happen in spec order and propagate throws.
        if (this != .regexp) {
            if (env.getBuiltinObject("RegExp")) |builtin_obj| {
                var construct_args = [_]Types.Value{ this, .{ .string = flags_str } };
                const result = @import("../../evaluator.zig").constructFunctionValue(env, .{ .object = @ptrCast(@alignCast(builtin_obj)) }, construct_args[0..]) catch return null;
                if (env.throw_hit) return null;
                if (!isObjectValue(result)) {
                    _ = errorMod.throwError(env, "TypeError", .{ .string = "SpeciesConstructor: result is not an object" });
                    return null;
                }
                return result;
            }
        }
        var pattern: []const u8 = "";
        if (this == .regexp) {
            pattern = this.regexp.pattern;
        } else {
            const src_val = getGenericProp(env, this, "source");
            if (env.throw_hit) return null;
            pattern = toStringArg(env, src_val) orelse return null;
        }
        const matcher = Types.RegExpValue.init(env.allocator, pattern, flags_str) catch {
            _ = errorMod.throwError(env, "SyntaxError", .{ .string = "Invalid RegExp pattern" });
            return null;
        };
        env.regexp_objects.append(env.allocator, matcher) catch {};
        _ = getOrCompile(matcher) catch {
            _ = errorMod.throwError(env, "SyntaxError", .{ .string = "Invalid RegExp pattern" });
            return null;
        };
        return .{ .regexp = matcher };
    }
    var construct_args = [_]Types.Value{ this, .{ .string = flags_str } };
    const result = @import("../../evaluator.zig").constructFunctionValue(env, ctor, construct_args[0..]) catch return null;
    if (env.throw_hit) return null;
    if (!isObjectValue(result)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "SpeciesConstructor: result is not an object" });
        return null;
    }
    return result;
}

/// AdvanceStringIndex(S, index, unicode) in code units.
fn advanceStringIndexCu(input: []const u8, cu_index: usize, unicode: bool) usize {
    if (unicode) {
        const byte_pos = byteOffsetForCodeUnit(input, cu_index);
        if (byte_pos < input.len) {
            const d = decodeCpAt(input, byte_pos);
            if (d.cp > 0xFFFF) return cu_index + 2;
        }
    }
    return cu_index + 1;
}

fn utf16LenOf(s: []const u8) usize {
    return codeUnitIndexForByte(s, s.len);
}

/// GetSubstitution for the generic @@replace: expand `$` patterns in
/// `replacement` for one match. `captures` holds result[1..] values
/// (.void = undefined); `named` is result.groups (.void = undefined).
fn getSubstitutionGeneric(env: *Types.Environment, buf: *std.ArrayList(u8), matched: []const u8, input: []const u8, position_cu: usize, captures: []const Types.Value, named: Types.Value, replacement: []const u8) !void {
    const alloc = env.allocator;
    var ri: usize = 0;
    while (ri < replacement.len) {
        const c = replacement[ri];
        if (c != '$' or ri + 1 >= replacement.len) {
            buf.append(alloc, c) catch {};
            ri += 1;
            continue;
        }
        const next = replacement[ri + 1];
        if (next == '$') {
            buf.append(alloc, '$') catch {};
            ri += 2;
        } else if (next == '&') {
            buf.appendSlice(alloc, matched) catch {};
            ri += 2;
        } else if (next == '`') {
            buf.appendSlice(alloc, input[0..byteOffsetForCodeUnit(input, position_cu)]) catch {};
            ri += 2;
        } else if (next == '\'') {
            const start_byte = byteOffsetForCodeUnit(input, position_cu + utf16LenOf(matched));
            buf.appendSlice(alloc, input[start_byte..]) catch {};
            ri += 2;
        } else if (next >= '0' and next <= '9') {
            const n1: usize = next - '0';
            var cap_idx: usize = 0;
            var consumed: usize = 0;
            if (ri + 2 < replacement.len and replacement[ri + 2] >= '0' and replacement[ri + 2] <= '9') {
                const nn = n1 * 10 + (replacement[ri + 2] - '0');
                if (nn >= 1 and nn <= captures.len) {
                    cap_idx = nn;
                    consumed = 3;
                }
            }
            if (cap_idx == 0 and n1 >= 1 and n1 <= captures.len) {
                cap_idx = n1;
                consumed = 2;
            }
            if (cap_idx != 0) {
                const cap_val = captures[cap_idx - 1];
                if (cap_val != .void) {
                    const cap_str = toStringArg(env, cap_val) orelse return error.Thrown;
                    buf.appendSlice(alloc, cap_str) catch {};
                }
                ri += consumed;
            } else {
                buf.append(alloc, '$') catch {};
                ri += 1;
            }
        } else if (next == '<' and named != .void) {
            if (std.mem.indexOfScalar(u8, replacement[ri + 2 ..], '>')) |rel| {
                const name = replacement[ri + 2 .. ri + 2 + rel];
                if (named == .null) {
                    _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot read properties of null (reading 'groups')" });
                    return error.Thrown;
                }
                const cap_val = getGenericProp(env, named, name);
                if (env.throw_hit) return error.Thrown;
                if (cap_val != .void) {
                    const cap_str = toStringArg(env, cap_val) orelse return error.Thrown;
                    buf.appendSlice(alloc, cap_str) catch {};
                }
                ri += rel + 3;
            } else {
                buf.append(alloc, '$') catch {};
                ri += 1;
            }
        } else {
            buf.append(alloc, '$') catch {};
            ri += 1;
        }
    }
}

/// Generic RegExp.prototype[@@replace] (spec order): ToString args,
/// read `global`, zero lastIndex for global, collect RegExpExec
/// results, then assemble (length/captures, index, groups per result).
fn replaceGeneric(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const alloc = env.allocator;
    const this = args[0];
    if (!isObjectValue(this)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype[Symbol.replace] called on incompatible receiver" });
        return .{ .void = {} };
    }
    const input = toStringArg(env, if (args.len >= 2) args[1] else .{ .void = {} }) orelse return .{ .void = {} };
    const repl_val: Types.Value = if (args.len >= 3) args[2] else .{ .void = {} };
    const functional = @import("../../evaluator.zig").isCallableValue(repl_val);
    var repl_str: []const u8 = "";
    if (!functional) {
        repl_str = toStringArg(env, repl_val) orelse return .{ .void = {} };
    }
    const flags_val = getGenericProp(env, this, "flags");
    if (env.throw_hit) return .{ .void = {} };
    const flags_str = toStringArg(env, flags_val) orelse return .{ .void = {} };
    const is_global = std.mem.indexOfScalar(u8, flags_str, 'g') != null;
    if (is_global and !setPropGeneric(env, this, "lastIndex", .{ .integer = 0 })) return .{ .void = {} };
    const unicode_val = getGenericProp(env, this, "unicode");
    if (env.throw_hit) return .{ .void = {} };
    const full_unicode_eager = genericTruthy(unicode_val);

    var results = std.ArrayList(Types.Value).empty;
    defer results.deinit(alloc);
    var match_strs = std.ArrayList([]const u8).empty;
    defer match_strs.deinit(alloc);
    const full_unicode: bool = full_unicode_eager;
    while (true) {
        const result = callExecGeneric(env, this, input) orelse return .{ .void = {} };
        if (result == .null) break;
        if (!isObjectValue(result)) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
            return .{ .void = {} };
        }
        const m0 = getGenericProp(env, result, "0");
        if (env.throw_hit) return .{ .void = {} };
        const matched = toStringArg(env, m0) orelse return .{ .void = {} };
        const owned = alloc.dupe(u8, matched) catch return .{ .void = {} };
        env.owned_strings.append(alloc, owned) catch {};
        results.append(alloc, result) catch return .{ .void = {} };
        match_strs.append(alloc, owned) catch return .{ .void = {} };
        if (!is_global) break;
        if (owned.len == 0) {
            const li_val = getGenericProp(env, this, "lastIndex");
            if (env.throw_hit) return .{ .void = {} };
            const li = toLengthArg(env, li_val) orelse return .{ .void = {} };
            const next_cu = advanceStringIndexCu(input, @intFromFloat(li), full_unicode);
            if (!setPropGeneric(env, this, "lastIndex", .{ .integer = @as(i64, @intCast(next_cu)) })) return .{ .void = {} };
        }
    }
    // No final lastIndex reset: with a custom exec returning null the
    // value set by the empty-match advance stays observable.

    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(alloc);
    var end_cu: usize = 0;
    for (results.items, match_strs.items) |result, matched| {
        const len_val = getGenericProp(env, result, "length");
        if (env.throw_hit) return .{ .void = {} };
        const n_f = toLengthArg(env, len_val) orelse return .{ .void = {} };
        if (n_f > 1000000) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: result length too large" });
            return .{ .void = {} };
        }
        const n: usize = @intFromFloat(n_f);
        var captures = std.ArrayList(Types.Value).empty;
        defer captures.deinit(alloc);
        var ci: usize = 1;
        while (ci < n) : (ci += 1) {
            var num_buf: [24]u8 = undefined;
            const key = std.fmt.bufPrint(&num_buf, "{d}", .{ci}) catch break;
            const cv = getGenericProp(env, result, key);
            if (env.throw_hit) return .{ .void = {} };
            if (cv == .void) {
                captures.append(alloc, cv) catch return .{ .void = {} };
            } else {
                // Assembly coerces each capture with ToString now.
                const cs = toStringArg(env, cv) orelse return .{ .void = {} };
                const owned_cs = alloc.dupe(u8, cs) catch return .{ .void = {} };
                env.owned_strings.append(alloc, owned_cs) catch {};
                captures.append(alloc, .{ .string = owned_cs }) catch return .{ .void = {} };
            }
        }
        const index_val = getGenericProp(env, result, "index");
        if (env.throw_hit) return .{ .void = {} };
        const this_index_f = toLengthArg(env, index_val) orelse return .{ .void = {} };
        const named = getGenericProp(env, result, "groups");
        if (env.throw_hit) return .{ .void = {} };

        const this_index_cu: usize = @intFromFloat(this_index_f);
        // Compute the replacement first (callback/GetSubstitution run
        // even for ill-behaving decreasing positions), then append
        // only when this match does not move backwards.
        var repl_buf = std.ArrayList(u8).empty;
        defer repl_buf.deinit(alloc);
        if (functional) {
            var cb_args = std.ArrayList(Types.Value).empty;
            defer cb_args.deinit(alloc);
            cb_args.append(alloc, .{ .string = matched }) catch return .{ .void = {} };
            for (captures.items) |cv| cb_args.append(alloc, cv) catch return .{ .void = {} };
            const idx_val: Types.Value = if (@trunc(this_index_f) == this_index_f and this_index_f <= 9.0e15)
                .{ .integer = @as(i64, @intFromFloat(this_index_f)) }
            else
                .{ .float = this_index_f };
            cb_args.append(alloc, idx_val) catch return .{ .void = {} };
            cb_args.append(alloc, .{ .string = input }) catch return .{ .void = {} };
            if (named != .void) cb_args.append(alloc, named) catch return .{ .void = {} };
            const replaced = callFunctionValue(repl_val, cb_args.items, env, .{ .void = {} }) catch return .{ .void = {} };
            if (env.throw_hit) return .{ .void = {} };
            const replaced_str = toStringArg(env, replaced) orelse return .{ .void = {} };
            repl_buf.appendSlice(alloc, replaced_str) catch {};
        } else {
            if (named == .null) {
                _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot convert null to object" });
                return .{ .void = {} };
            }
            getSubstitutionGeneric(env, &repl_buf, matched, input, this_index_cu, captures.items, named, repl_str) catch return .{ .void = {} };
        }
        if (this_index_cu >= end_cu) {
            buf.appendSlice(alloc, input[byteOffsetForCodeUnit(input, end_cu)..byteOffsetForCodeUnit(input, this_index_cu)]) catch {};
            buf.appendSlice(alloc, repl_buf.items) catch {};
            end_cu = this_index_cu + utf16LenOf(matched);
        }
    }
    buf.appendSlice(alloc, input[byteOffsetForCodeUnit(input, end_cu)..]) catch {};
    const owned = buf.toOwnedSlice(alloc) catch return .{ .void = {} };
    env.owned_strings.append(alloc, owned) catch {};
    return .{ .value = .{ .string = owned } };
}

/// Generic RegExp.prototype[@@split] (spec order): SpeciesConstructor,
/// flags (+y), sticky separator exec loop with capture insertion.
fn splitGeneric(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const alloc = env.allocator;
    const this = args[0];
    if (!isObjectValue(this)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype[Symbol.split] called on incompatible receiver" });
        return .{ .void = {} };
    }
    const input = toStringArg(env, if (args.len >= 2) args[1] else .{ .void = {} }) orelse return .{ .void = {} };
    const ctor = resolveSpeciesCtor(env, this) orelse return .{ .void = {} };
    const flags_val = getGenericProp(env, this, "flags");
    if (env.throw_hit) return .{ .void = {} };
    const flags_str = toStringArg(env, flags_val) orelse return .{ .void = {} };
    const sticky_flags: []const u8 = if (std.mem.indexOfScalar(u8, flags_str, 'y') != null) blk: {
        const owned = alloc.dupe(u8, flags_str) catch return .{ .void = {} };
        env.owned_strings.append(alloc, owned) catch {};
        break :blk owned;
    } else blk: {
        const owned = alloc.alloc(u8, flags_str.len + 1) catch return .{ .void = {} };
        @memcpy(owned[0..flags_str.len], flags_str);
        owned[flags_str.len] = 'y';
        env.owned_strings.append(alloc, owned) catch {};
        break :blk owned;
    };
    const separator = constructSpeciesMatcher(env, this, ctor, sticky_flags) orelse return .{ .void = {} };
    const limit_val: Types.Value = if (args.len >= 3) args[2] else .{ .void = {} };
    var limit: u64 = 4294967295;
    if (limit_val != .void) {
        limit = toUint32Arg(env, limit_val) orelse return .{ .void = {} };
    }
    const arr = Ast.ArrayObject.init(alloc) catch return .{ .void = {} };
    env.arrays.append(alloc, arr) catch return .{ .void = {} };
    if (limit == 0) return .{ .value = .{ .array = arr } };

    const unicode_val = getGenericProp(env, separator, "unicode");
    if (env.throw_hit) return .{ .void = {} };
    const full_unicode = genericTruthy(unicode_val);

    const len_cu = utf16LenOf(input);
    if (len_cu == 0) {
        const z = callExecGeneric(env, separator, input) orelse return .{ .void = {} };
        if (z != .null) {
            if (!isObjectValue(z)) {
                _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
                return .{ .void = {} };
            }
            return .{ .value = .{ .array = arr } };
        }
    }
    var e: usize = 0;
    var p: usize = 0;
    while (e < len_cu) {
        if (!setPropGeneric(env, separator, "lastIndex", .{ .integer = @as(i64, @intCast(e)) })) return .{ .void = {} };
        const result = callExecGeneric(env, separator, input) orelse return .{ .void = {} };
        if (result == .null) {
            e = advanceStringIndexCu(input, e, full_unicode);
            continue;
        }
        if (!isObjectValue(result)) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
            return .{ .void = {} };
        }
        // Modern @@split: the match end is read back from the
        // separator's lastIndex after exec, not from result.index.
        const li_val = getGenericProp(env, separator, "lastIndex");
        if (env.throw_hit) return .{ .void = {} };
        const end_f = toLengthArg(env, li_val) orelse return .{ .void = {} };
        const end_index: usize = @min(@as(usize, @intFromFloat(end_f)), len_cu);
        if (end_index == p) {
            e = advanceStringIndexCu(input, e, full_unicode);
            continue;
        }
        const segment = input[byteOffsetForCodeUnit(input, p)..byteOffsetForCodeUnit(input, e)];
        if (!appendSplitPart(env, arr, segment)) return .{ .value = .{ .array = arr } };
        if (arr.elements.items.len == limit) return .{ .value = .{ .array = arr } };
        p = end_index;
        const len_r_val = getGenericProp(env, result, "length");
        if (env.throw_hit) return .{ .void = {} };
        const n_f = toLengthArg(env, len_r_val) orelse return .{ .void = {} };
        if (n_f > 1000000) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: result length too large" });
            return .{ .void = {} };
        }
        const n: usize = @intFromFloat(n_f);
        var ci: usize = 1;
        var limit_hit = false;
        while (ci < n) : (ci += 1) {
            var num_buf: [24]u8 = undefined;
            const key = std.fmt.bufPrint(&num_buf, "{d}", .{ci}) catch break;
            const cv = getGenericProp(env, result, key);
            if (env.throw_hit) return .{ .void = {} };
            arr.elements.append(alloc, cv) catch return .{ .value = .{ .array = arr } };
            if (arr.elements.items.len == limit) {
                limit_hit = true;
                break;
            }
        }
        if (limit_hit) return .{ .value = .{ .array = arr } };
        e = p;
    }
    if (arr.elements.items.len < limit) {
        _ = appendSplitPart(env, arr, input[byteOffsetForCodeUnit(input, p)..]);
    }
    return .{ .value = .{ .array = arr } };
}

/// Generic RegExp.prototype[@@matchAll]: SpeciesConstructor, flags
/// (global required), matcher lastIndex seeding, eager collection
/// through RegExpExec with empty-match advancement.
fn matchAllGeneric(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const alloc = env.allocator;
    const this = args[0];
    if (!isObjectValue(this)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype[Symbol.matchAll] called on incompatible receiver" });
        return .{ .void = {} };
    }
    const input = toStringArg(env, if (args.len >= 2) args[1] else .{ .void = {} }) orelse return .{ .void = {} };
    const ctor = resolveSpeciesCtor(env, this) orelse return .{ .void = {} };
    const flags_val = getGenericProp(env, this, "flags");
    if (env.throw_hit) return .{ .void = {} };
    const flags_str = toStringArg(env, flags_val) orelse return .{ .void = {} };
    // @@matchAll itself does not throw for non-global receivers (the
    // TypeError lives in String.prototype.matchAll); the iterator
    // mode follows the receiver's flags: global loops, non-global
    // yields at most one match.
    const is_global = std.mem.indexOfScalar(u8, flags_str, 'g') != null;
    const matcher = constructSpeciesMatcher(env, this, ctor, flags_str) orelse return .{ .void = {} };
    const li_val = getGenericProp(env, this, "lastIndex");
    if (env.throw_hit) return .{ .void = {} };
    const start_li = toLengthArg(env, li_val) orelse return .{ .void = {} };
    const start_val: Types.Value = if (@trunc(start_li) == start_li and start_li <= 9.0e15)
        .{ .integer = @as(i64, @intFromFloat(start_li)) }
    else
        .{ .float = start_li };
    if (!setPropGeneric(env, matcher, "lastIndex", start_val)) return .{ .void = {} };
    // fullUnicode comes from the flags string, never from reading the
    // constructed matcher's `unicode` property.
    const full_unicode = std.mem.indexOfScalar(u8, flags_str, 'u') != null or
        std.mem.indexOfScalar(u8, flags_str, 'v') != null;

    const results = Ast.ArrayObject.init(alloc) catch return .{ .void = {} };
    env.arrays.append(alloc, results) catch return .{ .void = {} };
    while (true) {
        const result = callExecGeneric(env, matcher, input) orelse return .{ .void = {} };
        if (result == .null) break;
        if (!isObjectValue(result)) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec: exec result is not an object" });
            return .{ .void = {} };
        }
        results.elements.append(alloc, result) catch return .{ .void = {} };
        if (!is_global) break;
        const m0 = getGenericProp(env, result, "0");
        if (env.throw_hit) return .{ .void = {} };
        const matched = toStringArg(env, m0) orelse return .{ .void = {} };
        if (matched.len == 0) {
            const mli_val = getGenericProp(env, matcher, "lastIndex");
            if (env.throw_hit) return .{ .void = {} };
            const mli = toLengthArg(env, mli_val) orelse return .{ .void = {} };
            const next_cu = advanceStringIndexCu(input, @intFromFloat(mli), full_unicode);
            if (!setPropGeneric(env, matcher, "lastIndex", .{ .integer = @as(i64, @intCast(next_cu)) })) return .{ .void = {} };
        }
    }
    var iter = Ast.ArrayIterator.initValues(alloc, results) catch return .{ .void = {} };
    env.iterators.append(alloc, iter) catch {
        iter.deinit();
        return .{ .void = {} };
    };
    return .{ .value = .{ .iterator = iter } };
}

/// GetMethod(receiver, symbol_name) for String.prototype dispatch:
/// returns null when the method is undefined; a .void result also
/// signals "present but threw" (env.throw_hit set) or "present but not
/// callable" (TypeError recorded). Callers distinguish via throw_hit.
pub fn getSymbolMethod(env: *Types.Environment, receiver: Types.Value, symbol_name: []const u8) ?Types.Value {
    const method = getGenericProp(env, receiver, symbol_name);
    if (env.throw_hit) return .{ .void = {} };
    if (method == .void) return null;
    return method;
}

/// Call receiver[symbol_name] with `call_args` when present (GetMethod
/// semantics for String.prototype.{match,search,replace,split,...}).
/// Null means the method was undefined and the caller falls back.
pub fn callSymbolMethodIfPresent(env: *Types.Environment, receiver: Types.Value, symbol_name: []const u8, call_args: []Types.Value) ?Types.BuiltinResult {
    const method = getSymbolMethod(env, receiver, symbol_name) orelse return null;
    if (env.throw_hit) return .{ .void = {} };
    if (!@import("../../evaluator.zig").isCallableValue(method)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "Symbol method is not callable" });
        return .{ .void = {} };
    }
    const r = callFunctionValue(method, call_args, env, receiver) catch return .{ .void = {} };
    return .{ .value = r };
}

/// ToString(Get(receiver, "flags")) for String.prototype guards.
pub fn flagsStringOf(env: *Types.Environment, receiver: Types.Value) ?[]const u8 {
    const v = getGenericProp(env, receiver, "flags");
    if (env.throw_hit) return null;
    return toStringArg(env, v);
}

/// ToString(value) with JS throw reporting, for String.prototype
/// fallbacks when the search argument has no @@method.
pub fn toStringValue(env: *Types.Environment, v: Types.Value) ?[]const u8 {
    return toStringArg(env, v);
}

/// RegExp.prototype[@@replace](string, replacement)
pub fn RegExpReplace(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len >= 1) return replaceGeneric(args, env);
    if (args.len < 2 or args[0] != .regexp) return .{ .value = .{ .string = "" } };
    const re = args[0].regexp;
    // @@replace sets lastIndex to 0 up front for global regexps and
    // leaves it at 0 when finished.
    if (re.global) {
        re.setLastIndex(0);
        defer re.setLastIndex(0);
    }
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
        defer buf.deinit(env.allocator);
        var pos: usize = 0;
        while (pos <= input.len) {
            if (has_refs) {
                if (execMatchAt(input, pos, re)) |exec| {
                    var mutable_exec = exec;
                    defer mutable_exec.deinit(env.allocator);
                    buf.appendSlice(env.allocator, input[pos..mutable_exec.idx]) catch {};
                    expandReplacement(env.allocator, &buf, input, &mutable_exec, replacement) catch return .{ .void = {} };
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
        // Non-global: replace first match (sticky starts at lastIndex).
        const start_pos: usize = if (re.sticky) byteOffsetForCodeUnit(input, re.lastIndex()) else 0;
        if (has_refs) {
            if (execMatchAt(input, start_pos, re)) |exec| {
                var mutable_exec = exec;
                defer mutable_exec.deinit(env.allocator);
                if (re.sticky) re.setLastIndex(@intCast(codeUnitIndexForByte(input, mutable_exec.idx + mutable_exec.len)));
                var buf = std.ArrayList(u8).initCapacity(env.allocator, input.len) catch return .{ .value = .{ .string = "" } };
                defer buf.deinit(env.allocator);
                buf.appendSlice(env.allocator, input[0..mutable_exec.idx]) catch {};
                expandReplacement(env.allocator, &buf, input, &mutable_exec, replacement) catch return .{ .void = {} };
                buf.appendSlice(env.allocator, input[mutable_exec.idx + mutable_exec.len ..]) catch {};
                const result = buf.toOwnedSlice(env.allocator) catch return .{ .value = .{ .string = "" } };
                env.owned_strings.append(env.allocator, result) catch {};
                return .{ .value = .{ .string = result } };
            }
            const result = env.allocator.dupe(u8, input) catch return .{ .value = .{ .string = "" } };
            env.owned_strings.append(env.allocator, result) catch {};
            return .{ .value = .{ .string = result } };
        } else {
            if (findMatch(input, start_pos, re)) |match| {
                if (re.sticky) re.setLastIndex(@intCast(codeUnitIndexForByte(input, match.idx + match.len)));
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
    if (args.len >= 1) return searchGeneric(args, env);
    if (args.len < 2 or args[0] != .regexp) return .{ .value = .{ .integer = -1 } };
    const re = args[0].regexp;
    const input = switch (args[1]) {
        .string => |s| s,
        .null => "",
        .void => "",
        else => "",
    };

    if (findMatch(input, 0, re)) |match| {
        return .{ .value = .{ .integer = @as(i64, @intCast(codeUnitIndexForByte(input, match.idx))) } };
    }
    return .{ .value = .{ .integer = -1 } };
}

/// RegExp.prototype[@@split](string, limit) — splits string by regex matches
pub fn RegExpSplit(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len >= 1) return splitGeneric(args, env);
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
    if (args.len >= 1) return matchAllGeneric(args, env);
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

fn getSpeciesAccessor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = env;
    return .{ .value = if (args.len > 0) args[0] else .{ .void = {} } };
}

/// The `get RegExp [ @@species ]` accessor function object (returns this).
pub fn makeSpeciesGetterValue(env: *Types.Environment) Types.Value {
    const stub = Ast.ObjectValue.init(env.allocator) catch return .{ .void = {} };
    env.objects.append(env.allocator, stub) catch {};
    stub.prototype = env.functionPrototype();
    stub.slotSet("@@native", .{ .string = "BuiltinMethod" }) catch {};
    stub.slotSet("@@callable", .{ .boolean = true }) catch {};
    stub.slotSet("@@builtin", .{ .string = "RegExp" }) catch {};
    stub.slotSet("@@method", .{ .string = "@@speciesGet" }) catch {};
    stub.properties.put("name", .{ .string = "get [Symbol.species]" }) catch {};
    stub.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true }) catch {};
    stub.properties.put("length", .{ .integer = 0 }) catch {};
    stub.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true }) catch {};
    return .{ .js_object = stub };
}

/// `RegExp.prototype.compile(pattern, flags)` (Annex B): reparse this
/// RegExp in place and reset lastIndex. Undefined pattern/flags keep the
/// current source/flags.
fn RegExpCompile(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .regexp) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype.compile called on incompatible receiver" });
        return .{ .void = {} };
    }
    const this = args[0].regexp;
    const pattern_arg: Types.Value = if (args.len >= 2) args[1] else .{ .void = {} };
    const flags_arg: Types.Value = if (args.len >= 3) args[2] else .{ .void = {} };
    var pattern_str: []const u8 = this.pattern;
    if (pattern_arg != .void) {
        if (pattern_arg == .regexp) {
            if (flags_arg != .void) {
                _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot supply flags when constructing one RegExp from another" });
                return .{ .void = {} };
            }
            pattern_str = pattern_arg.regexp.source;
        } else {
            pattern_str = toStringArg(env, pattern_arg) orelse return .{ .void = {} };
        }
    }
    var flags_str: []const u8 = this.flags;
    if (flags_arg != .void) {
        flags_str = toStringArg(env, flags_arg) orelse return .{ .void = {} };
    }
    const fresh = Types.RegExpValue.init(env.allocator, pattern_str, flags_str) catch {
        _ = errorMod.throwError(env, "SyntaxError", .{ .string = "Invalid RegExp pattern" });
        return .{ .void = {} };
    };
    _ = getOrCompile(fresh) catch {
        fresh.deinit();
        _ = errorMod.throwError(env, "SyntaxError", .{ .string = "Invalid RegExp pattern" });
        return .{ .void = {} };
    };
    const extras = this.extras;
    const old_prototype = this.prototype;
    const old_prototype_set = this.prototype_set;
    const old_pattern = this.pattern;
    const old_source = this.source;
    const old_flags = this.flags;
    const old_cache = this.cache;
    const old_cached = this.cached;
    const old_cached_deinit = this.cached_deinit;
    this.* = fresh.*;
    this.extras = extras;
    this.prototype = old_prototype;
    this.prototype_set = old_prototype_set;
    this.last_index = 0;
    this.last_index_raw = .{ .integer = 0 };
    this.last_index_writable = true;
    // `fresh` shell is now owned by `this`; free the shell and the
    // replaced strings/cache instead of leaking them.
    env.allocator.destroy(fresh);
    env.allocator.free(old_pattern);
    env.allocator.free(old_source);
    env.allocator.free(old_flags);
    if (old_cached) |c| {
        if (old_cached_deinit) |cleanup| cleanup(c, env.allocator);
    }
    _ = old_cache;
    return .{ .value = args[0] };
}

const REGEXP_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "compile", .func = RegExpCompile, .length = 2 },
    .{ .name = "test", .func = RegExpTest, .length = 1 },
    .{ .name = "exec", .func = RegExpExec, .length = 1 },
    .{ .name = "toString", .func = RegExpToString, .length = 0 },
    .{ .name = "@@match", .func = RegExpMatch, .length = 1 },
    .{ .name = "@@matchAll", .func = RegExpMatchAll, .length = 1 },
    .{ .name = "@@replace", .func = RegExpReplace, .length = 2 },
    .{ .name = "@@search", .func = RegExpSearch, .length = 1 },
    .{ .name = "@@split", .func = RegExpSplit, .length = 2 },
    .{ .name = "@@speciesGet", .func = getSpeciesAccessor, .length = 0, .on_prototype = false },
};

pub const REGEXP_OBJECT = Types.BuiltinObjectImpl{
    .name = "RegExp",
    .methods = &REGEXP_METHODS,
    .statics = &[_]Types.BuiltinMethod{
        .{ .name = "escape", .func = RegExpEscape },
    },
};

/// Generic property read for the RegExp.prototype accessors: regexp
/// values use their slots, other objects resolve through their
/// prototype chain (invoking getters).
fn getGenericProp(env: *Types.Environment, this: Types.Value, name: []const u8) Types.Value {
    if (this == .regexp) return getPropertyEnv(env, this.regexp, name) catch return .{ .void = {} };
    if (this == .array) {
        if (std.mem.eql(u8, name, "length")) return .{ .integer = @as(i64, @intCast(this.array.elements.items.len)) };
        if (std.fmt.parseInt(usize, name, 10) catch null) |idx| {
            if (idx < this.array.elements.items.len) {
                const el = this.array.elements.items[idx];
                if (el != .hole) return el;
                return .{ .void = {} };
            }
        }
        if (this.array.extras) |extras| {
            // An own property (even with value undefined, as exec results
            // carry for `groups`) shadows the prototype chain.
            if (extras.properties.contains(name)) return getGenericProp(env, .{ .js_object = extras }, name);
        }
        // Inherited properties resolve through the array's prototype
        // chain (e.g. an exec result without own `groups` finds
        // Array.prototype.groups, per Get(result, "groups")).
        var cur: ?*Ast.ObjectValue = if (this.array.prototype_set) this.array.prototype else env.arrayPrototype();
        while (cur) |o| {
            if (o.properties.get(name)) |v| {
                if (accessorPartOf(v, "get")) |getter| {
                    if (getter == .js_object or getter == .function or getter == .closure) {
                        return callFunctionValue(getter, &.{}, env, this) catch return .{ .void = {} };
                    }
                    return .{ .void = {} };
                }
                if (isAccessorMarker(v)) return .{ .void = {} };
                return v;
            }
            cur = o.prototype;
        }
        return .{ .void = {} };
    }
    if (this == .string) {
        if (std.mem.eql(u8, name, "length")) return .{ .integer = @as(i64, @intCast(utf16LenOf(this.string))) };
        if (std.fmt.parseInt(usize, name, 10) catch null) |idx| {
            const s = this.string;
            if (idx < utf16LenOf(s)) {
                const b0 = byteOffsetForCodeUnit(s, idx);
                const b1 = byteOffsetForCodeUnit(s, idx + 1);
                const owned = env.allocator.dupe(u8, s[b0..b1]) catch return .{ .void = {} };
                env.owned_strings.append(env.allocator, owned) catch {};
                return .{ .string = owned };
            }
        }
        return .{ .void = {} };
    }
    if (this == .object) {
        const impl: *const Types.BuiltinObjectImpl = @ptrCast(@alignCast(this.object));
        if (std.mem.eql(u8, impl.name, "RegExp") and std.mem.eql(u8, name, "@@species")) {
            return makeSpeciesGetterValue(env);
        }
        return .{ .void = {} };
    }
    if (this == .function or this == .closure) {
        const node: *Ast.Node = switch (this) {
            .function => @ptrCast(@alignCast(this.function)),
            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
            else => unreachable,
        };
        if (env.getFunctionProperty(node, name)) |v| {
            if (accessorPartOf(v, "get")) |getter| {
                if (getter == .js_object or getter == .function or getter == .closure) {
                    return callFunctionValue(getter, &.{}, env, this) catch return .{ .void = {} };
                }
                return .{ .void = {} };
            }
            if (isAccessorMarker(v)) return .{ .void = {} };
            return v;
        }
        var fcur: ?*Ast.ObjectValue = env.getBuiltinPrototype("Function");
        while (fcur) |o| {
            if (o.properties.get(name)) |v| {
                if (accessorPartOf(v, "get")) |getter| {
                    if (getter == .js_object or getter == .function or getter == .closure) {
                        return callFunctionValue(getter, &.{}, env, this) catch return .{ .void = {} };
                    }
                    return .{ .void = {} };
                }
                if (isAccessorMarker(v)) return .{ .void = {} };
                return v;
            }
            fcur = o.prototype;
        }
        return .{ .void = {} };
    }
    if (this != .js_object) return .{ .void = {} };
    var cur: ?*Ast.ObjectValue = this.js_object;
    while (cur) |o| {
        if (o.properties.get(name)) |v| {
            if (v == .js_object) {
                if (v.js_object.slotGet("@@native")) |tag| {
                    if (tag == .string and std.mem.eql(u8, tag.string, "Accessor")) {
                        if (v.js_object.properties.get("get")) |getter| {
                            if (getter == .js_object or getter == .function or getter == .closure) {
                                return callFunctionValue(getter, &.{}, env, this) catch return .{ .void = {} };
                            }
                        }
                        return .{ .void = {} };
                    }
                }
            }
            return v;
        }
        cur = o.prototype;
    }
    return .{ .void = {} };
}

/// Generic [[Get]] used by the RegExp constructor for regexp-like objects.
pub fn getGenericPropPub(env: *Types.Environment, this: Types.Value, name: []const u8) Types.Value {
    return getGenericProp(env, this, name);
}

/// ToBoolean for generic values.
pub fn truthyValue(v: Types.Value) bool {
    return genericTruthy(v);
}

/// ToString for generic @@match/@@search arguments. Returns null with
/// env.throw_hit set on failure.
fn toStringArg(env: *Types.Environment, v: Types.Value) ?[]const u8 {
    if (v == .string) return v.string;
    if (v == .symbol) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
        return null;
    }
    const prim = if (isObjectValue(v)) blk: {
        // ToString uses the string hint (toString before valueOf).
        const p = @import("../../evaluator.zig").toPrimitiveStringHint(v, env) catch return null;
        if (env.throw_hit) return null;
        break :blk p;
    } else v;
    if (isObjectValue(prim)) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot convert object to primitive value" });
        return null;
    }
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(env.allocator);
    coercion.appendToString(env.allocator, &buf, prim) catch return null;
    const owned = buf.toOwnedSlice(env.allocator) catch return null;
    env.owned_strings.append(env.allocator, owned) catch {};
    return owned;
}

/// ToUint32 for @@split's limit argument.
fn toUint32Arg(env: *Types.Environment, v: Types.Value) ?u64 {
    const prim = if (isObjectValue(v)) blk: {
        const p = @import("../../evaluator.zig").toPrimitiveNumberHint(v, env) catch return null;
        if (env.throw_hit) return null;
        break :blk p;
    } else v;
    const n: f64 = switch (prim) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) @as(f64, 1) else 0,
        .null => 0,
        .void => std.math.nan(f64),
        .string => |s| coercion.stringToNumber(s),
        .big_int => {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot convert a BigInt value to a number" });
            return null;
        },
        .symbol => {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a number" });
            return null;
        },
        else => std.math.nan(f64),
    };
    if (std.math.isNan(n) or std.math.isInf(n)) return 0;
    const trunc_n = @trunc(n);
    const m = @mod(trunc_n, 4294967296.0);
    return @intFromFloat(m);
}

/// ToLength for a generic lastIndex read.
fn toLengthArg(env: *Types.Environment, v: Types.Value) ?f64 {
    const prim = if (isObjectValue(v)) blk: {
        const p = @import("../../evaluator.zig").toPrimitiveNumberHint(v, env) catch return null;
        if (env.throw_hit) return null;
        break :blk p;
    } else v;
    const n: f64 = switch (prim) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) @as(f64, 1) else 0,
        .null => 0,
        .void => std.math.nan(f64),
        .string => |s| coercion.stringToNumber(s),
        .big_int => {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot convert a BigInt value to a number" });
            return null;
        },
        .symbol => {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot convert a Symbol value to a number" });
            return null;
        },
        else => std.math.nan(f64),
    };
    if (std.math.isNan(n) or n <= 0) return 0;
    if (n >= 9007199254740991.0) return 9007199254740991.0;
    return @trunc(n);
}

fn setPropGeneric(env: *Types.Environment, this: Types.Value, name: []const u8, val: Types.Value) bool {
    if (this == .regexp) {
        const ok = setPropertyEnv(env, this.regexp, name, val) catch return false;
        if (!ok) {
            _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot set property on RegExp object" });
            return false;
        }
        return true;
    }
    const target: ?*Ast.ObjectValue = switch (this) {
        .js_object => |o| o,
        .array => |arr| blk: {
            if (arr.extras == null) {
                // Owned by the array (freed in ArrayObject.deinit), not the env.
                arr.extras = Ast.ObjectValue.init(env.allocator) catch break :blk null;
            }
            break :blk arr.extras;
        },
        else => null,
    };
    const obj = target orelse {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot set property on non-object" });
        return false;
    };
    // Invoke a setter found in the chain, if any.
    var cur: ?*Ast.ObjectValue = obj;
    while (cur) |o| {
        if (o.properties.get(name)) |existing| {
            if (existing == .js_object) {
                if (existing.js_object.slotGet("@@native")) |tag| {
                    if (tag == .string and std.mem.eql(u8, tag.string, "Accessor")) {
                        if (existing.js_object.properties.get("set")) |setter| {
                            if (setter == .js_object or setter == .function or setter == .closure) {
                                var setter_args = [_]Types.Value{val};
                                _ = callFunctionValue(setter, setter_args[0..], env, this) catch return false;
                                if (env.throw_hit) return false;
                                return true;
                            }
                        }
                        // Getter-only accessor: Set with Throw=true fails.
                        _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot set property without a setter" });
                        return false;
                    }
                }
            }
            if (!o.descriptorOf(name).writable) {
                _ = errorMod.throwError(env, "TypeError", .{ .string = "Cannot set property without a setter" });
                return false;
            }
            break;
        }
        cur = o.prototype;
    }
    obj.properties.put(name, val) catch return false;
    return true;
}

/// RegExpExec abstract operation for generic receivers: call an
/// `exec` method if callable, else run the intrinsic on a regexp.
/// Returns null with env.throw_hit set on failure.
fn effectiveExecIsBuiltin(env: *Types.Environment, regexp: *Types.RegExpValue) bool {
    var cur = effectivePrototype(env, regexp);
    while (cur) |o| {
        if (o.properties.get("exec")) |v| {
            if (v != .js_object) return false;
            const bn = v.js_object.slotGet("@@builtin") orelse return false;
            const mn = v.js_object.slotGet("@@method") orelse return false;
            return bn == .string and std.mem.eql(u8, bn.string, "RegExp") and mn == .string and std.mem.eql(u8, mn.string, "exec");
        }
        cur = o.prototype;
    }
    return false;
}

fn callExecGeneric(env: *Types.Environment, this: Types.Value, input: []const u8) ?Types.Value {
    // Clean RegExp (no own `exec`, effective prototype exec still the
    // builtin): RegExpExec runs the intrinsic directly instead of
    // dispatching through the prototype method. A subclass overriding
    // `exec` on its prototype must dispatch instead.
    if (this == .regexp and !hasOwn(this.regexp, "exec") and effectiveExecIsBuiltin(env, this.regexp)) {
        var exec_args = [_]Types.Value{ this, .{ .string = input } };
        const r = callExec(exec_args[0..], env) catch return null;
        if (env.throw_hit) return null;
        return r;
    }
    const exec_val = getGenericProp(env, this, "exec");
    if (env.throw_hit) return null;
    if (@import("../../evaluator.zig").isCallableValue(exec_val)) {
        var one_arg = [_]Types.Value{.{ .string = input }};
        const result = callFunctionValue(exec_val, one_arg[0..], env, this) catch return null;
        if (env.throw_hit) return null;
        return result;
    }
    if (this == .regexp) {
        var exec_args = [_]Types.Value{ this, .{ .string = input } };
        const r = callExec(exec_args[0..], env) catch return null;
        if (env.throw_hit) return null;
        return r;
    }
    _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExpExec called on non-RegExp object without callable exec" });
    return null;
}

fn genericTruthy(v: Types.Value) bool {
    return switch (v) {
        .boolean => |b| b,
        .integer => |i| i != 0,
        .float => |f| f != 0 and !std.math.isNan(f),
        .string => |s| s.len > 0,
        .big_int => |b| !b.value.eqlZero(),
        .void, .null => false,
        else => true,
    };
}

pub fn isObjectValue(v: Types.Value) bool {
    return switch (v) {
        .js_object, .array, .function, .closure, .regexp, .object, .generator, .iterator, .array_iterator => true,
        else => false,
    };
}

fn accessorThis(args: []Types.Value, env: *Types.Environment) ?Types.Value {
    if (args.len == 0 or !isObjectValue(args[0])) {
        _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype accessor called on incompatible receiver" });
        return null;
    }
    return args[0];
}

fn isRegExpPrototype(env: *Types.Environment, this: Types.Value) bool {
    if (this != .js_object) return false;
    const proto = env.getBuiltinPrototype("RegExp") orelse return false;
    return proto == this.js_object;
}

fn getSourceAccessor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const this = accessorThis(args, env) orelse return .{ .void = {} };
    if (this == .regexp) return .{ .value = .{ .string = this.regexp.source } };
    if (isRegExpPrototype(env, this)) return .{ .value = .{ .string = "(?:)" } };
    _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype.source getter called on non-RegExp object" });
    return .{ .void = {} };
}

fn getFlagsAccessor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const this = accessorThis(args, env) orelse return .{ .void = {} };
    // No RegExp shortcut: the spec getter composes the flags from
    // Get(R, "hasIndices"/"global"/...) even for genuine RegExps, so
    // own properties shadowing those names are observed (and their
    // getters can throw). For a clean RegExp the reads resolve to the
    // internal slots through getPropertyEnv.
    const has_indices = genericTruthy(getGenericProp(env, this, "hasIndices"));
    if (env.throw_hit) return .{ .void = {} };
    const global = genericTruthy(getGenericProp(env, this, "global"));
    if (env.throw_hit) return .{ .void = {} };
    const ignore_case = genericTruthy(getGenericProp(env, this, "ignoreCase"));
    if (env.throw_hit) return .{ .void = {} };
    const multiline = genericTruthy(getGenericProp(env, this, "multiline"));
    if (env.throw_hit) return .{ .void = {} };
    const dot_all = genericTruthy(getGenericProp(env, this, "dotAll"));
    if (env.throw_hit) return .{ .void = {} };
    const unicode = genericTruthy(getGenericProp(env, this, "unicode"));
    if (env.throw_hit) return .{ .void = {} };
    const unicode_sets = genericTruthy(getGenericProp(env, this, "unicodeSets"));
    if (env.throw_hit) return .{ .void = {} };
    const sticky = genericTruthy(getGenericProp(env, this, "sticky"));
    if (env.throw_hit) return .{ .void = {} };
    var buf: [8]u8 = undefined;
    var len: usize = 0;
    if (has_indices) { buf[len] = 'd'; len += 1; }
    if (global) { buf[len] = 'g'; len += 1; }
    if (ignore_case) { buf[len] = 'i'; len += 1; }
    if (multiline) { buf[len] = 'm'; len += 1; }
    if (dot_all) { buf[len] = 's'; len += 1; }
    if (unicode) { buf[len] = 'u'; len += 1; }
    if (unicode_sets) { buf[len] = 'v'; len += 1; }
    if (sticky) { buf[len] = 'y'; len += 1; }
    const owned = env.allocator.dupe(u8, buf[0..len]) catch return .{ .value = .{ .string = "" } };
    env.owned_strings.append(env.allocator, owned) catch {};
    return .{ .value = .{ .string = owned } };
}

fn boolAccessor(comptime prop: []const u8) fn ([]Types.Value, *Types.Environment) Types.BuiltinResult {
    const S = struct {
        fn f(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
            const this = accessorThis(args, env) orelse return .{ .void = {} };
            if (this == .regexp) return .{ .value = getProperty(this.regexp, prop) };
            if (isRegExpPrototype(env, this)) return .{ .value = .{ .void = {} } };
            _ = errorMod.throwError(env, "TypeError", .{ .string = "RegExp.prototype getter called on non-RegExp object" });
            return .{ .void = {} };
        }
    };
    return S.f;
}

/// Internal method table behind the RegExp.prototype accessors
/// (`source`, `flags`, `global`, ...), installed by main.zig via
/// installPrototypeAccessor.
pub const REGEXP_ACCESSORS = Types.BuiltinObjectImpl{
    .name = "RegExpAccessors",
    .methods = &[_]Types.BuiltinMethod{
        .{ .name = "get source", .func = getSourceAccessor },
        .{ .name = "get flags", .func = getFlagsAccessor },
        .{ .name = "get global", .func = boolAccessor("global") },
        .{ .name = "get ignoreCase", .func = boolAccessor("ignoreCase") },
        .{ .name = "get multiline", .func = boolAccessor("multiline") },
        .{ .name = "get dotAll", .func = boolAccessor("dotAll") },
        .{ .name = "get unicode", .func = boolAccessor("unicode") },
        .{ .name = "get unicodeSets", .func = boolAccessor("unicodeSets") },
        .{ .name = "get sticky", .func = boolAccessor("sticky") },
        .{ .name = "get hasIndices", .func = boolAccessor("hasIndices") },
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

test "dollar matches only at end (ES) and empty backrefs match" {
    const dollar = try Types.RegExpValue.init(testing.allocator, "foo$", "");
    defer dollar.deinit();
    // ECMAScript `$` without /m matches only at the very end — unlike
    // Perl/Python there is no before-final-terminator rule.
    try testing.expect(testMatch("foo\n", dollar) == null);
    try testing.expect(testMatch("foo\r\n", dollar) == null);
    try testing.expect(testMatch("foo", dollar) != null);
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

