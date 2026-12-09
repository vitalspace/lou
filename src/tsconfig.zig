//! Minimal `tsconfig.json` support (P0 contract in
//! specs/typescript/runtime-contract.md): JSONC parsing (comments
//! and trailing commas), upward discovery from the entry file,
//! `--tsconfig`/`--no-tsconfig` handled by main, and warnings for
//! options Lou accepts but does not apply.

const std = @import("std");

pub const Config = struct {
    check_js: bool = false,
    warnings: []const []u8 = &.{},
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Config) void {
        for (self.warnings) |w| self.allocator.free(@constCast(w));
        if (self.warnings.len > 0) self.allocator.free(@constCast(self.warnings));
        self.warnings = &.{};
    }
};

pub const LoadError = error{InvalidConfig} || std.mem.Allocator.Error;

const Dom = union(enum) {
    null,
    boolean: bool,
    number: f64,
    string: []u8,
    array: []Dom,
    object: []Pair,

    const Pair = struct { key: []u8, value: Dom };
};

fn freeDom(allocator: std.mem.Allocator, dom: *Dom) void {
    switch (dom.*) {
        .string => |s| allocator.free(s),
        .array => |items| {
            for (items) |*item| freeDom(allocator, item);
            allocator.free(items);
        },
        .object => |pairs| {
            for (pairs) |*pair| {
                allocator.free(pair.key);
                freeDom(allocator, &pair.value);
            }
            allocator.free(pairs);
        },
        else => {},
    }
}

const Parser = struct {
    allocator: std.mem.Allocator,
    text: []const u8,
    path: []const u8 = "",
    pos: usize = 0,
    line: usize = 1,

    fn parseError(self: *Parser, comptime fmt: []const u8, args: anytype) error{InvalidConfig} {
        const msg = std.fmt.allocPrint(self.allocator, fmt, args) catch "";
        std.debug.print("{s}:{d}: error: {s}\n", .{ self.pathLabel(), self.line, msg });
        if (msg.len > 0) self.allocator.free(msg);
        return error.InvalidConfig;
    }

    fn pathLabel(self: *Parser) []const u8 {
        return self.path;
    }

    fn peek(self: *Parser) ?u8 {
        return if (self.pos < self.text.len) self.text[self.pos] else null;
    }

    fn bump(self: *Parser) ?u8 {
        if (self.pos >= self.text.len) return null;
        const c = self.text[self.pos];
        self.pos += 1;
        if (c == '\n') self.line += 1;
        return c;
    }

    fn skipWsAndComments(self: *Parser) LoadError!void {
        while (true) {
            const c = self.peek() orelse return;
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                _ = self.bump();
                continue;
            }
            if (c == '/' and self.pos + 1 < self.text.len and self.text[self.pos + 1] == '/') {
                while (self.peek()) |ch| {
                    if (ch == '\n') break;
                    _ = self.bump();
                }
                continue;
            }
            if (c == '/' and self.pos + 1 < self.text.len and self.text[self.pos + 1] == '*') {
                _ = self.bump();
                _ = self.bump();
                var closed = false;
                while (self.bump()) |ch| {
                    if (ch == '*' and self.peek() != null and self.peek().? == '/') {
                        _ = self.bump();
                        closed = true;
                        break;
                    }
                }
                if (!closed) return self.parseError("unterminated comment", .{});
                continue;
            }
            return;
        }
    }

    fn parseString(self: *Parser) LoadError![]u8 {
        // assumes current char is '"'
        _ = self.bump();
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(self.allocator);
        while (true) {
            const c = self.bump() orelse return self.parseError("unterminated string", .{});
            if (c == '"') break;
            if (c == '\\') {
                const esc = self.bump() orelse return self.parseError("unterminated escape", .{});
                switch (esc) {
                    '"' => try out.append(self.allocator, '"'),
                    '\\' => try out.append(self.allocator, '\\'),
                    '/' => try out.append(self.allocator, '/'),
                    'b' => try out.append(self.allocator, 0x08),
                    'f' => try out.append(self.allocator, 0x0C),
                    'n' => try out.append(self.allocator, '\n'),
                    'r' => try out.append(self.allocator, '\r'),
                    't' => try out.append(self.allocator, '\t'),
                    'u' => {
                        const cp = try self.parseHex4();
                        if (cp >= 0xD800 and cp <= 0xDBFF) {
                            // possible surrogate pair
                            const save_pos = self.pos;
                            const save_line = self.line;
                            if (self.bump() == '\\' and self.bump() == 'u') {
                                const lo = try self.parseHex4();
                                if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                    const combined = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
                                    try appendUtf8(self.allocator, &out, combined);
                                } else {
                                    return self.parseError("invalid unicode escape", .{});
                                }
                            } else {
                                self.pos = save_pos;
                                self.line = save_line;
                                try appendUtf8(self.allocator, &out, cp);
                            }
                        } else {
                            try appendUtf8(self.allocator, &out, cp);
                        }
                    },
                    else => return self.parseError("invalid escape '\\{c}'", .{esc}),
                }
                continue;
            }
            if (c == '\n') return self.parseError("unterminated string", .{});
            try out.append(self.allocator, c);
        }
        return out.toOwnedSlice(self.allocator);
    }

    fn parseHex4(self: *Parser) LoadError!u32 {
        var value: u32 = 0;
        for (0..4) |_| {
            const c = self.bump() orelse return self.parseError("invalid unicode escape", .{});
            const digit = std.fmt.charToDigit(c, 16) catch return self.parseError("invalid unicode escape", .{});
            value = value * 16 + digit;
        }
        return value;
    }

    fn parseNumber(self: *Parser) LoadError!f64 {
        const start = self.pos;
        if (self.peek() == '-') _ = self.bump();
        while (self.peek()) |c| {
            if (std.ascii.isDigit(c) or c == '.' or c == 'e' or c == 'E' or c == '+' or c == '-') {
                _ = self.bump();
            } else break;
        }
        return std.fmt.parseFloat(f64, self.text[start..self.pos]) catch
            return self.parseError("invalid number", .{});
    }

    fn parseValue(self: *Parser) LoadError!Dom {
        try self.skipWsAndComments();
        const c = self.peek() orelse return self.parseError("unexpected end of input", .{});
        return switch (c) {
            '{' => self.parseObject(),
            '[' => self.parseArray(),
            '"' => .{ .string = try self.parseString() },
            't' => try self.parseLiteral("true", .{ .boolean = true }),
            'f' => try self.parseLiteral("false", .{ .boolean = false }),
            'n' => try self.parseLiteral("null", .null),
            else => {
                if (c == '-' or std.ascii.isDigit(c)) return .{ .number = try self.parseNumber() };
                return self.parseError("unexpected character '{c}'", .{c});
            },
        };
    }

    fn parseLiteral(self: *Parser, lit: []const u8, value: Dom) LoadError!Dom {
        if (self.pos + lit.len > self.text.len or !std.mem.eql(u8, self.text[self.pos..][0..lit.len], lit)) {
            return self.parseError("invalid literal", .{});
        }
        self.pos += lit.len;
        return value;
    }

    fn parseArray(self: *Parser) LoadError!Dom {
        _ = self.bump(); // '['
        var items = std.ArrayList(Dom).empty;
        errdefer {
            for (items.items) |*item| freeDom(self.allocator, item);
            items.deinit(self.allocator);
        }
        try self.skipWsAndComments();
        if (self.peek() == ']') {
            _ = self.bump();
            return .{ .array = try items.toOwnedSlice(self.allocator) };
        }
        while (true) {
            const item = try self.parseValue();
            try items.append(self.allocator, item);
            try self.skipWsAndComments();
            const c = self.bump() orelse return self.parseError("unterminated array", .{});
            if (c == ']') break;
            if (c != ',') return self.parseError("expected ',' or ']' in array", .{});
            try self.skipWsAndComments();
            if (self.peek() == ']') {
                _ = self.bump();
                break;
            }
        }
        return .{ .array = try items.toOwnedSlice(self.allocator) };
    }

    fn parseObject(self: *Parser) LoadError!Dom {
        _ = self.bump(); // '{'
        var pairs = std.ArrayList(Dom.Pair).empty;
        errdefer {
            for (pairs.items) |*pair| {
                self.allocator.free(pair.key);
                freeDom(self.allocator, &pair.value);
            }
            pairs.deinit(self.allocator);
        }
        try self.skipWsAndComments();
        if (self.peek() == '}') {
            _ = self.bump();
            return .{ .object = try pairs.toOwnedSlice(self.allocator) };
        }
        while (true) {
            try self.skipWsAndComments();
            if (self.peek() != '"') return self.parseError("expected string key in object", .{});
            const key = try self.parseString();
            try self.skipWsAndComments();
            const colon = self.bump() orelse return self.parseError("unterminated object", .{});
            if (colon != ':') return self.parseError("expected ':' after key", .{});
            const value = try self.parseValue();
            try pairs.append(self.allocator, .{ .key = key, .value = value });
            try self.skipWsAndComments();
            const c = self.bump() orelse return self.parseError("unterminated object", .{});
            if (c == '}') break;
            if (c != ',') return self.parseError("expected ',' or '}}' in object", .{});
            try self.skipWsAndComments();
            if (self.peek() == '}') {
                _ = self.bump();
                break;
            }
        }
        return .{ .object = try pairs.toOwnedSlice(self.allocator) };
    }
};

fn appendUtf8(allocator: std.mem.Allocator, out: *std.ArrayList(u8), cp: u32) !void {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(@intCast(cp), &buf) catch {
        try out.append(allocator, '?');
        return;
    };
    try out.appendSlice(allocator, buf[0..n]);
}

fn domGet(dom: *const Dom, key: []const u8) ?*const Dom {
    if (dom.* != .object) return null;
    for (dom.object) |*pair| {
        if (std.mem.eql(u8, pair.key, key)) return &pair.value;
    }
    return null;
}

const KNOWN_OPTIONS = [_][]const u8{
    "target",        "module",       "moduleResolution", "strict",
    "noEmit",        "allowJs",      "checkJs",          "resolveJsonModule",
    "sourceMap",     "inlineSourceMap", "jsx",           "types",
    "lib",           "skipLibCheck", "strictNullChecks",
};

fn isKnownOption(key: []const u8) bool {
    for (KNOWN_OPTIONS) |k| {
        if (std.mem.eql(u8, k, key)) return true;
    }
    return false;
}

/// Load tsconfig for `entry_path`. `explicit_path` forces a file
/// (relative to cwd); `disabled` skips discovery entirely.
/// On invalid JSON the diagnostic is printed and error.InvalidConfig
/// is returned.
pub fn load(allocator: std.mem.Allocator, io: std.Io, entry_path: []const u8, explicit_path: ?[]const u8, disabled: bool) LoadError!Config {
    var cfg = Config{ .allocator = allocator };
    errdefer cfg.deinit();

    if (disabled) return cfg;
    const path: []const u8 = if (explicit_path) |p| p else (discover(allocator, io, entry_path) orelse return cfg);
    defer if (explicit_path == null) allocator.free(@constCast(path));

    const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, std.Io.Limit.limited(4 * 1024 * 1024)) catch {
        std.debug.print("{s}: error: cannot read tsconfig\n", .{path});
        return error.InvalidConfig;
    };
    defer allocator.free(content);

    var parser = Parser{ .allocator = allocator, .text = content, .path = path };
    var root = parser.parseValue() catch return error.InvalidConfig;
    defer freeDom(allocator, &root);
    try parser.skipWsAndComments();
    if (parser.pos < parser.text.len) {
        _ = parser.parseError("unexpected trailing content", .{}) catch return error.InvalidConfig;
    }
    if (root != .object) {
        std.debug.print("{s}: error: tsconfig must be a JSON object\n", .{path});
        return error.InvalidConfig;
    }

    var warnings = std.ArrayList([]u8).empty;
    errdefer {
        for (warnings.items) |w| allocator.free(w);
        warnings.deinit(allocator);
    }
    const warn = struct {
        fn f(list: *std.ArrayList([]u8), alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
            const msg = std.fmt.allocPrint(alloc, fmt, args) catch return;
            list.append(alloc, msg) catch {
                alloc.free(msg);
            };
        }
    }.f;

    if (domGet(&root, "extends") != null) {
        warn(&warnings, allocator, "{s}: warning: 'extends' is not supported; its options are ignored", .{path});
    }

    if (domGet(&root, "compilerOptions")) |opts| {
        if (opts.* != .object) {
            std.debug.print("{s}: error: 'compilerOptions' must be an object\n", .{path});
            return error.InvalidConfig;
        }
        if (domGet(opts, "checkJs")) |v| {
            if (v.* == .boolean) cfg.check_js = v.boolean;
        }
        if (domGet(opts, "baseUrl") != null) {
            warn(&warnings, allocator, "{s}: warning: 'baseUrl' is not applied by Lou", .{path});
        }
        if (domGet(opts, "paths") != null) {
            warn(&warnings, allocator, "{s}: warning: 'paths' mappings are not applied by Lou", .{path});
        }
        if (domGet(opts, "noEmit")) |v| {
            if (v.* == .boolean and !v.boolean) {
                warn(&warnings, allocator, "{s}: warning: 'noEmit: false' ignored: Lou never emits JavaScript", .{path});
            }
        }
        if (domGet(opts, "jsx") != null) {
            warn(&warnings, allocator, "{s}: warning: 'jsx' is accepted but JSX is not transformed (.tsx/.jsx files are rejected)", .{path});
        }
        for (opts.object) |pair| {
            if (!isKnownOption(pair.key) and !std.mem.eql(u8, pair.key, "baseUrl") and !std.mem.eql(u8, pair.key, "paths")) {
                warn(&warnings, allocator, "{s}: warning: unknown compilerOptions key '{s}' ignored", .{ path, pair.key });
            }
        }
    }

    cfg.warnings = try warnings.toOwnedSlice(allocator);
    return cfg;
}

fn discover(allocator: std.mem.Allocator, io: std.Io, entry_path: []const u8) ?[]const u8 {
    var dir = std.fs.path.dirname(entry_path) orelse ".";
    while (true) {
        const candidate = std.fs.path.join(allocator, &.{ dir, "tsconfig.json" }) catch return null;
        if (fileExists(io, candidate)) return candidate;
        allocator.free(candidate);
        const parent = std.fs.path.dirname(dir) orelse break;
        if (std.mem.eql(u8, parent, dir)) break;
        dir = parent;
    }
    return null;
}

fn fileExists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}
