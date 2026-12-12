const std = @import("std");
const ast = @import("ast.zig");
const Ast = ast.Ast;
const NodeType = ast.NodeType;
const unicode = @import("unicode.zig");
const id_tables = @import("id_tables.zig");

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
const PendingDigitBackref = struct { node_id: u32, index: u32 };
const PendingNamedBackref = struct { node_id: u32, name: []const u8 };

/// One alternation nesting level for duplicate named-group checking:
/// `outer` names were visible when the alternation started, `current`
/// holds the names defined in the branch currently being parsed.
/// Duplicates are an error within one branch but allowed across
/// alternative branches (ES2025).
const AltFrame = struct {
    outer: [][]const u8,
    current: std.ArrayList([]const u8),
};

pub const Parser = struct {
    allocator: std.mem.Allocator,
    pattern: []const u8,
    pos: u32,
    group_count: u32,
    unicode_sets: bool = false,
    unicode: bool = false,
    pending_digit_backrefs: std.ArrayList(PendingDigitBackref),
    pending_named_backrefs: std.ArrayList(PendingNamedBackref),
    alt_frames: std.ArrayList(AltFrame),
    /// Set by parseClassOperandV: the operand just parsed was a bare
    /// character range (`a-z`), illegal next to `&&`/`--` in `v` mode.
    last_class_operand_range: bool = false,

    pub fn init(allocator: std.mem.Allocator, pattern: []const u8) Parser {
        return .{
            .allocator = allocator,
            .pattern = pattern,
            .pos = 0,
            .group_count = 0,
            .pending_digit_backrefs = .empty,
            .pending_named_backrefs = .empty,
            .alt_frames = .empty,
        };
    }

    fn isUnicode(self: *Parser) bool {
        return self.unicode or self.unicode_sets;
    }

    /// Decode one code point at `pos`. In Unicode mode every code point
    /// is one unit; in non-Unicode mode BMP code points are one unit
    /// but astral literals stay as UTF-8 byte ops (the byte-string
    /// model has no UTF-16 surrogate units to split them into).
    fn decodeUnit(self: *Parser) struct { cp: u21, len: u32 } {
        const b = self.pattern[self.pos];
        if (b < 0x80) return .{ .cp = b, .len = 1 };
        const len = std.unicode.utf8ByteSequenceLength(b) catch return .{ .cp = b, .len = 1 };
        if (self.pos + len > self.pattern.len) return .{ .cp = b, .len = 1 };
        const cp = std.unicode.utf8Decode(self.pattern[self.pos..][0..len]) catch return .{ .cp = b, .len = 1 };
        if (!self.isUnicode() and cp > 0xFFFF) return .{ .cp = b, .len = 1 };
        return .{ .cp = cp, .len = len };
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
        defer self.pending_digit_backrefs.deinit(self.allocator);
        defer self.pending_named_backrefs.deinit(self.allocator);
        defer self.alt_frames.deinit(self.allocator);
        _ = try self.parseAlternation(resulting_ast);
        if (self.pos < self.pattern.len) {
            return error.UnexpectedToken;
        }
        // Resolve deferred backreferences now that every group is known:
        // `\1` before its group still refers to it, and in Unicode mode a
        // digit escape with no such group is a SyntaxError.
        for (self.pending_digit_backrefs.items) |pending| {
            if (pending.index <= self.group_count) {
                const node = &resulting_ast.nodes.items[pending.node_id];
                node.node_type = .backref;
                node.backref_index = pending.index;
            } else if (self.isUnicode()) {
                return error.InvalidEscape;
            }
        }
        // Names stored by '\k<...>' are decodeGroupName-owned; release them
        // once resolution is done (also on the error exits below).
        defer for (self.pending_named_backrefs.items) |pending| {
            self.allocator.free(pending.name);
        };
        for (self.pending_named_backrefs.items) |pending| {
            // Duplicate named groups (disjoint alternatives) share a name:
            // collect every group index bearing it so the backreference can
            // match whichever one participated.
            var indices = std.ArrayList(u32).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
            defer indices.deinit(self.allocator);
            for (resulting_ast.named_groups.items) |entry| {
                if (std.mem.eql(u8, entry.name, pending.name)) {
                    indices.append(self.allocator, entry.index) catch return error.OutOfMemory;
                }
            }
            if (indices.items.len == 0) return error.InvalidEscape;
            const node = &resulting_ast.nodes.items[pending.node_id];
            node.node_type = .backref;
            node.backref_index = indices.items[0];
            if (indices.items.len > 1) {
                node.backref_indices = self.allocator.dupe(u32, indices.items) catch return error.OutOfMemory;
            }
        }
    }

    fn parseAlternation(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        var node_ids = std.ArrayList(u32).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
        defer node_ids.deinit(self.allocator);

        // Push an alternation frame: names visible from enclosing scopes
        // plus the current branch's names (reset at each `|`).
        var outer_names = std.ArrayList([]const u8).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
        if (self.alt_frames.items.len > 0) {
            const top = &self.alt_frames.items[self.alt_frames.items.len - 1];
            for (top.outer) |n| outer_names.append(self.allocator, n) catch return error.OutOfMemory;
            for (top.current.items) |n| outer_names.append(self.allocator, n) catch return error.OutOfMemory;
        }
        const frame_idx = self.alt_frames.items.len;
        self.alt_frames.append(self.allocator, .{
            .outer = outer_names.toOwnedSlice(self.allocator) catch return error.OutOfMemory,
            .current = .empty,
        }) catch return error.OutOfMemory;
        defer {
            var frame = self.alt_frames.pop() orelse unreachable;
            frame.current.deinit(self.allocator);
            self.allocator.free(frame.outer);
        }

        const first = try self.parseConcatenation(resulting_ast);
        try node_ids.append(self.allocator, first);

        while (self.peek()) |ch| {
            if (ch == '|') {
                _ = self.advance();
                self.alt_frames.items[frame_idx].current.clearRetainingCapacity();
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
            '*', '+', '?' => return error.QuantifierWithoutAtom,
            '{' => {
                // A `{` that does not start a valid quantifier is a
                // literal in non-Unicode mode, a SyntaxError in Unicode.
                if (self.isUnicode() or self.looksLikeBraceQuantifier()) return error.QuantifierWithoutAtom;
                _ = self.advance();
                const id = try resulting_ast.addNode(.literal, .{ .literal = '{' });
                return self.maybeQuantify(id, resulting_ast);
            },
            else => {
                const unit = self.decodeUnit();
                self.pos += unit.len;
                const id = try resulting_ast.addNode(.literal, .{ .literal = unit.cp });
                return self.maybeQuantify(id, resulting_ast);
            },
        }
    }

    fn parseEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        if (self.pos >= self.pattern.len) return error.UnexpectedEnd;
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
            'p', 'P' => {
                if (!self.isUnicode()) {
                    // Identity escape outside Unicode mode: a literal.
                    const id = try resulting_ast.addNode(.literal, .{ .literal = ch });
                    return self.maybeQuantify(id, resulting_ast);
                }
                return self.parsePropertyEscape(resulting_ast, ch == 'P');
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
                // Deferred: the group may be defined later in the pattern.
                // The placeholder literal is the Annex B reading (`\1` is
                // the octal char 1, `\8`/`\9` are the digits themselves);
                // parse() rewrites it to a backreference when the group
                // turns out to exist, or rejects it in Unicode mode.
                const initial_cp: u21 = if (ch == '8' or ch == '9') ch else backref_index;
                const id = try resulting_ast.addNode(.literal, .{ .literal = initial_cp });
                try self.pending_digit_backrefs.append(self.allocator, .{ .node_id = id, .index = backref_index });
                return self.maybeQuantify(id, resulting_ast);
            },
            'k' => {
                if (self.peek() != '<') {
                    if (!self.isUnicode() and resulting_ast.named_groups.items.len == 0) {
                        const id = try resulting_ast.addNode(.literal, .{ .literal = 'k' });
                        return self.maybeQuantify(id, resulting_ast);
                    }
                    return error.InvalidEscape;
                }
                _ = self.advance();
                const name_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '>') orelse return error.InvalidEscape;
                const raw_name = self.pattern[self.pos .. self.pos + name_end];
                const name = try self.decodeGroupName(raw_name);
                if (!isValidGroupName(name)) {
                    self.allocator.free(name);
                    return error.InvalidEscape;
                }
                self.pos += @as(u32, @intCast(name_end)) + 1;
                const id = try resulting_ast.addNode(.literal, .{ .literal = 'k' });
                try self.pending_named_backrefs.append(self.allocator, .{ .node_id = id, .name = name });
                return self.maybeQuantify(id, resulting_ast);
            },
            else => {
                if (std.ascii.isAlphanumeric(ch)) return error.InvalidEscape;
                const id = try resulting_ast.addNode(.literal, .{ .literal = ch });
                return self.maybeQuantify(id, resulting_ast);
            },
        }
    }

    fn parsePropertyEscape(self: *Parser, resulting_ast: *Ast, initially_negated: bool) ParseError!u32 {
        try self.expect('{');
        const prop_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidEscape;
        const prop_name = self.pattern[self.pos..self.pos + prop_end];
        self.pos += @as(u32, @intCast(prop_end)) + 1;
        const prop_ranges = try unicode.getRanges(resulting_ast.allocator, prop_name) orelse return error.InvalidEscape;
        // `\P{...}` complements the ranges here (like in-class escapes),
        // so ignoreCase canonicalization in classContains expands the
        // complement set — under (?i), both cases then match \P{Lu}.
        const ranges = if (initially_negated) blk: {
            const comp = try unicode.complementRanges(resulting_ast.allocator, prop_ranges);
            resulting_ast.allocator.free(std.mem.sliceAsBytes(prop_ranges));
            break :blk comp;
        } else prop_ranges;
        const id = try resulting_ast.addNode(.char_class, .{
            .char_class = .{ .negated = false, .ranges = ranges },
        });
        return self.maybeQuantify(id, resulting_ast);
    }

    fn parseUnicodeEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        if (self.peek()) |ch| {
            if (ch == '{') {
                if (!self.isUnicode()) {
                    // `\u{...}` is only an escape in Unicode mode;
                    // otherwise `u` is a literal the `{` may quantify.
                    const id = try resulting_ast.addNode(.literal, .{ .literal = 'u' });
                    return self.maybeQuantify(id, resulting_ast);
                }
                _ = self.advance();
                const end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidUnicodeEscape;
                if (end == 0) return error.InvalidUnicodeEscape;
                const hex_str = self.pattern[self.pos .. self.pos + end];
                // Leading zeros are unlimited; the value must fit.
                const significant = std.mem.trimStart(u8, hex_str, "0");
                if (significant.len > 6) return error.InvalidUnicodeEscape;
                const cp = std.fmt.parseInt(u21, if (significant.len == 0) "0" else significant, 16) catch return error.InvalidUnicodeEscape;
                if (cp > 0x10FFFF) return error.InvalidUnicodeEscape;
                self.pos += @as(u32, @intCast(end)) + 1;
                const id = try resulting_ast.addNode(.literal, .{ .literal = cp });
                return self.maybeQuantify(id, resulting_ast);
            }
        }
        if (self.pos + 4 > self.pattern.len) {
            if (self.isUnicode()) return error.InvalidUnicodeEscape;
            const id = try resulting_ast.addNode(.literal, .{ .literal = 'u' });
            return self.maybeQuantify(id, resulting_ast);
        }
        const hex_str = self.pattern[self.pos..][0..4];
        var cp = std.fmt.parseInt(u21, hex_str, 16) catch {
            if (self.isUnicode()) return error.InvalidUnicodeEscape;
            const id = try resulting_ast.addNode(.literal, .{ .literal = 'u' });
            return self.maybeQuantify(id, resulting_ast);
        };
        self.pos += 4;
        // A high-surrogate escape followed by a low-surrogate escape is
        // a single astral code point in Unicode mode.
        if (self.isUnicode() and cp >= 0xD800 and cp <= 0xDBFF) {
            if (self.pos + 6 <= self.pattern.len and self.pattern[self.pos] == '\\' and self.pattern[self.pos + 1] == 'u') {
                if (std.fmt.parseInt(u21, self.pattern[self.pos + 2 .. self.pos + 6], 16)) |lo| {
                    if (lo >= 0xDC00 and lo <= 0xDFFF) {
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                        self.pos += 6;
                    }
                } else |_| {}
            }
        }
        const id = try resulting_ast.addNode(.literal, .{ .literal = cp });
        return self.maybeQuantify(id, resulting_ast);
    }

    fn parseHexEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        if (self.pos + 2 > self.pattern.len or
            !std.ascii.isHex(self.pattern[self.pos]) or !std.ascii.isHex(self.pattern[self.pos + 1]))
        {
            // Incomplete HexEscapeSequence: SyntaxError in Unicode
            // mode, an identity escape for `x` otherwise.
            if (self.isUnicode()) return error.InvalidEscape;
            const id = try resulting_ast.addNode(.literal, .{ .literal = 'x' });
            return self.maybeQuantify(id, resulting_ast);
        }
        const hex_str = self.pattern[self.pos..][0..2];
        const val = std.fmt.parseInt(u8, hex_str, 16) catch return error.InvalidEscape;
        self.pos += 2;
        const id = try resulting_ast.addNode(.literal, .{ .literal = val });
        return self.maybeQuantify(id, resulting_ast);
    }

    fn parseControlEscape(self: *Parser, resulting_ast: *Ast) ParseError!u32 {
        if (self.pos >= self.pattern.len) return error.UnexpectedEnd;
        const next_ch = self.pattern[self.pos];
        if (!std.ascii.isAlphabetic(next_ch)) {
            // `\c` not followed by a letter: SyntaxError in Unicode
            // mode; an identity escape for `c` otherwise (the
            // following char is parsed as its own atom).
            if (self.isUnicode()) return error.InvalidEscape;
            const id = try resulting_ast.addNode(.literal, .{ .literal = 'c' });
            return self.maybeQuantify(id, resulting_ast);
        }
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
        var saw_set_op = false;
        var saw_range_operand = false;
        while (true) {
            const ch = self.peek() orelse return error.UnclosedClass;
            if (ch == ']') {
                _ = self.advance();
                break;
            }
            if (!first and ch == '&' and self.peekAt(1) == '&') {
                // A bare range cannot be an operand of a set operation.
                if (saw_range_operand) return error.InvalidRange;
                saw_set_op = true;
                self.pos += 2;
                const rhs = try self.parseClassOperandV(resulting_ast);
                defer self.allocator.free(rhs);
                if (self.last_class_operand_range) return error.InvalidRange;
                bitSetIntersect(acc, rhs);
            } else if (!first and ch == '-' and self.peekAt(1) == '-') {
                if (saw_range_operand) return error.InvalidRange;
                saw_set_op = true;
                self.pos += 2;
                const rhs = try self.parseClassOperandV(resulting_ast);
                defer self.allocator.free(rhs);
                if (self.last_class_operand_range) return error.InvalidRange;
                bitSetDifference(acc, rhs);
            } else {
                const rhs = try self.parseClassOperandV(resulting_ast);
                defer self.allocator.free(rhs);
                if (self.last_class_operand_range) {
                    if (saw_set_op) return error.InvalidRange;
                    saw_range_operand = true;
                }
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
            self.last_class_operand_range = false;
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
            self.last_class_operand_range = false;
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
                self.last_class_operand_range = true;
                return bits;
            }
        }
        bitSetAddRange(bits, .{ .start = cp, .end = cp });
        self.last_class_operand_range = false;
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
        var prev_was_set = false;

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
                // A character class escape cannot be a range endpoint.
                if (prev_was_set) return error.InvalidRange;
                if (prev_cp == null) {
                    // Dash after a completed range (or at the start) is a
                    // literal; the following char is parsed normally.
                    try literals.append(self.allocator, '-');
                    continue;
                }
                if (next.? == '\\' and self.isUnicode()) {
                    const e = self.peekAt(1) orelse return error.UnexpectedEnd;
                    if (e == 'p' or e == 'P') return error.InvalidRange;
                }
                const end_cp = try self.readClassChar();
                const start = prev_cp.?;
                if (start > end_cp) return error.InvalidRange;
                try ranges.append(self.allocator, .{ .start = start, .end = end_cp });
                prev_cp = null;
                prev_was_set = false;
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
                        prev_was_set = true;
                    },
                    'w' => {
                        _ = self.advance();
                        try ranges.append(self.allocator, .{ .start = '0', .end = '9' });
                        try ranges.append(self.allocator, .{ .start = 'A', .end = 'Z' });
                        try ranges.append(self.allocator, .{ .start = 'a', .end = 'z' });
                        try ranges.append(self.allocator, .{ .start = '_', .end = '_' });
                        prev_cp = null;
                        prev_was_set = true;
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
                        prev_was_set = true;
                    },
                    'p', 'P' => {
                        if (!self.isUnicode()) {
                            const cp = try self.readClassEscape();
                            prev_cp = cp;
                            prev_was_set = false;
                            try literals.append(self.allocator, cp);
                        } else {
                            _ = self.advance();
                            try self.expect('{');
                            const prop_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidEscape;
                            const prop_name = self.pattern[self.pos..self.pos + prop_end];
                            self.pos += @as(u32, @intCast(prop_end)) + 1;
                            const prop_ranges = try unicode.getRanges(self.allocator, prop_name) orelse return error.InvalidEscape;
                            defer self.allocator.free(std.mem.sliceAsBytes(prop_ranges));
                            if (escape_ch == 'P') {
                                const comp = try unicode.complementRanges(self.allocator, prop_ranges);
                                defer self.allocator.free(std.mem.sliceAsBytes(@constCast(comp)));
                                for (comp) |r| try ranges.append(self.allocator, r);
                            } else {
                                for (prop_ranges) |r| try ranges.append(self.allocator, r);
                            }
                            prev_cp = null;
                            prev_was_set = true;
                        }
                    },
                    'D', 'W', 'S' => {
                        _ = self.advance();
                        var set_ranges = std.ArrayList(ast.Range).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
                        defer set_ranges.deinit(self.allocator);
                        switch (escape_ch) {
                            'D' => try set_ranges.append(self.allocator, .{ .start = '0', .end = '9' }),
                            'W' => {
                                try set_ranges.append(self.allocator, .{ .start = '0', .end = '9' });
                                try set_ranges.append(self.allocator, .{ .start = 'A', .end = 'Z' });
                                try set_ranges.append(self.allocator, .{ .start = 'a', .end = 'z' });
                                try set_ranges.append(self.allocator, .{ .start = '_', .end = '_' });
                            },
                            else => {
                                try set_ranges.append(self.allocator, .{ .start = ' ', .end = ' ' });
                                try set_ranges.append(self.allocator, .{ .start = '\t', .end = '\t' });
                                try set_ranges.append(self.allocator, .{ .start = '\n', .end = '\n' });
                                try set_ranges.append(self.allocator, .{ .start = '\r', .end = '\r' });
                                try set_ranges.append(self.allocator, .{ .start = 0x0B, .end = 0x0B });
                                try set_ranges.append(self.allocator, .{ .start = 0x0C, .end = 0x0C });
                            },
                        }
                        const comp = try unicode.complementRanges(self.allocator, set_ranges.items);
                        defer self.allocator.free(std.mem.sliceAsBytes(@constCast(comp)));
                        for (comp) |r| try ranges.append(self.allocator, r);
                        prev_cp = null;
                        prev_was_set = true;
                    },
                    else => {
                        const cp = try self.readClassEscape();
                        prev_cp = cp;
                        prev_was_set = false;
                        try literals.append(self.allocator, cp);
                    },
                }
            } else {
                const unit = self.decodeUnit();
                prev_cp = unit.cp;
                prev_was_set = false;
                try literals.append(self.allocator, unit.cp);
                self.pos += unit.len;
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
        const unit = self.decodeUnit();
        self.pos += unit.len;
        return unit.cp;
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
                        if (!self.isUnicode()) break :blk @as(u21, 'u');
                        _ = self.advance();
                        const end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '}') orelse return error.InvalidUnicodeEscape;
                        if (end == 0) return error.InvalidUnicodeEscape;
                        const hex_str = self.pattern[self.pos .. self.pos + end];
                        const significant = std.mem.trimStart(u8, hex_str, "0");
                        if (significant.len > 6) return error.InvalidUnicodeEscape;
                        const cp = std.fmt.parseInt(u21, if (significant.len == 0) "0" else significant, 16) catch return error.InvalidUnicodeEscape;
                        if (cp > 0x10FFFF) return error.InvalidUnicodeEscape;
                        self.pos += @as(u32, @intCast(end)) + 1;
                        break :blk cp;
                    }
                }
                if (self.pos + 4 > self.pattern.len) {
                    if (self.isUnicode()) return error.InvalidUnicodeEscape;
                    break :blk @as(u21, 'u');
                }
                const hex_str = self.pattern[self.pos..][0..4];
                var cp = std.fmt.parseInt(u21, hex_str, 16) catch {
                    if (self.isUnicode()) return error.InvalidUnicodeEscape;
                    break :blk @as(u21, 'u');
                };
                self.pos += 4;
                if (self.isUnicode() and cp >= 0xD800 and cp <= 0xDBFF) {
                    if (self.pos + 6 <= self.pattern.len and self.pattern[self.pos] == '\\' and self.pattern[self.pos + 1] == 'u') {
                        if (std.fmt.parseInt(u21, self.pattern[self.pos + 2 .. self.pos + 6], 16)) |lo| {
                            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                                self.pos += 6;
                            }
                        } else |_| {}
                    }
                }
                break :blk cp;
            },
            'x' => blk: {
                if (self.pos + 2 > self.pattern.len or
                    !std.ascii.isHex(self.pattern[self.pos]) or !std.ascii.isHex(self.pattern[self.pos + 1]))
                {
                    if (self.isUnicode()) return error.InvalidEscape;
                    break :blk @as(u21, 'x');
                }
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

    /// Group names follow identifier rules (ID_Start/ID_Continue with
    /// `$`, `_`, ZWNJ/ZWJ) and may not contain lone surrogates.
    fn isValidGroupName(name: []const u8) bool {
        if (name.len == 0) return false;
        var i: usize = 0;
        var first = true;
        while (i < name.len) {
            const b = name[i];
            var cp: u32 = b;
            var len: usize = 1;
            if (b >= 0x80) {
                len = if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else return false;
                if (i + len > name.len) return false;
                cp = b & (if (len == 4) @as(u32, 0x07) else if (len == 3) @as(u32, 0x0F) else @as(u32, 0x1F));
                for (name[i + 1 .. i + len]) |cont| {
                    if (cont & 0xC0 != 0x80) return false;
                    cp = (cp << 6) | (cont & 0x3F);
                }
                if (cp >= 0xD800 and cp <= 0xDFFF) return false;
            }
            const is_id_start = cp == '$' or id_tables.contains(&id_tables.ID_Start, cp);
            const is_id_continue = is_id_start or id_tables.contains(&id_tables.ID_Continue, cp);
            if (first and !is_id_start) return false;
            if (!first and !is_id_continue) return false;
            first = false;
            i += len;
        }
        return true;
    }

    fn hexDigitValue(c: u8) ?u32 {
        const lc = std.ascii.toLower(c);
        if (lc >= '0' and lc <= '9') return lc - '0';
        if (lc >= 'a' and lc <= 'f') return lc - 'a' + 10;
        return null;
    }

    /// Decode a group name: `\uXXXX` and `\u{...}` escapes (with surrogate
    /// pairing for the former) become their code points, re-encoded as
    /// UTF-8. Applies in both Unicode and non-Unicode modes. Lone
    /// surrogates and out-of-range values are errors. Caller owns the
    /// returned slice.
    fn decodeGroupName(self: *Parser, raw: []const u8) ParseError![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.allocator);
        var i: usize = 0;
        while (i < raw.len) {
            const b = raw[i];
            if (b != '\\') {
                try out.append(self.allocator, b);
                i += 1;
                continue;
            }
            if (i + 1 >= raw.len or raw[i + 1] != 'u') return error.InvalidEscape;
            i += 2;
            var cp: u32 = undefined;
            if (i < raw.len and raw[i] == '{') {
                i += 1;
                var val: u32 = 0;
                var digits: usize = 0;
                while (i < raw.len and raw[i] != '}') {
                    const digit = hexDigitValue(raw[i]) orelse return error.InvalidEscape;
                    val = val * 16 + digit;
                    if (val > 0x10FFFF) return error.InvalidEscape;
                    digits += 1;
                    i += 1;
                }
                if (i >= raw.len or digits == 0) return error.InvalidEscape;
                i += 1; // consume '}'
                cp = val;
            } else {
                if (i + 4 > raw.len) return error.InvalidEscape;
                var val: u32 = 0;
                for (raw[i .. i + 4]) |c| {
                    val = val * 16 + (hexDigitValue(c) orelse return error.InvalidEscape);
                }
                i += 4;
                cp = val;
                if (cp >= 0xD800 and cp <= 0xDBFF) {
                    // High surrogate: only valid paired with a following
                    // low-surrogate \u escape.
                    if (i + 6 <= raw.len and raw[i] == '\\' and raw[i + 1] == 'u' and raw[i + 2] != '{') {
                        var lo: u32 = 0;
                        for (raw[i + 2 .. i + 6]) |c| {
                            lo = lo * 16 + (hexDigitValue(c) orelse return error.InvalidEscape);
                        }
                        if (lo < 0xDC00 or lo > 0xDFFF) return error.InvalidEscape;
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                        i += 6;
                    } else {
                        return error.InvalidEscape;
                    }
                }
            }
            if (cp >= 0xD800 and cp <= 0xDFFF) return error.InvalidEscape;
            var buf: [4]u8 = undefined;
            const enc_len = std.unicode.utf8Encode(@intCast(cp), &buf) catch return error.InvalidEscape;
            try out.appendSlice(self.allocator, buf[0..enc_len]);
        }
        return out.toOwnedSlice(self.allocator);
    }

    fn parseNamedGroup(self: *Parser, _: u8, resulting_ast: *Ast) ParseError!u32 {
        const name_end = std.mem.indexOfScalar(u8, self.pattern[self.pos..], '>') orelse return error.UnclosedGroup;
        const name_bytes = self.pattern[self.pos .. self.pos + name_end];
        const name = try self.decodeGroupName(name_bytes);
        if (!isValidGroupName(name)) {
            self.allocator.free(name);
            return error.InvalidEscape;
        }
        self.pos += @as(u32, @intCast(name_end)) + 1;

        // Duplicates within one alternative branch are an error; the
        // same name in a different branch is allowed (ES2025).
        if (self.alt_frames.items.len > 0) {
            const top = &self.alt_frames.items[self.alt_frames.items.len - 1];
            for (top.outer) |existing| {
                if (std.mem.eql(u8, existing, name)) {
                    self.allocator.free(name);
                    return error.DuplicateGroupName;
                }
            }
            for (top.current.items) |existing| {
                if (std.mem.eql(u8, existing, name)) {
                    self.allocator.free(name);
                    return error.DuplicateGroupName;
                }
            }
        }

        self.group_count += 1;
        const capture_index = self.group_count;
        try resulting_ast.named_groups.append(self.allocator, .{
            .name = name,
            .index = capture_index,
        });
        if (self.alt_frames.items.len > 0) {
            const top = &self.alt_frames.items[self.alt_frames.items.len - 1];
            top.current.append(self.allocator, name) catch {};
        }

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

    /// Whether the `{` at `self.pos` starts a `{n}`, `{n,}` or `{n,m}`
    /// quantifier (without consuming anything).
    fn looksLikeBraceQuantifier(self: *Parser) bool {
        var i: usize = self.pos + 1;
        var saw_digit = false;
        while (i < self.pattern.len and std.ascii.isDigit(self.pattern[i])) : (i += 1) saw_digit = true;
        if (!saw_digit) return false;
        if (i < self.pattern.len and self.pattern[i] == ',') {
            i += 1;
            while (i < self.pattern.len and std.ascii.isDigit(self.pattern[i])) : (i += 1) {}
        }
        return i < self.pattern.len and self.pattern[i] == '}';
    }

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
