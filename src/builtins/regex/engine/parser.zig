const std = @import("std");
const ast = @import("ast.zig");
const Ast = ast.Ast;
const NodeType = ast.NodeType;
const unicode = @import("unicode.zig");

pub const ParseError = error{
    UnexpectedEnd,
    UnexpectedToken,
    InvalidEscape,
    InvalidUnicodeEscape,
    InvalidRange,
    UnclosedClass,
    UnclosedGroup,
    UnmatchedParen,
    InvalidQuantifier,
    QuantifierWithoutAtom,
    DuplicateGroupName,
    UnsupportedFeature,
    OutOfMemory,
};

const SET_BITS: u32 = 0x110000;
const SET_BYTES: usize = (SET_BITS + 7) / 8;

fn newBitSet(allocator: std.mem.Allocator) ParseError![]u8 {
    const bits = allocator.alloc(u8, SET_BYTES) catch return error.OutOfMemory;
    @memset(bits, 0);
    return bits;
}

fn bitSetAddRange(bits: []u8, range: ast.Range) void {
    var cp: u32 = range.start;
    const end: u32 = range.end;
    while (cp <= end) : (cp += 1) {
        if (cp >= SET_BITS) break;
        const idx: usize = @intCast(cp);
        bits[idx / 8] |= @as(u8, 1) << @as(u3, @intCast(idx % 8));
    }
}

fn bitSetAddRanges(bits: []u8, ranges: []const ast.Range) void {
    for (ranges) |r| bitSetAddRange(bits, r);
}

fn bitSetUnion(dst: []u8, src: []const u8) void {
    for (dst, src) |*d, s| d.* |= s;
}

fn bitSetIntersect(dst: []u8, src: []const u8) void {
    for (dst, src) |*d, s| d.* &= s;
}

fn bitSetDifference(dst: []u8, src: []const u8) void {
    for (dst, src) |*d, s| d.* &= ~s;
}

fn bitSetComplement(bits: []u8) void {
    for (bits) |*b| b.* = ~b.*;
}

fn bitSetToRanges(allocator: std.mem.Allocator, bits: []const u8) ParseError![]ast.Range {
    var ranges = std.ArrayList(ast.Range).initCapacity(allocator, 0) catch return error.OutOfMemory;
    errdefer ranges.deinit(allocator);

    var cp: u32 = 0;
    while (cp < SET_BITS) {
        const idx: usize = @intCast(cp);
        if ((bits[idx / 8] & (@as(u8, 1) << @as(u3, @intCast(idx % 8)))) == 0) {
            cp += 1;
            continue;
        }
        const start = cp;
        while (cp + 1 < SET_BITS) {
            const next_idx: usize = @intCast(cp + 1);
            if ((bits[next_idx / 8] & (@as(u8, 1) << @as(u3, @intCast(next_idx % 8)))) == 0) break;
            cp += 1;
        }
        ranges.append(allocator, .{ .start = @intCast(start), .end = @intCast(cp) }) catch return error.OutOfMemory;
        cp += 1;
    }
    return ranges.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

fn decodeQUnit(alt: []const u8) ParseError!u21 {
    if (alt.len == 0) return error.InvalidEscape;
    var i: usize = 0;
    var cp: ?u21 = null;
    while (i < alt.len) {
        var c = alt[i];
        var decoded: u21 = undefined;
        if (c == '\\') {
            i += 1;
            if (i >= alt.len) return error.InvalidEscape;
            c = alt[i];
            decoded = switch (c) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                'f' => 0x0C,
                'v' => 0x0B,
                '0' => 0,
                else => @as(u21, c),
            };
            i += 1;
        } else if (c < 0x80) {
            decoded = c;
            i += 1;
        } else {
            const len = std.unicode.utf8ByteSequenceLength(c) catch return error.InvalidEscape;
            if (i + len > alt.len) return error.InvalidEscape;
            decoded = std.unicode.utf8Decode(alt[i..][0..len]) catch return error.InvalidEscape;
            i += len;
        }
        if (cp != null) return error.UnsupportedFeature;
        cp = decoded;
    }
    return cp orelse error.InvalidEscape;
}
pub const Parser = struct {
    allocator: std.mem.Allocator,
    pattern: []const u8,
    pos: u32,
    group_count: u32,
    unicode_sets: bool = false,

    pub fn init(allocator: std.mem.Allocator, pattern: []const u8) Parser {
        return .{
            .allocator = allocator,
            .pattern = pattern,
            .pos = 0,
            .group_count = 0,
        };
    }

    fn peek(self: *Parser) ?u8 {
        if (self.pos >= self.pattern.len) return null;
        return self.pattern[self.pos];
    }

    fn advance(self: *Parser) u8 {
        const ch = self.pattern[self.pos];
        self.pos += 1;
        return ch;
    }

    fn expect(self: *Parser, ch: u8) !void {
        if (self.peek()) |c| {
            if (c == ch) {
                _ = self.advance();
                return;
            }
        }
        return error.UnexpectedToken;
    }

    pub fn parse(self: *Parser, resulting_ast: *Ast) ParseError!void {
        _ = try self.parseAlternation(resulting_ast);
        if (self.pos < self.pattern.len) {
            return error.UnexpectedToken;
        }
    }

    fn parseAlternation(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        var node_ids = std.ArrayList(u32).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
        defer node_ids.deinit(self.allocator);

        const first = try self.parseConcatenation(resulting_ast);
        try node_ids.append(self.allocator, first);

        while (self.peek()) |ch| {
            if (ch == '|') {
                _ = self.advance();
                const next = try self.parseConcatenation(resulting_ast);
                try node_ids.append(self.allocator, next);
            } else if (ch == ')' or ch == ']') {
                break;
            } else {
                break;
            }
        }

        if (node_ids.items.len == 1) {
            return node_ids.items[0];
        }

        const children = try resulting_ast.allocChildren(node_ids.items);
        return resulting_ast.addNode(.alternate, .{ .children = children });
    }

    fn parseConcatenation(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        var node_ids = std.ArrayList(u32).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
        defer node_ids.deinit(self.allocator);

        while (self.peek()) |ch| {
            if (ch == '|' or ch == ')' or ch == ']') break;
            if (ch == 0) break;
            const atom = try self.parseAtom(resulting_ast);
            try node_ids.append(self.allocator, atom);
        }

        if (node_ids.items.len == 0) {
            return resulting_ast.addNode(.empty, .{});
        }

        if (node_ids.items.len == 1) {
            return node_ids.items[0];
        }

        const children = try resulting_ast.allocChildren(node_ids.items);
        return resulting_ast.addNode(.concat, .{ .children = children });
    }

    fn parseAtom(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        const ch = self.peek() orelse return error.UnexpectedEnd;

        switch (ch) {
            '(' => {
                const id = try self.parseGroup(resulting_ast);
                return self.maybeQuantify(id, resulting_ast);
            },
            '[' => return self.parseCharClass(resulting_ast),
            '.' => {
                _ = self.advance();
                const id = try resulting_ast.addNode(.dot, .{});
                return self.maybeQuantify(id, resulting_ast);
            },
            '^' => {
                _ = self.advance();
                const id = try resulting_ast.addNode(.anchor_bol, .{});
                return self.maybeQuantify(id, resulting_ast);
            },
            '$' => {
                _ = self.advance();
                const id = try resulting_ast.addNode(.anchor_eol, .{});
                return self.maybeQuantify(id, resulting_ast);
            },
            '\\' => {
                _ = self.advance();
                return self.parseEscape(resulting_ast);
            },
            ')' => return error.UnmatchedParen,
            ']' => return error.UnexpectedToken,
            '|' => return error.UnexpectedToken,
            '*', '+', '?', '{' => return error.QuantifierWithoutAtom,
            else => {
                _ = self.advance();
                const id = try resulting_ast.addNode(.literal, .{ .literal = ch });
                return self.maybeQuantify(id, resulting_ast);
            },
        }
    }

    fn parseEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        const ch = self.advance();
        switch (ch) {
            'd' => {
                const id = try makeDigitClass(resulting_ast);
                return self.maybeQuantify(id, resulting_ast);
            },
            'D' => {
                const id = try makeDigitClassInv(resulting_ast);
                return self.maybeQuantify(id, resulting_ast);
            },
            'w' => {
                const id = try makeWordClass(resulting_ast);
                return self.maybeQuantify(id, resulting_ast);
            },
            'W' => {
                const id = try makeWordClassInv(resulting_ast);
                return self.maybeQuantify(id, resulting_ast);
            },
            's' => {
                const id = try makeSpaceClass(resulting_ast);
                return self.maybeQuantify(id, resulting_ast);
            },
            'S' => {
                const id = try makeSpaceClassInv(resulting_ast);
                return self.maybeQuantify(id, resulting_ast);
            },
            'b' => {
                return resulting_ast.addNode(.word_boundary, .{ .word_boundary_value = true });
            },
            'B' => {
                return resulting_ast.addNode(.word_boundary, .{ .word_boundary_value = false });
            },
            'p' => {
                try self.expect('{');
                const prop_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidEscape;
                const prop_name = self.pattern[self.pos..self.pos + prop_end];
                self.pos += @as(u32, @intCast(prop_end)) + 1;
                const ranges = try unicode.getRanges(resulting_ast.allocator, prop_name) orelse return error.InvalidEscape;
                const id = try resulting_ast.addNode(.char_class, .{
                    .char_class = .{ .negated = false, .ranges = ranges },
                });
                return self.maybeQuantify(id, resulting_ast);
            },
            'P' => {
                try self.expect('{');
                const prop_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidEscape;
                const prop_name = self.pattern[self.pos..self.pos + prop_end];
                self.pos += @as(u32, @intCast(prop_end)) + 1;
                const ranges = try unicode.getRanges(resulting_ast.allocator, prop_name) orelse return error.InvalidEscape;
                const id = try resulting_ast.addNode(.char_class, .{
                    .char_class = .{ .negated = true, .ranges = ranges },
                });
                return self.maybeQuantify(id, resulting_ast);
            },
            't' => {
                const id = try resulting_ast.addNode(.literal, .{ .literal = '\t' });
                return self.maybeQuantify(id, resulting_ast);
            },
            'n' => {
                const id = try resulting_ast.addNode(.literal, .{ .literal = '\n' });
                return self.maybeQuantify(id, resulting_ast);
            },
            'r' => {
                const id = try resulting_ast.addNode(.literal, .{ .literal = '\r' });
                return self.maybeQuantify(id, resulting_ast);
            },
            'f' => {
                const id = try resulting_ast.addNode(.literal, .{ .literal = '\x0C' });
                return self.maybeQuantify(id, resulting_ast);
            },
            'v' => {
                const id = try resulting_ast.addNode(.literal, .{ .literal = '\x0B' });
                return self.maybeQuantify(id, resulting_ast);
            },
            '0' => {
                const id = try resulting_ast.addNode(.literal, .{ .literal = 0 });
                return self.maybeQuantify(id, resulting_ast);
            },
            'u' => return self.parseUnicodeEscape(resulting_ast),
            'c' => return self.parseControlEscape(resulting_ast),
            'x' => return self.parseHexEscape(resulting_ast),
            '1', '2', '3', '4', '5', '6', '7', '8', '9' => {
                const backref_index = ch - '0';
                if (backref_index <= self.group_count) {
                    return resulting_ast.addNode(.backref, .{ .backref_index = backref_index });
                }
                return error.InvalidEscape;
            },
            'k' => {
                if (self.peek() != '<') return error.InvalidEscape;
                _ = self.advance();
                const name_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '>') orelse return error.InvalidEscape;
                const name = self.pattern[self.pos .. self.pos + name_end];
                self.pos += @as(u32, @intCast(name_end)) + 1;
                for (resulting_ast.named_groups.items) |entry| {
                    if (std.mem.eql(u8, entry.name, name)) {
                        return resulting_ast.addNode(.backref, .{ .backref_index = entry.index });
                    }
                }
                return error.InvalidEscape;
            },
            else => {
                if (std.ascii.isAlphanumeric(ch)) return error.InvalidEscape;
                const id = try resulting_ast.addNode(.literal, .{ .literal = ch });
                return self.maybeQuantify(id, resulting_ast);
            },
        }
    }

    fn parseUnicodeEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        if (self.peek()) |ch| {
            if (ch == '{') {
                _ = self.advance();
                const end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidUnicodeEscape;
                if (end == 0 or end > 6) return error.InvalidUnicodeEscape;
                const hex_str = self.pattern[self.pos .. self.pos + end];
                const cp = std.fmt.parseInt(u21, hex_str, 16) catch return error.InvalidUnicodeEscape;
                self.pos += @as(u32, @intCast(end)) + 1;
                const id = try resulting_ast.addNode(.literal, .{ .literal = cp });
                return self.maybeQuantify(id, resulting_ast);
            }
        }
        if (self.pos + 4 > self.pattern.len) return error.InvalidUnicodeEscape;
        const hex_str = self.pattern[self.pos..][0..4];
        const cp = std.fmt.parseInt(u21, hex_str, 16) catch return error.InvalidUnicodeEscape;
        self.pos += 4;
        const id = try resulting_ast.addNode(.literal, .{ .literal = cp });
        return self.maybeQuantify(id, resulting_ast);
    }

    fn parseHexEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        if (self.pos + 2 > self.pattern.len) return error.InvalidEscape;
        const hex_str = self.pattern[self.pos..][0..2];
        const val = std.fmt.parseInt(u8, hex_str, 16) catch return error.InvalidEscape;
        self.pos += 2;
        const id = try resulting_ast.addNode(.literal, .{ .literal = val });
        return self.maybeQuantify(id, resulting_ast);
    }

    fn parseControlEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        const ch = self.advance();
        const val = (std.ascii.toUpper(ch) - 'A') + 1;
        const id = try resulting_ast.addNode(.literal, .{ .literal = val });
        return self.maybeQuantify(id, resulting_ast);
    }

    fn peekAt(self: *Parser, offset: u32) ?u8 {
        const idx = self.pos + offset;
        if (idx >= self.pattern.len) return null;
        return self.pattern[idx];
    }

    fn parseCharClassV(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        const bits = try self.parseClassBitsV(resulting_ast);
        defer self.allocator.free(bits);
        const ranges = try bitSetToRanges(self.allocator, bits);
        const id = try resulting_ast.addNode(.char_class, .{
            .char_class = .{ .negated = false, .ranges = ranges },
        });
        return self.maybeQuantify(id, resulting_ast);
    }

    /// Parse one `[...]` in Unicode Sets mode and return its bitset.
    fn parseClassBitsV(self: *Parser, resulting_ast: *Ast) ParseError![]u8 {
        _ = self.advance(); // [
        var negated = false;
        if (self.peek()) |ch| {
            if (ch == '^') {
                negated = true;
                _ = self.advance();
            }
        }

        const acc = try newBitSet(self.allocator);
        errdefer self.allocator.free(acc);

        var first = true;
        while (true) {
            const ch = self.peek() orelse return error.UnclosedClass;
            if (ch == ']') {
                _ = self.advance();
                break;
            }
            if (!first and ch == '&' and self.peekAt(1) == '&') {
                self.pos += 2;
                const rhs = try self.parseClassOperandV(resulting_ast);
                defer self.allocator.free(rhs);
                bitSetIntersect(acc, rhs);
            } else if (!first and ch == '-' and self.peekAt(1) == '-') {
                self.pos += 2;
                const rhs = try self.parseClassOperandV(resulting_ast);
                defer self.allocator.free(rhs);
                bitSetDifference(acc, rhs);
            } else {
                const rhs = try self.parseClassOperandV(resulting_ast);
                defer self.allocator.free(rhs);
                bitSetUnion(acc, rhs);
            }
            first = false;
        }

        if (negated) bitSetComplement(acc);
        return acc;
    }

    fn parseClassOperandV(self: *Parser, resulting_ast: *Ast) ParseError![]u8 {
        const bits = try newBitSet(self.allocator);
        errdefer self.allocator.free(bits);

        if (self.peek() == '[') {
            const nested = try self.parseClassBitsV(resulting_ast);
            defer self.allocator.free(nested);
            bitSetUnion(bits, nested);
            return bits;
        }

        if (self.peek() == '\\') {
            _ = self.advance();
            const esc = self.peek() orelse return error.UnexpectedEnd;
            switch (esc) {
                'p', 'P' => {
                    _ = self.advance();
                    try self.expect('{');
                    const end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidEscape;
                    const name = self.pattern[self.pos .. self.pos + end];
                    self.pos += @as(u32, @intCast(end)) + 1;
                    const prop_ranges = try unicode.getRanges(self.allocator, name) orelse return error.InvalidEscape;
                    defer self.allocator.free(std.mem.sliceAsBytes(prop_ranges));
                    bitSetAddRanges(bits, prop_ranges);
                    if (esc == 'P') bitSetComplement(bits);
                },
                'd', 'D' => {
                    _ = self.advance();
                    bitSetAddRange(bits, .{ .start = '0', .end = '9' });
                    if (esc == 'D') bitSetComplement(bits);
                },
                'w', 'W' => {
                    _ = self.advance();
                    bitSetAddRange(bits, .{ .start = '0', .end = '9' });
                    bitSetAddRange(bits, .{ .start = 'A', .end = 'Z' });
                    bitSetAddRange(bits, .{ .start = 'a', .end = 'z' });
                    bitSetAddRange(bits, .{ .start = '_', .end = '_' });
                    if (esc == 'W') bitSetComplement(bits);
                },
                's', 'S' => {
                    _ = self.advance();
                    bitSetAddRange(bits, .{ .start = ' ', .end = ' ' });
                    bitSetAddRange(bits, .{ .start = '\t', .end = '\t' });
                    bitSetAddRange(bits, .{ .start = '\n', .end = '\n' });
                    bitSetAddRange(bits, .{ .start = '\r', .end = '\r' });
                    bitSetAddRange(bits, .{ .start = 0x0B, .end = 0x0B });
                    bitSetAddRange(bits, .{ .start = 0x0C, .end = 0x0C });
                    if (esc == 'S') bitSetComplement(bits);
                },
                'q' => {
                    _ = self.advance();
                    try self.expect('{');
                    const end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidEscape;
                    const content = self.pattern[self.pos .. self.pos + end];
                    self.pos += @as(u32, @intCast(end)) + 1;
                    var it = std.mem.splitScalar(u8, content, '|');
                    while (it.next()) |alt| {
                        const cp = try decodeQUnit(alt);
                        bitSetAddRange(bits, .{ .start = cp, .end = cp });
                    }
                },
                else => {
                    const cp = try self.readClassEscape();
                    bitSetAddRange(bits, .{ .start = cp, .end = cp });
                },
            }
            return bits;
        }

        const cp = try self.readClassChar();
        if (self.peek()) |dash| {
            const next = self.peekAt(1);
            if (dash == '-' and next != null and next.? != '-' and next.? != ']') {
                _ = self.advance();
                const end_cp = try self.readClassChar();
                if (end_cp < cp) return error.InvalidRange;
                bitSetAddRange(bits, .{ .start = cp, .end = end_cp });
                return bits;
            }
        }
        bitSetAddRange(bits, .{ .start = cp, .end = cp });
        return bits;
    }
    fn parseCharClass(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        if (self.unicode_sets) return self.parseCharClassV(resulting_ast);
        const start_pos = self.pos;
        _ = self.advance();
        var negated = false;
        if (self.peek()) |ch| {
            if (ch == '^') {
                negated = true;
                _ = self.advance();
            }
        }

        var ranges = std.ArrayList(ast.Range).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
        defer ranges.deinit(self.allocator);

        var literals = std.ArrayList(u21).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
        defer literals.deinit(self.allocator);

        var i: usize = 0;
        var prev_cp: ?u21 = null;

        while (self.peek()) |ch| {
            if (ch == ']') {
                // In ECMAScript a `]` right after `[` or `[^` closes the
                // class, yielding an empty class (`[]`) or an empty negated
                // class (`[^]`, which matches any character).
                _ = self.advance();
                break;
            }

            if (ch == '-') {
                if (i == 0) {
                    try literals.append(self.allocator, '-');
                    _ = self.advance();
                    i += 1;
                    continue;
                }
                _ = self.advance();
                const next = self.peek();
                if (next == null or next.? == ']') {
                    try literals.append(self.allocator, '-');
                    continue;
                }
                const end_cp = try self.readClassChar();
                if (prev_cp) |start| {
                    if (start > end_cp) return error.InvalidRange;
                    try ranges.append(self.allocator, .{ .start = start, .end = end_cp });
                    prev_cp = null;
                } else {
                    try literals.append(self.allocator, '-');
                }
                continue;
            }

            if (ch == '\\') {
                _ = self.advance();
                const escape_ch = self.peek() orelse return error.UnexpectedEnd;
                switch (escape_ch) {
                    'd' => {
                        _ = self.advance();
                        try ranges.append(self.allocator, .{ .start = '0', .end = '9' });
                        prev_cp = null;
                    },
                    'w' => {
                        _ = self.advance();
                        try ranges.append(self.allocator, .{ .start = '0', .end = '9' });
                        try ranges.append(self.allocator, .{ .start = 'A', .end = 'Z' });
                        try ranges.append(self.allocator, .{ .start = 'a', .end = 'z' });
                        try ranges.append(self.allocator, .{ .start = '_', .end = '_' });
                        prev_cp = null;
                    },
                    's' => {
                        _ = self.advance();
                        try ranges.append(self.allocator, .{ .start = ' ', .end = ' ' });
                        try ranges.append(self.allocator, .{ .start = '\t', .end = '\t' });
                        try ranges.append(self.allocator, .{ .start = '\n', .end = '\n' });
                        try ranges.append(self.allocator, .{ .start = '\r', .end = '\r' });
                        try ranges.append(self.allocator, .{ .start = 0x0B, .end = 0x0B });
                        try ranges.append(self.allocator, .{ .start = 0x0C, .end = 0x0C });
                        prev_cp = null;
                    },                        'p' => {
                        _ = self.advance();
                        try self.expect('{');
                        const prop_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidEscape;
                        const prop_name = self.pattern[self.pos..self.pos + prop_end];
                        self.pos += @as(u32, @intCast(prop_end)) + 1;
                        const prop_ranges = try unicode.getRanges(self.allocator, prop_name) orelse return error.InvalidEscape;
                        for (prop_ranges) |r| try ranges.append(self.allocator, r);
                        self.allocator.free(std.mem.sliceAsBytes(prop_ranges));
                        prev_cp = null;
                    },
                    'P' => {
                        _ = self.advance();
                        return error.UnsupportedFeature;
                    },
                    'D', 'W', 'S' => {
                        _ = self.advance();
                        return error.UnsupportedFeature;
                    },
                    else => {
                        const cp = try self.readClassEscape();
                        prev_cp = cp;
                        try literals.append(self.allocator, cp);
                    },
                }
            } else {
                prev_cp = ch;
                try literals.append(self.allocator, ch);
                _ = self.advance();
            }
            i += 1;
        } else {
            self.pos = start_pos;
            return error.UnclosedClass;
        }

        var all_ranges = std.ArrayList(ast.Range).initCapacity(self.allocator, ranges.items.len + literals.items.len) catch return error.OutOfMemory;
        defer all_ranges.deinit(self.allocator);

        for (ranges.items) |r| try all_ranges.append(self.allocator, r);
        for (literals.items) |cp| try all_ranges.append(self.allocator, .{ .start = cp, .end = cp });

        const final_ranges = try resulting_ast.allocator.dupe(ast.Range, all_ranges.items);
        const id = try resulting_ast.addNode(.char_class, .{
            .char_class = .{ .negated = negated, .ranges = final_ranges },
        });
        return self.maybeQuantify(id, resulting_ast);
    }

    fn readClassChar(self: *Parser) !u21 {
        const ch = self.peek() orelse return error.UnexpectedEnd;
        if (ch == '\\') {
            _ = self.advance();
            return self.readClassEscape();
        }
        _ = self.advance();
        return ch;
    }

    fn readClassEscape(self: *Parser) !u21 {
        const ch = self.advance();
        return switch (ch) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'f' => '\x0C',
            'v' => '\x0B',
            '0' => 0,
            'd', 'D', 'w', 'W', 's', 'S' => error.UnsupportedFeature,
            'u' => blk: {
                if (self.peek()) |c| {
                    if (c == '{') {
                        _ = self.advance();
                        const end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidUnicodeEscape;
                        const hex_str = self.pattern[self.pos .. self.pos + end];
                        const cp = std.fmt.parseInt(u21, hex_str, 16) catch return error.InvalidUnicodeEscape;
                        self.pos += @as(u32, @intCast(end)) + 1;
                        break :blk cp;
                    }
                }
                const hex_str = self.pattern[self.pos..][0..4];
                const cp = std.fmt.parseInt(u21, hex_str, 16) catch return error.InvalidUnicodeEscape;
                self.pos += 4;
                break :blk cp;
            },
            'x' => blk: {
                const hex_str = self.pattern[self.pos..][0..2];
                const val = std.fmt.parseInt(u8, hex_str, 16) catch return error.InvalidEscape;
                self.pos += 2;
                break :blk val;
            },
            else => ch,
        };
    }

    fn parseGroup(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        _ = self.advance();

        if (self.peek()) |ch| {
            if (ch == '?') {
                _ = self.advance();
                const next = self.peek() orelse return error.UnexpectedEnd;
                switch (next) {
                    ':' => {
                        _ = self.advance();
                        const inner = try self.parseAlternation(resulting_ast);
                        try self.expect(')');
                        return resulting_ast.addNode(.non_capture, .{
                            .children = try resulting_ast.allocChildren(&.{inner}),
                        });
                    },
                    '=' => {
                        _ = self.advance();
                        const inner = try self.parseAlternation(resulting_ast);
                        try self.expect(')');
                        return resulting_ast.addNode(.lookahead, .{
                            .lookahead = .{ .positive = true },
                            .children = try resulting_ast.allocChildren(&.{inner}),
                        });
                    },
                    '!' => {
                        _ = self.advance();
                        const inner = try self.parseAlternation(resulting_ast);
                        try self.expect(')');
                        return resulting_ast.addNode(.lookahead, .{
                            .lookahead = .{ .positive = false },
                            .children = try resulting_ast.allocChildren(&.{inner}),
                        });
                    },
                    '<' => {
                        _ = self.advance();
                        const next2 = self.peek() orelse return error.UnexpectedEnd;
                        if (next2 == '=' or next2 == '!') {
                            const positive = next2 == '=';
                            _ = self.advance();
                            const inner = try self.parseAlternation(resulting_ast);
                            try self.expect(')');
                            return resulting_ast.addNode(.lookbehind, .{
                                .lookbehind = .{ .positive = positive },
                                .children = try resulting_ast.allocChildren(&.{inner}),
                            });
                        }
                        const name_start = next2;
                        return self.parseNamedGroup(name_start, resulting_ast);
                    },
                    'i', 'm', 's', '-' => {
                        return self.parseModifierGroup(resulting_ast);
                    },
                    else => return error.UnsupportedFeature,
                }
            }
        }

        self.group_count += 1;
        const capture_index = self.group_count;
        const inner = try self.parseAlternation(resulting_ast);
        try self.expect(')');
        return resulting_ast.addNode(.capture, .{
            .capture = .{ .index = capture_index, .name = null },
            .children = try resulting_ast.allocChildren(&.{inner}),
        });
    }

    fn modifierBit(ch: u8) ?u8 {
        return switch (ch) {
            'i' => 0b001,
            'm' => 0b010,
            's' => 0b100,
            else => null,
        };
    }

    /// `(?i)` applies to the rest of the enclosing concatenation; `(?i:...)`
    /// applies only to the group body. Both are Lou extensions over ECMAScript
    /// (which only standardized `(?ims-ims:...)` later).
    fn parseModifierGroup(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        var set: u8 = 0;
        var clear: u8 = 0;
        var negating = false;
        var saw_flag = false;
        while (self.peek()) |ch| {
            if (ch == '-') {
                if (negating) return error.UnsupportedFeature;
                negating = true;
                _ = self.advance();
                continue;
            }
            const bit = modifierBit(ch) orelse break;
            if (negating) clear |= bit else set |= bit;
            saw_flag = true;
            _ = self.advance();
        }
        if (!saw_flag) return error.UnsupportedFeature;
        const terminator = self.peek() orelse return error.UnexpectedEnd;
        if (terminator == ')') {
            _ = self.advance();
            return resulting_ast.addNode(.modifier, .{
                .modifier_set = set,
                .modifier_clear = clear,
            });
        }
        if (terminator != ':') return error.UnsupportedFeature;
        _ = self.advance();
        const inner = try self.parseAlternation(resulting_ast);
        try self.expect(')');
        return resulting_ast.addNode(.modifier, .{
            .modifier_set = set,
            .modifier_clear = clear,
            .children = try resulting_ast.allocChildren(&.{inner}),
        });
    }

    fn parseNamedGroup(self: *Parser, _: u8, resulting_ast: *Ast) ParseError!u32 {
        const name_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '>') orelse return error.UnclosedGroup;
        const name_bytes = self.pattern[self.pos .. self.pos + name_end];
        const name = try self.allocator.dupe(u8, name_bytes);
        self.pos += @as(u32, @intCast(name_end)) + 1;

        for (resulting_ast.named_groups.items) |entry| {
            if (std.mem.eql(u8, entry.name, name)) {
                self.allocator.free(name);
                return error.DuplicateGroupName;
            }
        }

        self.group_count += 1;
        const capture_index = self.group_count;
        try resulting_ast.named_groups.append(self.allocator, .{
            .name = name,
            .index = capture_index,
        });

        const inner = try self.parseAlternation(resulting_ast);
        try self.expect(')');
        return resulting_ast.addNode(.capture, .{
            .capture = .{ .index = capture_index, .name = name },
            .children = try resulting_ast.allocChildren(&.{inner}),
        });
    }

    fn maybeQuantify(self: *Parser, node_id: u32, resulting_ast: *Ast) ParseError!u32 {
        const ch = self.peek() orelse return node_id;

        switch (ch) {
            '*' => {
                _ = self.advance();
                var greedy = true;
                if (self.peek()) |c| {
                    if (c == '?') {
                        greedy = false;
                        _ = self.advance();
                    }
                }
                return resulting_ast.addNode(.repeat, .{
                    .repeat = .{ .min = 0, .max = null, .greedy = greedy },
                    .children = try resulting_ast.allocChildren(&.{node_id}),
                });
            },
            '+' => {
                _ = self.advance();
                var greedy = true;
                if (self.peek()) |c| {
                    if (c == '?') {
                        greedy = false;
                        _ = self.advance();
                    }
                }
                return resulting_ast.addNode(.repeat, .{
                    .repeat = .{ .min = 1, .max = null, .greedy = greedy },
                    .children = try resulting_ast.allocChildren(&.{node_id}),
                });
            },
            '?' => {
                _ = self.advance();
                var greedy = true;
                if (self.peek()) |c| {
                    if (c == '?') {
                        greedy = false;
                        _ = self.advance();
                    }
                }
                return resulting_ast.addNode(.repeat, .{
                    .repeat = .{ .min = 0, .max = 1, .greedy = greedy },
                    .children = try resulting_ast.allocChildren(&.{node_id}),
                });
            },
            '{' => {
                if (self.tryParseBrace()) |q| {
                    var greedy = true;
                    if (self.peek()) |c| {
                        if (c == '?') {
                            greedy = false;
                            _ = self.advance();
                        }
                    }
                    return resulting_ast.addNode(.repeat, .{
                        .repeat = .{ .min = q.min, .max = q.max, .greedy = greedy },
                        .children = try resulting_ast.allocChildren(&.{node_id}),
                    });
                }
                return node_id;
            },
            else => return node_id,
        }
    }

    const Quantifier = struct {
        min: u32,
        max: ?u32,
    };

    fn tryParseBrace(self: *Parser) ?Quantifier {
        const saved_pos = self.pos;
        _ = self.advance();

        if (self.peek() == null) {
            self.pos = saved_pos;
            return null;
        }

        const start = self.pos;
        while (self.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            _ = self.advance();
        }

        if (self.pos == start) {
            self.pos = saved_pos;
            return null;
        }

        const min_str = self.pattern[start..self.pos];
        const min = std.fmt.parseInt(u32, min_str, 10) catch {
            self.pos = saved_pos;
            return null;
        };

        if (self.peek()) |c| {
            if (c == ',') {
                _ = self.advance();
                const max_start = self.pos;
                while (self.peek()) |c2| {
                    if (!std.ascii.isDigit(c2)) break;
                    _ = self.advance();
                }

                if (self.peek()) |c2| {
                    if (c2 == '}') {
                        _ = self.advance();
                        if (self.pos > max_start + 1) {
                            const max_str = self.pattern[max_start..self.pos - 1];
                            const max = std.fmt.parseInt(u32, max_str, 10) catch {
                                self.pos = saved_pos;
                                return null;
                            };
                            if (min > max) return null;
                            return Quantifier{ .min = min, .max = max };
                        }
                        return Quantifier{ .min = min, .max = null };
                    }
                }
            } else if (c == '}') {
                _ = self.advance();
                return Quantifier{ .min = min, .max = min };
            }
        }

        self.pos = saved_pos;
        return null;
    }
};

fn makeDigitClass(resulting_ast: *Ast) !u32 {
    const ranges = try resulting_ast.allocator.dupe(ast.Range, &.{
        .{ .start = '0', .end = '9' },
    });
    return resulting_ast.addNode(.char_class, .{
        .char_class = .{ .negated = false, .ranges = ranges },
    });
}

fn makeDigitClassInv(resulting_ast: *Ast) !u32 {
    const ranges = try resulting_ast.allocator.dupe(ast.Range, &.{
        .{ .start = '0', .end = '9' },
    });
    return resulting_ast.addNode(.char_class, .{
        .char_class = .{ .negated = true, .ranges = ranges },
    });
}

fn makeWordClass(resulting_ast: *Ast) !u32 {
    const ranges = try resulting_ast.allocator.dupe(ast.Range, &.{
        .{ .start = '0', .end = '9' },
        .{ .start = 'A', .end = 'Z' },
        .{ .start = 'a', .end = 'z' },
        .{ .start = '_', .end = '_' },
    });
    return resulting_ast.addNode(.char_class, .{
        .char_class = .{ .negated = false, .ranges = ranges },
    });
}

fn makeWordClassInv(resulting_ast: *Ast) !u32 {
    const ranges = try resulting_ast.allocator.dupe(ast.Range, &.{
        .{ .start = '0', .end = '9' },
        .{ .start = 'A', .end = 'Z' },
        .{ .start = 'a', .end = 'z' },
        .{ .start = '_', .end = '_' },
    });
    return resulting_ast.addNode(.char_class, .{
        .char_class = .{ .negated = true, .ranges = ranges },
    });
}

fn makeSpaceClass(resulting_ast: *Ast) !u32 {
    const ranges = try resulting_ast.allocator.dupe(ast.Range, &.{
        .{ .start = ' ', .end = ' ' },
        .{ .start = '\t', .end = '\t' },
        .{ .start = '\n', .end = '\n' },
        .{ .start = '\r', .end = '\r' },
        .{ .start = '\x0B', .end = '\x0B' },
        .{ .start = '\x0C', .end = '\x0C' },
    });
    return resulting_ast.addNode(.char_class, .{
        .char_class = .{ .negated = false, .ranges = ranges },
    });
}

fn makeSpaceClassInv(resulting_ast: *Ast) !u32 {
    const ranges = try resulting_ast.allocator.dupe(ast.Range, &.{
        .{ .start = ' ', .end = ' ' },
        .{ .start = '\t', .end = '\t' },
        .{ .start = '\n', .end = '\n' },
        .{ .start = '\r', .end = '\r' },
        .{ .start = '\x0B', .end = '\x0B' },
        .{ .start = '\x0C', .end = '\x0C' },
    });
    return resulting_ast.addNode(.char_class, .{
        .char_class = .{ .negated = true, .ranges = ranges },
    });
}
