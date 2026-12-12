const std = @import("std");

pub const BuiltinObject = opaque {};
pub const AstNode = opaque {};

/// Decode one UTF-8 code point at `pos` by kind bits (CESU-8 encoded
/// surrogate halves decode to their own code unit). Invalid bytes
/// decode as themselves with length 1.
pub fn decodeUtf8At(s: []const u8, pos: usize) struct { cp: u32, len: usize } {
    const b = s[pos];
    if (b < 0x80) return .{ .cp = b, .len = 1 };
    const len: usize = if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else return .{ .cp = b, .len = 1 };
    if (pos + len > s.len) return .{ .cp = b, .len = 1 };
    var cp: u32 = b & (if (len == 4) @as(u32, 0x07) else if (len == 3) @as(u32, 0x0F) else @as(u32, 0x1F));
    for (s[pos + 1 .. pos + len]) |cont| {
        if (cont & 0xC0 != 0x80) return .{ .cp = b, .len = 1 };
        cp = (cp << 6) | (cont & 0x3F);
    }
    return .{ .cp = cp, .len = len };
}

/// JS string length: number of UTF-16 code units (astral code
/// points count 2, everything else 1) for a UTF-8 encoded string.
pub fn utf16Length(s: []const u8) usize {
    var units: usize = 0;
    var pos: usize = 0;
    while (pos < s.len) {
        const d = decodeUtf8At(s, pos);
        units += if (d.cp > 0xFFFF) @as(usize, 2) else 1;
        pos += d.len;
    }
    return units;
}

pub const ArrayObject = struct {
    allocator: std.mem.Allocator,
    elements: std.ArrayListAligned(Value, null),
    extras: ?*ObjectValue = null,
    /// Custom [[Prototype]] installed by Object.setPrototypeOf. When
    /// `prototype_set` is false the array inherits Array.prototype.
    prototype: ?*ObjectValue = null,
    prototype_set: bool = false,

    pub fn init(allocator: std.mem.Allocator) !*ArrayObject {
        const obj = try allocator.create(ArrayObject);
        obj.* = .{ .elements = .empty, .allocator = allocator };
        return obj;
    }

    pub fn initExtras(allocator: std.mem.Allocator) !*ArrayObject {
        const obj = try allocator.create(ArrayObject);
        const extras = try ObjectValue.init(allocator);
        obj.* = .{ .elements = .empty, .allocator = allocator, .extras = extras };
        return obj;
    }

    pub fn deinit(this: *ArrayObject) void {
        if (this.elements.capacity > 0) this.allocator.free(this.elements.allocatedSlice());
        if (this.extras) |e| e.deinit();
        this.allocator.destroy(this);
    }

    pub fn get(this: *ArrayObject, index: usize) ?Value {
        if (index >= this.elements.items.len) return null;
        return this.elements.items[index];
    }

    pub fn set(this: *ArrayObject, index: usize, value: Value) !void {
        if (index >= this.elements.items.len) {
            while (this.elements.items.len <= index) {
                try this.elements.append(this.allocator, .{ .hole = {} });
            }
        }
        this.elements.items[index] = value;
    }

    /// Enumerable own keys for for-in enumeration: present element indices
    /// ascending, then enumerable string keys from `extras` in insertion
    /// order (@@ internals skipped; canonical indices already covered by
    /// elements are not repeated). Registers the result in `arrays`;
    /// duped key strings are registered in `owned_strings` for teardown.
    pub fn collectForInKeys(this: *ArrayObject, env_allocator: std.mem.Allocator, arrays: *std.ArrayList(*ArrayObject), owned_strings: *std.ArrayList([]const u8)) !*ArrayObject {
        const keys_arr = try ArrayObject.init(env_allocator);
        errdefer keys_arr.deinit();

        for (this.elements.items, 0..) |element, i| {
            if (element == .hole) continue;
            var buf: [32]u8 = undefined;
            const key = std.fmt.bufPrint(&buf, "{d}", .{i}) catch continue;
            const owned = try env_allocator.dupe(u8, key);
            try owned_strings.append(env_allocator, owned);
            try keys_arr.elements.append(env_allocator, .{ .string = owned });
        }
        if (this.extras) |extras| {
            var it = extras.properties.iterator();
            while (it.next()) |entry| {
                const key = entry.key_ptr.*;
                if (key.len >= 2 and std.mem.eql(u8, key[0..2], "@@")) continue;
                if (!extras.descriptorOf(key).enumerable) continue;
                if (std.fmt.parseInt(usize, key, 10)) |num| {
                    var buf: [32]u8 = undefined;
                    const canonical = std.fmt.bufPrint(&buf, "{d}", .{num}) catch "_";
                    if (num < 4294967295 and std.mem.eql(u8, key, canonical)) {
                        // Covered by the element slot when present.
                        if (num < this.elements.items.len and this.elements.items[num] != .hole) continue;
                    }
                } else |_| {}
                const owned = try env_allocator.dupe(u8, key);
                try owned_strings.append(env_allocator, owned);
                try keys_arr.elements.append(env_allocator, .{ .string = owned });
            }
        }
        try arrays.append(env_allocator, keys_arr);
        return keys_arr;
    }
};

pub const ObjectValue = struct {
    allocator: std.mem.Allocator,
    properties: StringHashMap,

    /// Back-pointer to this object's prototype (the next link in the
    /// chain). Used by getPropChain / lookupInChain to follow the
    /// prototype chain during property lookup and method dispatch.
    /// `null` means this object has no prototype (e.g. Object.create(null),
    /// or the chain terminal at Object.prototype).
    prototype: ?*ObjectValue = null,

    /// Object integrity state used by Object.freeze/seal/preventExtensions.
    /// Lou does not yet block writes to frozen objects; the flags power the
    /// introspection helpers (isFrozen/isSealed/isExtensible).
    extensible: bool = true,
    sealed: bool = false,
    frozen: bool = false,

    /// Per-property attributes set by Object.defineProperty. Properties
    /// inserted through normal assignment do not need an entry: callers
    /// treat a missing entry as the ES default (all attributes true).
    descriptors: std.StringArrayHashMapUnmanaged(PropertyDescriptor) = .{},

    /// Private class element storage for this object (brand map):
    /// keys are private names `#x`, values are fields/methods/accessors.
    /// Never enumerable/own-property visible.
    private_brands: std.StringArrayHashMapUnmanaged(Value) = .{},

    /// Internal slots (ECMA-262 [[SetData]], [[MapData]], [[DateValue]],
    /// [[NumberFormatData]], …): implementation state of builtin
    /// instances. Lives in a map separate from `properties`, so it is
    /// never consulted by property lookup, enumeration, descriptors or
    /// `in`, and a user string key like `"@@setValues"` cannot collide
    /// with or overwrite the real slot. Slot keys keep the historical
    /// `@@name` spelling so existing greps still find every site — what
    /// changed is the map, not the naming. Access via slotGet/slotSet.
    slots: std.StringArrayHashMapUnmanaged(Value) = .{},

    pub const PropertyDescriptor = struct {
        writable: bool = true,
        enumerable: bool = true,
        configurable: bool = true,

        pub const default: PropertyDescriptor = .{};
    };

    pub const StringHashMap = struct {
        map: std.StringArrayHashMapUnmanaged(Value),
        allocator: std.mem.Allocator,

        pub fn init(allocator: std.mem.Allocator) StringHashMap {
            return .{ .map = .{}, .allocator = allocator };
        }

        pub fn deinit(self: *StringHashMap) void {
            self.map.deinit(self.allocator);
        }

        pub fn get(self: *const StringHashMap, key: []const u8) ?Value {
            return self.map.get(key);
        }

        pub fn put(self: *StringHashMap, key: []const u8, value: Value) !void {
            try self.map.put(self.allocator, key, value);
        }

        pub fn contains(self: *const StringHashMap, key: []const u8) bool {
            return self.map.contains(key);
        }

        pub fn remove(self: *StringHashMap, key: []const u8) bool {
            const had = self.map.contains(key);
            if (had) _ = self.map.swapRemove(key);
            return had;
        }

        pub fn iterator(self: *const StringHashMap) std.StringArrayHashMapUnmanaged(Value).Iterator {
            return self.map.iterator();
        }
    };

    pub fn init(allocator: std.mem.Allocator) !*ObjectValue {
        return initWithProto(allocator, null);
    }

    /// Init an ObjectValue with an optional prototype link. Pass null
    /// for an object with no prototype (e.g. Object.create(null)).
    pub fn initWithProto(allocator: std.mem.Allocator, proto: ?*ObjectValue) !*ObjectValue {
        const obj = try allocator.create(ObjectValue);
        obj.* = .{ .allocator = allocator, .properties = StringHashMap.init(allocator), .prototype = proto };
        return obj;
    }

    pub fn deinit(this: *ObjectValue) void {
        this.properties.deinit();
        this.descriptors.deinit(this.allocator);
        this.private_brands.deinit(this.allocator);
        this.slots.deinit(this.allocator);
        this.allocator.destroy(this);
    }

    pub fn brandGet(this: *ObjectValue, name: []const u8) ?Value {
        return this.private_brands.get(name);
    }

    pub fn brandSet(this: *ObjectValue, name: []const u8, value: Value) !void {
        try this.private_brands.put(this.allocator, name, value);
    }

    pub fn brandHas(this: *ObjectValue, name: []const u8) bool {
        return this.private_brands.contains(name);
    }

    /// Read an internal slot. Slots are implementation-only state:
    /// property lookup never falls through to them.
    pub fn slotGet(this: *const ObjectValue, key: []const u8) ?Value {
        return this.slots.get(key);
    }

    pub fn slotSet(this: *ObjectValue, key: []const u8, value: Value) !void {
        try this.slots.put(this.allocator, key, value);
    }

    pub fn slotHas(this: *const ObjectValue, key: []const u8) bool {
        return this.slots.contains(key);
    }

    pub fn slotRemove(this: *ObjectValue, key: []const u8) void {
        _ = this.slots.swapRemove(key);
    }

    /// First slot value for `key` walking the prototype chain.
    pub fn slotChainGet(this: *const ObjectValue, key: []const u8) ?Value {
        var cur: ?*const ObjectValue = this;
        while (cur) |o| {
            if (o.slotGet(key)) |v| return v;
            cur = o.prototype;
        }
        return null;
    }

    /// Whether any link in the prototype chain has `key` as a user
    /// property (own slots/property lookup semantics stay separate).
    pub fn hasPropertyInChain(this: *const ObjectValue, key: []const u8) bool {
        var cur: ?*const ObjectValue = this;
        while (cur) |o| {
            if (o.properties.get(key) != null) return true;
            cur = o.prototype;
        }
        return false;
    }

    /// Attributes for an own property. A missing entry means the
    /// property was created by assignment and still has the ES defaults.
    pub fn descriptorOf(this: *const ObjectValue, key: []const u8) PropertyDescriptor {
        if (this.descriptors.get(key)) |desc| return desc;
        if (this.frozen) return .{ .writable = false, .enumerable = true, .configurable = false };
        if (this.sealed) return .{ .writable = true, .enumerable = true, .configurable = false };
        return .{};
    }

    pub fn setDescriptor(this: *ObjectValue, key: []const u8, desc: PropertyDescriptor) !void {
        try this.descriptors.put(this.allocator, key, desc);
    }

    /// Mark every own non-@@ property non-enumerable. For builtin
    /// instances whose state lives in own properties (Set `values`,
    /// Map `entries`, Date `timestamp_ms`, Intl resolved options):
    /// the slots stay readable/writable by the implementation but no
    /// longer leak into Object.keys / for...in / JSON.stringify.
    pub fn hideInternalKeys(this: *ObjectValue) void {
        var it = this.properties.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            if (std.mem.startsWith(u8, key, "@@")) continue;
            this.setDescriptor(key, .{ .writable = true, .enumerable = false, .configurable = true }) catch {};
        }
    }

    pub fn removeDescriptor(this: *ObjectValue, key: []const u8) void {
        _ = this.descriptors.swapRemove(key);
    }

    /// Returns keys in ES for-in enumeration order:
    /// 1. Integer indices (parseable as non-negative integer) in ascending numeric order
    /// 2. String keys in insertion order (skipping @@-prefixed internal keys)
    /// The result is an ArrayObject whose elements are .string Values (the key names).
    pub fn getForInKeys(this: *ObjectValue, env_allocator: std.mem.Allocator, arrays: *std.ArrayList(*ArrayObject)) !*ArrayObject {
        return this.collectKeys(env_allocator, arrays, true);
    }

    /// Own keys including non-enumerable properties, used by
    /// `Object.getOwnPropertyNames` and `Reflect.ownKeys`.
    pub fn getOwnKeys(this: *ObjectValue, env_allocator: std.mem.Allocator, arrays: *std.ArrayList(*ArrayObject)) !*ArrayObject {
        return this.collectKeys(env_allocator, arrays, false);
    }

    fn collectKeys(this: *ObjectValue, env_allocator: std.mem.Allocator, arrays: *std.ArrayList(*ArrayObject), only_enumerable: bool) !*ArrayObject {
        const keys_arr = try ArrayObject.init(env_allocator);
        errdefer keys_arr.deinit();

        var int_keys = try std.ArrayList(struct { key: []const u8, num: usize }).initCapacity(env_allocator, 0);
        defer int_keys.deinit(env_allocator);
        var str_keys = try std.ArrayList([]const u8).initCapacity(env_allocator, 0);
        defer str_keys.deinit(env_allocator);

        var it = this.properties.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            // Skip internal @@-prefixed keys
            if (key.len >= 2 and std.mem.eql(u8, key[0..2], "@@")) continue;
            if (only_enumerable and !this.descriptorOf(key).enumerable) continue;
            // Try parse as non-negative integer index.
            // Must be canonical (no leading zeros except "0" itself)
            // per ES 7.3.23 - only canonical numeric strings are array indices.
            if (std.fmt.parseInt(usize, key, 10)) |num| {
                var buf: [32]u8 = undefined;
                const canonical = std.fmt.bufPrint(&buf, "{d}", .{num}) catch "_";
                // ECMAScript array indices are < 2^32 - 1, so 4294967295
                // and larger are plain string keys, not integer keys.
                if (num < 4294967295 and std.mem.eql(u8, key, canonical)) {
                    try int_keys.append(env_allocator, .{ .key = key, .num = num });
                } else {
                    try str_keys.append(env_allocator, key);
                }
            } else |_| {
                try str_keys.append(env_allocator, key);
            }
        }

        // Sort integer keys by numeric value ascending
        std.mem.sort(
            @TypeOf(int_keys.items[0]),
            int_keys.items,
            {},
            struct {
                fn lt(_: void, a: @TypeOf(int_keys.items[0]), b: @TypeOf(int_keys.items[0])) bool {
                    return a.num < b.num;
                }
            }.lt,
        );

        // Append integer keys first (already sorted ascending)
        for (int_keys.items) |ik| {
            try keys_arr.elements.append(env_allocator, .{ .string = ik.key });
        }

        // Append string keys in insertion order
        for (str_keys.items) |sk| {
            try keys_arr.elements.append(env_allocator, .{ .string = sk });
        }

        try arrays.append(env_allocator, keys_arr);
        return keys_arr;
    }
};

/// A closure: a function (AST node) coupled with the environment it was
/// defined in (its lexical scope). Used when a function is defined inside
/// another function and needs to capture variables from the outer scope.
pub const ClosureValue = struct {
    func_node: *AstNode,
    /// Heap-allocated Environment that serves as the closure's lexical
    /// scope. Owned by this ClosureValue — deinit calls release().
    env: *anyopaque,
    allocator: std.mem.Allocator,

    /// The `env` parameter must be a heap-allocated `*Environment` that
    /// this ClosureValue takes shared ownership of (via retain).
    pub fn init(allocator: std.mem.Allocator, func_node: *AstNode, env: *anyopaque) !*ClosureValue {
        const obj = try allocator.create(ClosureValue);
        obj.* = .{ .func_node = func_node, .env = env, .allocator = allocator };
        // Take shared ownership of the captured environment.
        const e: *@import("../environment.zig").Environment = @ptrCast(@alignCast(env));
        e.retain();
        // Track in the root environment's global closures list so the
        // closure is freed at program exit even if never stored in a
        // values HashMap (e.g. immediately-consumed closures).
        e.closures.append(e.allocator, obj) catch {};
        return obj;
    }

    pub fn deinit(this: *ClosureValue) void {
        const e: *@import("../environment.zig").Environment = @ptrCast(@alignCast(this.env));
        e.release();
        this.allocator.destroy(this);
    }
};

pub const ArrayIterator = struct {
    allocator: std.mem.Allocator,
    source: *ArrayObject,
    index: usize,
    key_mode: bool,
    value_mode: bool,

    pub fn init(allocator: std.mem.Allocator, source: *ArrayObject) !*ArrayIterator {
        const obj = try allocator.create(ArrayIterator);
        obj.* = .{ .allocator = allocator, .source = source, .index = 0, .key_mode = false, .value_mode = false };
        return obj;
    }

    pub fn initKeys(allocator: std.mem.Allocator, source: *ArrayObject) !*ArrayIterator {
        const obj = try allocator.create(ArrayIterator);
        obj.* = .{ .allocator = allocator, .source = source, .index = 0, .key_mode = true, .value_mode = false };
        return obj;
    }

    pub fn initValues(allocator: std.mem.Allocator, source: *ArrayObject) !*ArrayIterator {
        const obj = try allocator.create(ArrayIterator);
        obj.* = .{ .allocator = allocator, .source = source, .index = 0, .key_mode = false, .value_mode = true };
        return obj;
    }

    pub fn deinit(this: *ArrayIterator) void {
        this.allocator.destroy(this);
    }

    pub fn next(this: *ArrayIterator, allocator: std.mem.Allocator, arrays: *std.ArrayList(*ArrayObject), objects: *std.ArrayList(*ObjectValue)) Value {
        var result = ObjectValue.init(allocator) catch return .{ .void = {} };
        errdefer result.deinit();

        if (this.index >= this.source.elements.items.len) {
            result.properties.put("value", .{ .void = {} }) catch {};
            result.properties.put("done", .{ .boolean = true }) catch {};
            objects.append(allocator, result) catch {
                result.deinit();
                return .{ .void = {} };
            };
            return .{ .js_object = result };
        }

        const element: Value = if (this.source.elements.items[this.index] == .hole) Value{ .void = {} } else this.source.elements.items[this.index];

        if (this.value_mode) {
            result.properties.put("value", element) catch {
                return .{ .void = {} };
            };
        } else if (this.key_mode) {
            result.properties.put("value", .{ .integer = @intCast(this.index) }) catch {
                return .{ .void = {} };
            };
        } else {
            var pair = ArrayObject.init(allocator) catch return .{ .void = {} };
            pair.elements.append(allocator, .{ .integer = @intCast(this.index) }) catch {
                pair.deinit();
                return .{ .void = {} };
            };
            pair.elements.append(allocator, element) catch {
                pair.deinit();
                return .{ .void = {} };
            };
            arrays.append(allocator, pair) catch {
                pair.deinit();
                return .{ .void = {} };
            };
            result.properties.put("value", .{ .array = pair }) catch {
                return .{ .void = {} };
            };
        }
        result.properties.put("done", .{ .boolean = false }) catch {
            return .{ .void = {} };
        };
        objects.append(allocator, result) catch {
            result.deinit();
            return .{ .void = {} };
        };

        this.index += 1;
        return .{ .js_object = result };
    }
};

pub const SymbolValue = struct {
    id: u64,
    /// User-visible description (`Symbol.iterator` for well-known symbols).
    description: []const u8,
    /// Property-key fragment (`iterator` for well-known symbols); differs
    /// from `description` only for the well-known set.
    property_key: []const u8,
    /// False for `Symbol()`: its description is undefined even though the
    /// internal string is empty (Symbol("").description is "").
    description_defined: bool = true,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, id: u64, description: []const u8) !*SymbolValue {
        return initWithKey(allocator, id, description, description);
    }

    pub fn initWithKey(allocator: std.mem.Allocator, id: u64, description: []const u8, property_key: []const u8) !*SymbolValue {
        const sym = try allocator.create(SymbolValue);
        errdefer allocator.destroy(sym);
        const desc = try allocator.dupe(u8, description);
        errdefer allocator.free(desc);
        const key = try allocator.dupe(u8, property_key);
        sym.* = .{ .id = id, .description = desc, .property_key = key, .allocator = allocator };
        return sym;
    }

    pub fn deinit(this: *SymbolValue) void {
        this.allocator.free(this.description);
        this.allocator.free(this.property_key);
        this.allocator.destroy(this);
    }
};

pub const WellKnownSymbol = enum(u64) {
    iterator = 0,
    match = 1,
    replace = 2,
    search = 3,
    split = 4,
    hasInstance = 5,
    toPrimitive = 6,
    toStringTag = 7,
    species = 8,
    dispose = 9,
    asyncDispose = 10,
    asyncIterator = 11,
    unscopables = 12,
    matchAll = 13,
    isConcatSpreadable = 14,
};

pub fn symbolPropertyName(allocator: std.mem.Allocator, description: []const u8) ![]const u8 {
    const full = try std.fmt.allocPrint(allocator, "@@{s}", .{description});
    return full;
}

/// Builds the `RegExp.prototype.source` string: the pattern with `/` and
/// line terminators escaped, or `(?:)` for the empty pattern (ES 22.2.6.13).
fn escapeRegExpSource(allocator: std.mem.Allocator, pattern: []const u8) ![]const u8 {
    if (pattern.len == 0) return allocator.dupe(u8, "(?:)");
    var out = try std.ArrayList(u8).initCapacity(allocator, pattern.len);
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < pattern.len) {
        const c = pattern[i];
        switch (c) {
            '/' => {
                // Only add a backslash when the slash is not already escaped.
                var backslashes: usize = 0;
                var j = i;
                while (j > 0 and pattern[j - 1] == '\\') : (j -= 1) backslashes += 1;
                if (backslashes % 2 == 0) try out.append(allocator, '\\');
                try out.append(allocator, '/');
                i += 1;
            },
            '\n' => {
                try out.appendSlice(allocator, "\\n");
                i += 1;
            },
            '\r' => {
                try out.appendSlice(allocator, "\\r");
                i += 1;
            },
            0xE2 => {
                if (i + 2 < pattern.len and pattern[i + 1] == 0x80 and (pattern[i + 2] == 0xA8 or pattern[i + 2] == 0xA9)) {
                    try out.appendSlice(allocator, if (pattern[i + 2] == 0xA8) "\\u2028" else "\\u2029");
                    i += 3;
                } else {
                    try out.append(allocator, c);
                    i += 1;
                }
            },
            else => {
                try out.append(allocator, c);
                i += 1;
            },
        }
    }
    return out.toOwnedSlice(allocator);
}

pub const RegExpValue = struct {
    allocator: std.mem.Allocator,
    pattern: []const u8,
    /// Escaped `RegExp.prototype.source` form of `pattern`.
    source: []const u8,
    flags: []const u8,
    global: bool,
    ignore_case: bool,
    multiline: bool,
    dot_all: bool,
    unicode: bool,
    unicode_sets: bool,
    sticky: bool,
    has_indices: bool,
    /// Raw `lastIndex` property value as assigned by user code (the
    /// property is a plain writable data property; only exec/test
    /// convert it via ToLength).
    last_index: f64,
    /// Whether `lastIndex` is still writable (it becomes non-writable
    /// only via a legal Object.defineProperty). Internal exec writes
    /// bypass this flag via setLastIndexValue.
    last_index_writable: bool = true,
    /// The raw user-visible `lastIndex` value (whatever was assigned,
    /// object/string/etc.); exec converts it with ToLength on each use
    /// and internal writes replace it with the new numeric index.
    last_index_raw: Value = .{ .integer = 0 },
    /// Own properties beyond the internal slots (user assignments that
    /// OrdinarySet allows, and anything Object.defineProperty creates).
    /// `lastIndex` never lives here: it is a non-configurable own data
    /// property backed by the slot above. Owned by this value (freed in
    /// deinit), mirroring ArrayObject.extras.
    extras: ?*ObjectValue = null,
    /// Custom [[Prototype]] installed by subclassing (super() with a
    /// derived new.target) or Object.setPrototypeOf. When
    /// `prototype_set` is false the value inherits RegExp.prototype.
    prototype: ?*ObjectValue = null,
    prototype_set: bool = false,
    /// Root-environment compile cache. Null for standalone values and for
    /// values created before the cache exists; those compile privately.
    cache: ?*anyopaque = null,
    cached: ?*anyopaque = null,
    cached_deinit: ?*const fn (*anyopaque, std.mem.Allocator) void = null,

    pub fn init(allocator: std.mem.Allocator, pattern: []const u8, flags_str: []const u8) !*RegExpValue {
        const obj = try allocator.create(RegExpValue);
        errdefer allocator.destroy(obj);
        const pattern_dup = try allocator.dupe(u8, pattern);
        errdefer allocator.free(pattern_dup);
        const source = try escapeRegExpSource(allocator, pattern);
        errdefer allocator.free(source);
        var canonical: [8]u8 = undefined;
        var canonical_len: usize = 0;
        const canonical_flags = [_]struct { ch: u8 }{
            .{ .ch = 'd' }, .{ .ch = 'g' }, .{ .ch = 'i' }, .{ .ch = 'm' },
            .{ .ch = 's' }, .{ .ch = 'u' }, .{ .ch = 'v' }, .{ .ch = 'y' },
        };
        for (canonical_flags) |flag| {
            if (std.mem.indexOfScalar(u8, flags_str, flag.ch) != null) {
                canonical[canonical_len] = flag.ch;
                canonical_len += 1;
            }
        }
        const flags_dup = try allocator.dupe(u8, canonical[0..canonical_len]);
        obj.* = .{
            .allocator = allocator,
            .pattern = pattern_dup,
            .source = source,
            .flags = flags_dup,
            .global = std.mem.indexOfScalar(u8, flags_str, 'g') != null,
            .ignore_case = std.mem.indexOfScalar(u8, flags_str, 'i') != null,
            .multiline = std.mem.indexOfScalar(u8, flags_str, 'm') != null,
            .dot_all = std.mem.indexOfScalar(u8, flags_str, 's') != null,
            .unicode = std.mem.indexOfScalar(u8, flags_str, 'u') != null,
            .unicode_sets = std.mem.indexOfScalar(u8, flags_str, 'v') != null,
            .sticky = std.mem.indexOfScalar(u8, flags_str, 'y') != null,
            .has_indices = std.mem.indexOfScalar(u8, flags_str, 'd') != null,
            .last_index = 0,
            .cache = null,
            .cached = null,
        };
        return obj;
    }

    pub fn deinit(this: *RegExpValue) void {
        if (this.extras) |e| e.deinit();
        this.allocator.free(this.pattern);
        this.allocator.free(this.source);
        this.allocator.free(this.flags);
        if (this.cached) |c| {
            if (this.cached_deinit) |cleanup| {
                cleanup(c, this.allocator);
            }
        }
        this.allocator.destroy(this);
    }

    /// Effective search start for exec/test: trunc(lastIndex) clamped
    /// to [0, max u32] (ToLength; NaN and negatives become 0).
    pub fn lastIndex(this: *const RegExpValue) u32 {
        const v = this.last_index;
        if (std.math.isNan(v) or v <= 0) return 0;
        if (v >= @as(f64, std.math.maxInt(u32))) return std.math.maxInt(u32);
        return @intFromFloat(v);
    }

    pub fn lastIndexValue(this: *const RegExpValue) f64 {
        return this.last_index;
    }

    pub fn setLastIndex(this: *RegExpValue, idx: u32) void {
        this.last_index = @floatFromInt(idx);
        this.last_index_raw = .{ .integer = @intCast(idx) };
    }

    pub fn setLastIndexValue(this: *RegExpValue, value: f64) void {
        this.last_index = value;
        this.last_index_raw = if (!std.math.isNan(value) and @trunc(value) == value and value >= -9.0e15 and value <= 9.0e15)
            .{ .integer = @as(i64, @intFromFloat(value)) }
        else
            .{ .float = value };
    }
};

pub const BigIntValue = struct {
    allocator: std.mem.Allocator,
    value: std.math.big.int.Managed,

    pub fn init(allocator: std.mem.Allocator) !*BigIntValue {
        const obj = try allocator.create(BigIntValue);
        obj.* = .{
            .allocator = allocator,
            .value = try std.math.big.int.Managed.init(allocator),
        };
        return obj;
    }

    pub fn deinit(this: *BigIntValue) void {
        this.value.deinit();
        this.allocator.destroy(this);
    }

    pub fn fromString(allocator_: std.mem.Allocator, str: []const u8) !*BigIntValue {
        const obj = try allocator_.create(BigIntValue);
        obj.* = .{
            .allocator = allocator_,
            .value = try std.math.big.int.Managed.init(allocator_),
        };
        errdefer obj.deinit();

        // StringToBigInt / BigInt(string) semantics: trim whitespace, accept
        // 0x/0o/0b radix prefixes, empty string is 0n, and a sign is only
        // valid for decimal literals (BigInt("-0x10") throws).
        const trimmed = std.mem.trim(u8, str, " \t\n\r\x0b\x0c");
        if (trimmed.len == 0) {
            obj.value.setString(10, "0") catch return error.InvalidBigInt;
            return obj;
        }
        var body = trimmed;
        const has_sign = body[0] == '+' or body[0] == '-';
        const negative = body[0] == '-';
        if (has_sign) body = body[1..];
        var radix: u8 = 10;
        if (body.len >= 2 and body[0] == '0') {
            radix = switch (body[1]) {
                'x', 'X' => 16,
                'o', 'O' => 8,
                'b', 'B' => 2,
                else => 10,
            };
            if (radix != 10) {
                if (has_sign) return error.InvalidBigInt;
                body = body[2..];
            }
        }
        obj.value.setString(radix, body) catch return error.InvalidBigInt;
        if (negative) obj.value.negate();
        return obj;
    }

    /// Convert BigInt to its digit string (without `n` suffix). Caller owns the result.
    pub fn toString(self: *BigIntValue, allocator_: std.mem.Allocator) ![]const u8 {
        return self.value.toString(allocator_, 10, .lower);
    }

    /// Compare two BigInts. Returns .lt, .eq, or .gt.
    pub fn compare(a: *const BigIntValue, b: *const BigIntValue) std.math.Order {
        return std.math.big.int.Managed.order(a.value, b.value);
    }

    /// True if BigInt equals zero.
    pub fn eqlZero(self: *const BigIntValue) bool {
        return self.value.eqlZero();
    }

    /// Try to convert BigInt to i64. Returns false if it doesn't fit.
    pub fn toI64(self: *BigIntValue) ?i64 {
        // Slow path: convert via string. (We can't read raw limbs directly
        // without depending on internal API of std.math.big.int.Managed.)
        const s = self.value.toString(self.allocator, 10, .lower) catch return null;
        defer self.allocator.free(s);
        return std.fmt.parseInt(i64, s, 10) catch null;
    }

    /// Try to convert BigInt to the u64 bit pattern used by Atomics on
    /// BigInt64Array/BigUint64Array (modulo 2^64).
    pub fn toU64(self: *BigIntValue) ?u64 {
        const s = self.value.toString(self.allocator, 10, .lower) catch return null;
        defer self.allocator.free(s);
        if (s.len > 0 and s[0] == '-') {
            const i = std.fmt.parseInt(i64, s, 10) catch return null;
            return @bitCast(i);
        }
        return std.fmt.parseInt(u64, s, 10) catch null;
    }
};

pub const Value = union(enum) {
    float: f64,
    integer: i64,
    big_int: *BigIntValue,
    string: []const u8,
    boolean: bool,
    array: *ArrayObject,
    object: *const BuiltinObject,
    closure: *ClosureValue,
    iterator: *ArrayIterator,
    array_iterator: *ArrayObject,
    js_object: *ObjectValue,
    function: *AstNode,
    generator: *GeneratorObject,
    symbol: *SymbolValue,
    regexp: *RegExpValue,
    void: void,
    null: void,
    hole: void,
};

pub const GeneratorObject = struct {
    allocator: std.mem.Allocator,
    func_node: *AstNode, // The GeneratorDeclaration AST node
    params: []const []const u8,
    gen_env: ?*anyopaque, // Opaque pointer to the generator's persistent environment
    ip: usize, // Instruction pointer (index into body statements)
    done: bool,
    is_async: bool = false,
    /// Value supplied to the pending `.next(value)` call, if any.
    sent: ?Value = null,
    /// Name of the binding assigned from a just-suspended simple
    /// `x = yield ...` statement; the next sent value replaces the
    /// placeholder the yield expression returned while suspending.
    suspended_assign: ?[]const u8 = null,

    pub fn init(allocator: std.mem.Allocator, func_node: *AstNode, params: []const []const u8) !*GeneratorObject {
        const obj = try allocator.create(GeneratorObject);
        obj.* = .{
            .allocator = allocator,
            .func_node = func_node,
            .params = params,
            .gen_env = null,
            .ip = 0,
            .done = false,
        };
        return obj;
    }

    pub fn deinit(this: *GeneratorObject) void {
        // Note: gen_env lifecycle is managed externally by the Environment deinit chain.
        // See Environment.deinit() in environment.zig which frees gen_env before calling this.
        this.allocator.destroy(this);
    }
};

pub const BuiltinResult = union(enum) {
    value: Value,
    void,
};

/// Returns true if the value is callable (can be invoked as a function).
/// Callable types: .function, .closure, .generator.
pub fn isCallable(v: Value) bool {
    return switch (v) {
        .function, .closure, .generator => true,
        .js_object => |obj| obj.slotGet("@@callable") != null or obj.slotGet("@@class") != null,
        else => false,
    };
}

// === Unit tests for internal slots ===

test "slots: invisible to properties, own keys and same-name user keys" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    try obj.slotSet("@@setValues", .{ .integer = 42 });
    try std.testing.expectEqual(@as(i64, 42), obj.slotGet("@@setValues").?.integer);
    try std.testing.expect(obj.slotHas("@@setValues"));

    // Not a user property: same-name string key is independent storage.
    try std.testing.expect(obj.properties.get("@@setValues") == null);
    try obj.properties.put("@@setValues", .{ .integer = 7 });
    try std.testing.expectEqual(@as(i64, 7), obj.properties.get("@@setValues").?.integer);
    try std.testing.expectEqual(@as(i64, 42), obj.slotGet("@@setValues").?.integer);

    // Own-key enumeration does not surface slots (even unprefixed ones).
    try obj.slotSet("setValues", .{ .integer = 1 });
    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);
    const keys = try obj.getOwnKeys(allocator, &arrays);
    defer keys.deinit();
    // The user's @@setValues property is also skipped by collectKeys.
    try std.testing.expectEqual(@as(usize, 0), keys.elements.items.len);

    obj.slotRemove("@@setValues");
    try std.testing.expect(!obj.slotHas("@@setValues"));
    try std.testing.expect(obj.slotGet("@@setValues") == null);
}

// === Unit tests for getForInKeys ===

test "getForInKeys: integer keys sorted ascending, then string keys insertion order" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    // Insert in non-sorted order to verify sort
    try obj.properties.put("z", .{ .float = 1.0 });
    try obj.properties.put("2", .{ .float = 2.0 });
    try obj.properties.put("a", .{ .float = 3.0 });
    try obj.properties.put("10", .{ .float = 4.0 });
    try obj.properties.put("b", .{ .float = 5.0 });
    try obj.properties.put("0", .{ .float = 6.0 });

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);

    const keys = try obj.getForInKeys(allocator, &arrays);
    defer keys.deinit();

    // Expected: "0", "2", "10", "z", "a", "b"
    try std.testing.expectEqual(@as(usize, 6), keys.elements.items.len);
    try std.testing.expectEqualStrings("0", keys.elements.items[0].string);
    try std.testing.expectEqualStrings("2", keys.elements.items[1].string);
    try std.testing.expectEqualStrings("10", keys.elements.items[2].string);
    try std.testing.expectEqualStrings("z", keys.elements.items[3].string);
    try std.testing.expectEqualStrings("a", keys.elements.items[4].string);
    try std.testing.expectEqualStrings("b", keys.elements.items[5].string);
}

test "getForInKeys: non-canonical integer keys treated as strings" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    // "00" and "01" are NOT canonical — they must be treated as string keys
    try obj.properties.put("a", .{ .float = 1.0 });
    try obj.properties.put("00", .{ .float = 2.0 });
    try obj.properties.put("0", .{ .float = 3.0 });
    try obj.properties.put("01", .{ .float = 4.0 });
    try obj.properties.put("b", .{ .float = 5.0 });

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);

    const keys = try obj.getForInKeys(allocator, &arrays);
    defer keys.deinit();

    // Expected: "0" (int), then "a", "00", "01", "b" (strings in insertion order)
    try std.testing.expectEqual(@as(usize, 5), keys.elements.items.len);
    try std.testing.expectEqualStrings("0", keys.elements.items[0].string);
    try std.testing.expectEqualStrings("a", keys.elements.items[1].string);
    try std.testing.expectEqualStrings("00", keys.elements.items[2].string);
    try std.testing.expectEqualStrings("01", keys.elements.items[3].string);
    try std.testing.expectEqualStrings("b", keys.elements.items[4].string);
}

test "getForInKeys: @@-prefixed internal keys are skipped" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    try obj.properties.put("@@type", .{ .string = "MyType" });
    try obj.properties.put("@@iterator", .{ .float = 1.0 });
    try obj.properties.put("a", .{ .float = 2.0 });
    try obj.properties.put("1", .{ .float = 3.0 });
    try obj.properties.put("@@internal", .{ .float = 4.0 });

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);

    const keys = try obj.getForInKeys(allocator, &arrays);
    defer keys.deinit();

    // Expected: "1" (int), then "a" (string). No @@ keys.
    try std.testing.expectEqual(@as(usize, 2), keys.elements.items.len);
    try std.testing.expectEqualStrings("1", keys.elements.items[0].string);
    try std.testing.expectEqualStrings("a", keys.elements.items[1].string);
}

test "getForInKeys: only integer keys sorted ascending" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    try obj.properties.put("5", .{ .float = 1.0 });
    try obj.properties.put("1", .{ .float = 2.0 });
    try obj.properties.put("3", .{ .float = 3.0 });
    try obj.properties.put("20", .{ .float = 4.0 });

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);

    const keys = try obj.getForInKeys(allocator, &arrays);
    defer keys.deinit();

    try std.testing.expectEqual(@as(usize, 4), keys.elements.items.len);
    try std.testing.expectEqualStrings("1", keys.elements.items[0].string);
    try std.testing.expectEqualStrings("3", keys.elements.items[1].string);
    try std.testing.expectEqualStrings("5", keys.elements.items[2].string);
    try std.testing.expectEqualStrings("20", keys.elements.items[3].string);
}

test "getForInKeys: 4294967295 is a string key, not an array index" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    try obj.properties.put("a", .{ .float = 1.0 });
    try obj.properties.put("4294967295", .{ .float = 2.0 });
    try obj.properties.put("5", .{ .float = 3.0 });
    try obj.properties.put("b", .{ .float = 4.0 });

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);

    const keys = try obj.getForInKeys(allocator, &arrays);
    defer keys.deinit();

    try std.testing.expectEqual(@as(usize, 4), keys.elements.items.len);
    try std.testing.expectEqualStrings("5", keys.elements.items[0].string);
    try std.testing.expectEqualStrings("a", keys.elements.items[1].string);
    try std.testing.expectEqualStrings("4294967295", keys.elements.items[2].string);
    try std.testing.expectEqualStrings("b", keys.elements.items[3].string);
}

test "getForInKeys: only string keys preserve insertion order" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    try obj.properties.put("c", .{ .float = 1.0 });
    try obj.properties.put("a", .{ .float = 2.0 });
    try obj.properties.put("b", .{ .float = 3.0 });

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);

    const keys = try obj.getForInKeys(allocator, &arrays);
    defer keys.deinit();

    try std.testing.expectEqual(@as(usize, 3), keys.elements.items.len);
    try std.testing.expectEqualStrings("c", keys.elements.items[0].string);
    try std.testing.expectEqualStrings("a", keys.elements.items[1].string);
    try std.testing.expectEqualStrings("b", keys.elements.items[2].string);
}

test "getForInKeys: empty object returns empty array" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer arrays.deinit(allocator);

    const keys = try obj.getForInKeys(allocator, &arrays);
    defer keys.deinit();

    try std.testing.expectEqual(@as(usize, 0), keys.elements.items.len);
}

test "getOwnKeys includes non-enumerable properties, getForInKeys skips them" {
    const allocator = std.testing.allocator;

    var obj = try ObjectValue.init(allocator);
    defer obj.deinit();
    try obj.properties.put("visible", .{ .integer = 1 });
    try obj.properties.put("hidden", .{ .integer = 2 });
    try obj.setDescriptor("hidden", .{ .writable = true, .enumerable = false, .configurable = true });

    var arrays = try std.ArrayList(*ArrayObject).initCapacity(allocator, 0);
    defer {
        for (arrays.items) |arr| arr.deinit();
        arrays.deinit(allocator);
    }

    const enumerable = try obj.getForInKeys(allocator, &arrays);
    try std.testing.expectEqual(@as(usize, 1), enumerable.elements.items.len);
    try std.testing.expectEqualStrings("visible", enumerable.elements.items[0].string);

    const own = try obj.getOwnKeys(allocator, &arrays);
    try std.testing.expectEqual(@as(usize, 2), own.elements.items.len);
    try std.testing.expectEqualStrings("visible", own.elements.items[0].string);
    try std.testing.expectEqualStrings("hidden", own.elements.items[1].string);
}
