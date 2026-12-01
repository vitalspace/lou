const std = @import("std");
const RegexMod = @import("regex.zig");
const Regex = RegexMod.Regex;
const Flags = RegexMod.Flags;

/// Bounded cache of compiled regex programs shared by every RegExpValue in
/// one root environment. Entries are keyed by pattern and canonical flags;
/// a cache hit hands out the same immutable Regex to all callers.
pub const Cache = struct {
    allocator: std.mem.Allocator,
    buckets: std.StringHashMapUnmanaged(Bucket) = .empty,
    entry_count: usize = 0,
    max_entries: usize = 64,
    tick: u64 = 0,

    const Bucket = struct {
        key: []u8,
        flags: std.StringHashMapUnmanaged(*Entry) = .empty,
    };

    pub const Entry = struct {
        cache: *Cache,
        regex: Regex,
        pattern_key: []u8,
        flags: []u8,
        refs: usize,
        last_used: u64,

        /// Drop one RegExpValue reference. The entry stays cached until it
        /// is reused or evicted; eviction only happens at refs == 0.
        pub fn release(self: *Entry) void {
            std.debug.assert(self.refs > 0);
            self.refs -= 1;
            self.cache.maybeEvict();
        }
    };

    pub fn init(allocator: std.mem.Allocator) !*Cache {
        const self = try allocator.create(Cache);
        self.* = .{ .allocator = allocator };
        return self;
    }

    pub fn deinit(self: *Cache) void {
        var bucket_it = self.buckets.iterator();
        while (bucket_it.next()) |bucket_entry| {
            const bucket = bucket_entry.value_ptr;
            var flags_it = bucket.flags.iterator();
            while (flags_it.next()) |flag_entry| {
                const entry = flag_entry.value_ptr.*;
                entry.regex.deinit();
                self.allocator.free(entry.flags);
                self.allocator.destroy(entry);
            }
            bucket.flags.deinit(self.allocator);
            self.allocator.free(bucket.key);
        }
        self.buckets.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// Return a compiled entry for `pattern`/`flags`, compiling it on the
    /// first use. The caller owns one reference and must call release().
    pub fn acquire(self: *Cache, pattern: []const u8, flags: []const u8, regex_flags: Flags) !*Entry {
        if (self.buckets.getPtr(pattern)) |bucket| {
            if (bucket.flags.get(flags)) |entry| {
                entry.refs += 1;
                self.touch(entry);
                return entry;
            }
        }

        var regex = try Regex.compile(self.allocator, pattern, regex_flags);
        errdefer regex.deinit();

        const flags_copy = try self.allocator.dupe(u8, flags);
        errdefer self.allocator.free(flags_copy);

        const entry = try self.allocator.create(Entry);
        errdefer self.allocator.destroy(entry);

        var new_bucket_key: ?[]u8 = null;
        errdefer if (new_bucket_key) |key| {
            if (self.buckets.getPtr(key)) |bucket| {
                bucket.flags.deinit(self.allocator);
            }
            _ = self.buckets.remove(key);
            self.allocator.free(key);
        };

        const bucket = if (self.buckets.getPtr(pattern)) |existing| existing else blk: {
            const key = try self.allocator.dupe(u8, pattern);
            self.buckets.put(self.allocator, key, .{ .key = key }) catch |err| {
                self.allocator.free(key);
                return err;
            };
            new_bucket_key = key;
            break :blk self.buckets.getPtr(key).?;
        };

        entry.* = .{
            .cache = self,
            .regex = regex,
            .pattern_key = bucket.key,
            .flags = flags_copy,
            .refs = 1,
            .last_used = self.nextTick(),
        };

        try bucket.flags.put(self.allocator, flags_copy, entry);
        new_bucket_key = null;
        self.entry_count += 1;
        self.maybeEvict();
        return entry;
    }

    fn nextTick(self: *Cache) u64 {
        self.tick +%= 1;
        return self.tick;
    }

    fn touch(self: *Cache, entry: *Entry) void {
        entry.last_used = self.nextTick();
    }

    fn maybeEvict(self: *Cache) void {
        if (self.entry_count > self.max_entries) self.evictOne();
    }

    fn evictOne(self: *Cache) void {
        var oldest: ?*Entry = null;
        var oldest_tick: u64 = std.math.maxInt(u64);
        var bucket_it = self.buckets.iterator();
        while (bucket_it.next()) |bucket_entry| {
            var flags_it = bucket_entry.value_ptr.flags.iterator();
            while (flags_it.next()) |flag_entry| {
                const entry = flag_entry.value_ptr.*;
                if (entry.refs == 0 and entry.last_used < oldest_tick) {
                    oldest = entry;
                    oldest_tick = entry.last_used;
                }
            }
        }
        if (oldest) |entry| self.removeEntry(entry);
    }

    fn removeEntry(self: *Cache, entry: *Entry) void {
        if (self.buckets.getPtr(entry.pattern_key)) |bucket| {
            _ = bucket.flags.remove(entry.flags);
            const bucket_is_empty = bucket.flags.count() == 0;
            const bucket_key = bucket.key;
            if (bucket_is_empty) {
                bucket.flags.deinit(self.allocator);
                _ = self.buckets.remove(bucket_key);
                self.allocator.free(bucket_key);
            }
        }
        entry.regex.deinit();
        self.allocator.free(entry.flags);
        self.allocator.destroy(entry);
        if (self.entry_count > 0) self.entry_count -= 1;
    }
};

pub fn deinitThunk(ptr: *anyopaque, allocator: std.mem.Allocator) void {
    _ = allocator;
    const cache: *Cache = @ptrCast(@alignCast(ptr));
    cache.deinit();
}

const testing = std.testing;

test "cache reuses compiled regex entries" {
    const cache = try Cache.init(testing.allocator);
    defer cache.deinit();

    const first = try cache.acquire("ab", "i", .{ .ignore_case = true });
    const second = try cache.acquire("ab", "i", .{ .ignore_case = true });
    try testing.expect(first == second);
    try testing.expectEqual(@as(usize, 1), cache.entry_count);
    try testing.expectEqual(@as(usize, 2), first.refs);

    first.release();
    second.release();
    try testing.expectEqual(@as(usize, 0), first.refs);
}

test "cache evicts the least recently used unused entry" {
    const cache = try Cache.init(testing.allocator);
    defer cache.deinit();
    cache.max_entries = 2;

    const a = try cache.acquire("a", "", .{});
    a.release();
    const b = try cache.acquire("b", "", .{});
    b.release();
    const a_again = try cache.acquire("a", "", .{});
    a_again.release();

    const c = try cache.acquire("c", "", .{});
    c.release();

    try testing.expectEqual(@as(usize, 2), cache.entry_count);
    try testing.expect(cache.buckets.getPtr("a") != null);
    try testing.expect(cache.buckets.getPtr("b") == null);
    try testing.expect(cache.buckets.getPtr("c") != null);
}

test "cache does not evict entries still in use" {
    const cache = try Cache.init(testing.allocator);
    defer cache.deinit();
    cache.max_entries = 1;

    const first = try cache.acquire("first", "", .{});
    const second = try cache.acquire("second", "", .{});
    try testing.expectEqual(@as(usize, 2), cache.entry_count);

    first.release();
    try testing.expectEqual(@as(usize, 1), cache.entry_count);
    try testing.expect(cache.buckets.getPtr("second") != null);

    second.release();
}
