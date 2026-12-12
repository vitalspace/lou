const std = @import("std");
const casefold = @import("casefold.zig");
const compiler = @import("compiler.zig");
const ast_mod = @import("ast.zig");
const Program = compiler.Program;
const Instruction = compiler.Instruction;
const Opcode = compiler.Opcode;

const SAVE_SLOTS: u32 = 2048;
/// A decoded input code point and the number of bytes it occupies.
const Decoded = struct { cp: u21, len: u32 };
/// Marks a capture slot that has not been written. Zero cannot be used because
/// a group can legitimately match an empty string at input position 0.
const SAVE_UNSET: u32 = std.math.maxInt(u32);

pub const MatchResult = struct {
    span: Span,
    captures: []Capture,
    named: ?[]NamedCapture,
    indices: ?[]Span, // [[start,end], ...] for full match + captures (when has_indices)

    pub fn deinit(self: *MatchResult, allocator: std.mem.Allocator) void {
        allocator.free(self.captures);
        if (self.named) |n| {
            allocator.free(n);
        }
        if (self.indices) |idx| {
            allocator.free(idx);
        }
    }
};

pub const Span = struct {
    start: u32,
    end: u32,
};

pub const Capture = struct {
    span: ?Span,
};

pub const NamedCapture = struct {
    name: []const u8,
    span: ?Span,
};

pub const ExecState = struct {
    last_index: u32 = 0,
    max_steps: u64 = 1_000_000,
};

pub const Thread = struct {
    pc: u32,
    input_pos: u32,
    saves: [SAVE_SLOTS]u32,
    /// Last backward jump executed and the input position at the time. A
    /// repeat that jumps back without consuming input is stopped so that
    /// `/()*/` terminates and can match the empty string.
    last_loop_pc: u32 = std.math.maxInt(u32),
    last_loop_pos: u32 = std.math.maxInt(u32),
    /// Optional-iteration tracking: pc of the loop/optional split that
    /// entered the current iteration and the input position at entry.
    /// A RepeatMatcher iteration that ends where it started is discarded
    /// when it was optional (min already satisfied).
    iter_pc: u32 = std.math.maxInt(u32),
    iter_pos: u32 = std.math.maxInt(u32),
};

pub const Vm = struct {
    allocator: std.mem.Allocator,
    program: Program,
    group_count: u32,
    named_groups: ?[]const ast_mod.NamedGroupEntry,

    pub fn init(allocator: std.mem.Allocator, program: Program, group_count: u32, named_groups: ?[]const ast_mod.NamedGroupEntry) Vm {
        return .{
            .allocator = allocator,
            .program = program,
            .group_count = group_count,
            .named_groups = named_groups,
        };
    }

    pub fn deinit(self: *Vm) void {
        for (self.program.class_data.items) |cd| {
            self.program.allocator.free(cd.ranges);
        }
        self.program.class_data.deinit(self.program.allocator);
        self.program.instructions.deinit(self.program.allocator);
        for (self.program.backref_sets.items) |set| {
            self.program.allocator.free(set);
        }
        self.program.backref_sets.deinit(self.program.allocator);
        for (self.program.clear_sets.items) |set| {
            self.program.allocator.free(set);
        }
        self.program.clear_sets.deinit(self.program.allocator);
    }

    fn applyClearCaptures(self: *const Vm, thread: *Thread, set_idx: u32) void {
        if (set_idx >= self.program.clear_sets.items.len) return;
        for (self.program.clear_sets.items[set_idx]) |cap_idx| {
            const s = cap_idx * 2;
            if (s + 1 < SAVE_SLOTS) {
                thread.saves[s] = SAVE_UNSET;
                thread.saves[s + 1] = SAVE_UNSET;
            }
        }
    }

    /// Consume a named backreference to a name shared by several groups.
    /// When none of the groups participated, matches the empty string;
    /// otherwise matches the capture of a participating group (the first
    /// that matches at the current position). Null means no match.
    fn namedBackrefConsume(self: *const Vm, thread: *const Thread, set_idx: u32, input: []const u8, ignore_case: bool, unicode: bool) ?u32 {
        if (set_idx >= self.program.backref_sets.items.len) return 0;
        var participated = false;
        for (self.program.backref_sets.items[set_idx]) |cap_idx| {
            const cs = thread.saves[cap_idx * 2];
            const ce = thread.saves[cap_idx * 2 + 1];
            if (cs == SAVE_UNSET or ce == SAVE_UNSET) continue;
            participated = true;
            if (ce <= cs) return 0;
            if (backrefConsume(input, thread.input_pos, cs, ce, ignore_case, unicode)) |c| return c;
        }
        if (!participated) return 0;
        return null;
    }

    /// Reverse named backreference: like namedBackrefConsume but the
    /// capture text must end at the current position.
    fn namedBackrefConsumeReverse(self: *const Vm, thread: *const Thread, set_idx: u32, input: []const u8, ignore_case: bool, unicode: bool) ?u32 {
        if (set_idx >= self.program.backref_sets.items.len) return 0;
        var participated = false;
        for (self.program.backref_sets.items[set_idx]) |cap_idx| {
            const cs = thread.saves[cap_idx * 2];
            const ce = thread.saves[cap_idx * 2 + 1];
            if (cs == SAVE_UNSET or ce == SAVE_UNSET) continue;
            participated = true;
            if (ce <= cs) return 0;
            if (backrefConsumeReverse(input, thread.input_pos, cs, ce, ignore_case, unicode)) |c| return c;
        }
        if (!participated) return 0;
        return null;
    }

    /// Decoded code point ending at `pos` (pos > 0): walk back over
    /// UTF-8 continuation bytes to the lead byte and decode there. The
    /// length is clamped to `pos - start` for mid-sequence positions.
    fn decodePrevAt(input: []const u8, pos: u32, unicode: bool) Decoded {
        if (pos == 0 or pos > input.len) return .{ .cp = 0, .len = 0 };
        var start = pos - 1;
        while (start > 0 and (input[start] & 0xC0) == 0x80) start -= 1;
        const d = decodeAt(input, start, unicode);
        return .{ .cp = d.cp, .len = @min(d.len, pos - start) };
    }

    /// One backward non-Unicode `.` step (mirror of
    /// dotAdvanceNonUnicode): a full BMP code point, or one half of an
    /// astral code point in Lou's UTF-8 byte model.
    fn dotPrevNonUnicode(input: []const u8, pos: u32) struct { cp: u21, len: u32 } {
        var start = pos - 1;
        while (start > 0 and (input[start] & 0xC0) == 0x80) start -= 1;
        const d = decodeAt(input, start, false);
        if (d.cp > 0xFFFF) {
            const from_end = (start + d.len) == pos;
            return .{ .cp = @intCast(d.cp), .len = if (from_end) 2 else (pos - start) };
        }
        return .{ .cp = @intCast(d.cp), .len = @min(d.len, pos - start) };
    }

    /// Bytes consumed matching the capture `input[cap_start..cap_end]`
    /// ending at `pos` (reverse backreference), or null.
    fn backrefConsumeReverse(input: []const u8, pos: u32, cap_start: u32, cap_end: u32, ignore_case: bool, unicode: bool) ?u32 {
        const cap_len = cap_end - cap_start;
        if (pos < cap_len) return null;
        const cand_start = pos - cap_len;
        if (ignore_case and unicode) {
            var ci: u32 = cap_end;
            var pi: u32 = pos;
            while (ci > cap_start) {
                if (pi == 0) return null;
                const dc = decodePrevAt(input, ci, true);
                const dp = decodePrevAt(input, pi, true);
                if (dc.len == 0 or dp.len == 0) return null;
                if (canonicalize(dc.cp, true) != canonicalize(dp.cp, true)) return null;
                ci -= dc.len;
                pi -= dp.len;
            }
            if (ci != cap_start or pi != cand_start) return null;
            return cap_len;
        }
        const candidate = input[cand_start..pos];
        const cap_text = input[cap_start..cap_end];
        const matches = if (ignore_case) std.ascii.eqlIgnoreCase(candidate, cap_text) else std.mem.eql(u8, candidate, cap_text);
        return if (matches) cap_len else null;
    }

    pub fn testMatch(self: *const Vm, input: []const u8, flags: Flags) !bool {
        var exec_state = ExecState{};
        var result = try self.exec(input, &exec_state, flags);
        if (result) |*m| {
            m.deinit(self.allocator);
            return true;
        }
        return false;
    }

    pub fn exec(self: *const Vm, input: []const u8, state: *ExecState, flags: Flags) !?MatchResult {
        const start_offset = if (flags.sticky or flags.global) state.last_index else 0;
        var steps: u64 = 0;

        var thread_stack = std.ArrayList(Thread).initCapacity(self.allocator, 0) catch return error.OutOfMemory;
        defer thread_stack.deinit(self.allocator);

        var search_start: u32 = start_offset;
        // Advance by whole code points: starting mid-character would let
        // negated classes match continuation bytes as phantom code units.
        while (search_start <= input.len) : (search_start += if (search_start < input.len) decodeAt(input, search_start, flags.unicode or flags.unicode_sets).len else 1) {
            var saves: [SAVE_SLOTS]u32 = @splat(SAVE_UNSET);
            saves[0] = search_start;
            saves[1] = search_start;

            try thread_stack.append(self.allocator, .{
                .pc = 0,
                .input_pos = search_start,
                .saves = saves,
            });

            while (thread_stack.items.len > 0) {
                if (steps >= state.max_steps) {
                    return error.StepLimitExceeded;
                }
                steps += 1;

                var thread = thread_stack.pop().?;
                const result = self.runThread(input, &thread, &thread_stack, flags);
                switch (result) {
                    .matched => {
                        const end_pos = thread.saves[1];
                        if (flags.global or flags.sticky) {
                            if (end_pos > search_start) {
                                state.last_index = end_pos;
                            } else {
                                state.last_index = search_start + 1;
                            }
                        }
                        return try buildMatchResult(self, thread.saves, search_start, end_pos, flags.has_indices);
                    },
                    .running => {
                        try thread_stack.append(self.allocator, thread);
                    },
                    .failed => {},
                }
            }

            if (flags.sticky) {
                state.last_index = 0;
                return null;
            }

            if (search_start >= input.len) break;
        }

        if (flags.global) state.last_index = 0;
        return null;
    }

    const StepResult = enum {
        matched,
        running,
        failed,
    };

    fn runThread(self: *const Vm, input: []const u8, thread: *Thread, stack: *std.ArrayList(Thread), flags: Flags) StepResult {
        var pc = thread.pc;
        while (pc < self.program.instructions.items.len) {
            const inst = self.program.instructions.items[pc];

            switch (inst.opcode) {
                .match => {
                    thread.saves[1] = thread.input_pos;
                    return .matched;
                },
                .fail => {
                    return .failed;
                },
                .char => {
                    const cp = inst.operand1;
                    if (thread.input_pos >= input.len) return .failed;
                    const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                    if (flags.unicode or flags.unicode_sets) {
                        const d = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                        const matches = if (ignore_case)
                            canonicalize(d.cp, true) == canonicalize(cp, true)
                        else
                            d.cp == cp;
                        if (!matches) return .failed;
                        pc += 1;
                        thread.input_pos += d.len;
                    } else if (cp > 127) {
                        // BMP literal in non-Unicode mode: one decoded
                        // code point, canonicalized like Unicode mode
                        // but with the simple-uppercase mapping.
                        const d = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                        const matches = if (ignore_case)
                            canonicalize(d.cp, false) == canonicalize(cp, false)
                        else
                            d.cp == cp;
                        if (!matches) return .failed;
                        pc += 1;
                        thread.input_pos += d.len;
                    } else {
                        const ch = input[thread.input_pos];
                        if (!charsEqual(ch, @as(u21, @intCast(cp)), ignore_case)) return .failed;
                        pc += 1;
                        thread.input_pos += 1;
                    }
                },
                .any => {
                    if (thread.input_pos >= input.len) return .failed;
                    if (flags.unicode or flags.unicode_sets) {
                        const d = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                        if (isLineTerminator(d.cp) and !effectiveFlag(flags.dot_all, inst.operand2, INLINE_S_ON, INLINE_S_OFF)) return .failed;
                        pc += 1;
                        thread.input_pos += d.len;
                    } else {
                        const adv = dotAdvanceNonUnicode(input, thread.input_pos);
                        if (isLineTerminator(adv.cp) and !effectiveFlag(flags.dot_all, inst.operand2, INLINE_S_ON, INLINE_S_OFF)) return .failed;
                        pc += 1;
                        thread.input_pos += adv.len;
                    }
                },
                .class => {
                    if (thread.input_pos >= input.len) return .failed;
                    const class_idx = inst.operand1;
                    if (class_idx >= self.program.class_data.items.len) return .failed;
                    const class_info = self.program.class_data.items[class_idx];
                    const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                    const d: Decoded = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                    var in_class = classContains(class_info, d.cp, ignore_case, flags.unicode or flags.unicode_sets);
                    if (class_info.negated) in_class = !in_class;
                    if (!in_class) return .failed;
                    pc += 1;
                    thread.input_pos += d.len;
                },
                .jmp => {
                    // Marked loop-back jump (operand2 == 1): an optional
                    // iteration that matched empty is discarded; failing
                    // here backtracks to the split's alternate thread,
                    // which holds the pre-iteration captures.
                    if (inst.operand2 == 1 and thread.iter_pc == inst.operand1 and thread.iter_pos == thread.input_pos) return .failed;
                    if (inst.operand1 <= pc) {
                        if (thread.last_loop_pc == pc and thread.last_loop_pos == thread.input_pos) return .failed;
                        thread.last_loop_pc = pc;
                        thread.last_loop_pos = thread.input_pos;
                    }
                    pc = inst.operand1;
                },
                .split => {
                    var pushed = Thread{
                        .pc = inst.operand2,
                        .input_pos = thread.input_pos,
                        .saves = thread.saves,
                        .last_loop_pc = thread.last_loop_pc,
                        .last_loop_pos = thread.last_loop_pos,
                        .iter_pc = thread.iter_pc,
                        .iter_pos = thread.iter_pos,
                    };
                    // aux 1: loop split, body is the preferred branch
                    // (operand1, taken by this thread). aux 2: body is
                    // operand2 (the pushed thread).
                    if (inst.aux == 2) {
                        pushed.iter_pc = pc;
                        pushed.iter_pos = thread.input_pos;
                    }
                    stack.append(self.allocator, pushed) catch return .failed;
                    if (inst.aux == 1) {
                        thread.iter_pc = pc;
                        thread.iter_pos = thread.input_pos;
                    }
                    pc = inst.operand1;
                },
                .save => {
                    const slot = inst.operand1;
                    if (slot < SAVE_SLOTS) {
                        thread.saves[slot] = thread.input_pos;
                    }
                    pc += 1;
                },
                .assert_bol => {
                    const is_start = thread.input_pos == 0;
                    const multiline = effectiveFlag(flags.multiline, inst.operand2, INLINE_M_ON, INLINE_M_OFF);
                    const at_newline = if (multiline and thread.input_pos > 0)
                        isLineTerminator(prevCpAt(input, thread.input_pos))
                    else
                        false;
                    if (!is_start and !at_newline) return .failed;
                    pc += 1;
                },
                .assert_eol => {
                    const is_end = thread.input_pos >= input.len;
                    const multiline = effectiveFlag(flags.multiline, inst.operand2, INLINE_M_ON, INLINE_M_OFF);
                    const at_newline = if (multiline and thread.input_pos < input.len)
                        isLineTerminator(decodeAt(input, thread.input_pos, false).cp)
                    else
                        false;
                    // Without /m, `$` matches only at the very end (ES
                    // has no before-final-terminator rule).
                    if (!is_end and !at_newline) return .failed;
                    pc += 1;
                },
                .assert_wb => {
                    const inverted = inst.operand1 != 0;
                    const unicode_mode = flags.unicode or flags.unicode_sets;
                    const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                    const left_w = thread.input_pos > 0 and isWordCp(prevCpAt(input, thread.input_pos), unicode_mode, ignore_case);
                    const right_w = thread.input_pos < input.len and isWordCp(decodeAt(input, thread.input_pos, unicode_mode).cp, unicode_mode, ignore_case);
                    const is_boundary = left_w != right_w;
                    if (inverted) {
                        if (is_boundary) return .failed;
                    } else {
                        if (!is_boundary) return .failed;
                    }
                    pc += 1;
                },
                .look_start => {
                    const positive = inst.operand1 != 0;
                    const is_forward = inst.operand2 != 0;

                    if (is_forward) {
                        const saved_pos = thread.input_pos;
                        var look_thread = Thread{
                            .pc = pc + 1,
                            .input_pos = thread.input_pos,
                            .saves = thread.saves,
                        };
                        var look_stack = std.ArrayList(Thread).initCapacity(self.allocator, 0) catch return .failed;
                        defer look_stack.deinit(self.allocator);

                        const result = runLookaroundInternal(self, input, &look_thread, &look_stack, flags, null);
                        if (result == .matched) {
                            if (!positive) return .failed;
                            thread.saves = look_thread.saves;
                            thread.input_pos = saved_pos;
                            pc = look_thread.pc;
                        } else {
                            if (positive) return .failed;
                            pc = skipLookEnd(self, pc + 1);
                        }
                    } else {
                        // ---- LOOKBEHIND (backward) ----
                        // The body was compiled in reverse form
                        // (compileNodeRev): run it once starting at the
                        // current position, consuming input backwards.
                        // Spec choice order (alternatives, quantifier
                        // greediness, capture persistence) then matches
                        // direction -1 evaluation.
                        const saved_pos = thread.input_pos;
                        var lb_thread = Thread{
                            .pc = pc + 1,
                            .input_pos = saved_pos,
                            .saves = thread.saves,
                        };
                        var lb_stack = std.ArrayList(Thread).initCapacity(self.allocator, 0) catch return .failed;
                        defer lb_stack.deinit(self.allocator);
                        const result = runLookaroundInternal(self, input, &lb_thread, &lb_stack, flags, null);
                        if (result == .matched) {
                            if (!positive) return .failed;
                            thread.saves = lb_thread.saves;
                            thread.input_pos = saved_pos;
                            pc = skipLookEnd(self, pc + 1);
                        } else {
                            if (positive) return .failed;
                            pc = skipLookEnd(self, pc + 1);
                        }
                    }
                },
                .look_end => {
                    pc += 1;
                },
                .backref => {
                    const cap_idx = inst.operand1;
                    const start_slot = cap_idx * 2;
                    const end_slot = cap_idx * 2 + 1;
                    const cap_start = thread.saves[start_slot];
                    const cap_end = thread.saves[end_slot];
                    // A backreference to an unmatched or empty group matches
                    // the empty string, as in ECMAScript.
                    if (cap_start == SAVE_UNSET or cap_end == SAVE_UNSET or cap_end <= cap_start) {
                        pc += 1;
                        continue;
                    }
                    const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                    const consumed = backrefConsume(input, thread.input_pos, cap_start, cap_end, ignore_case, flags.unicode or flags.unicode_sets) orelse return .failed;
                    thread.input_pos += consumed;
                    pc += 1;
                },
                .backref_named => {
                    const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                    const consumed = self.namedBackrefConsume(thread, inst.operand1, input, ignore_case, flags.unicode or flags.unicode_sets) orelse return .failed;
                    thread.input_pos += consumed;
                    pc += 1;
                },
                .clear_captures => {
                    self.applyClearCaptures(thread, inst.operand1);
                    pc += 1;
                },
                .iter_empty_fail => {
                    if (thread.iter_pc == inst.operand1 and thread.iter_pos == thread.input_pos) return .failed;
                    pc += 1;
                },
                // Reverse-execution opcodes only appear inside lookbehind
                // segments, which run through runLookaroundInternal.
                .char_rev, .any_rev, .class_rev, .backref_rev, .backref_named_rev => return .failed,
            }
        }
        return .failed;
    }

    fn skipLookEnd(self: *const Vm, start_pc: u32) u32 {
        var p: u32 = start_pc;
        var depth: u32 = 1;
        while (p < self.program.instructions.items.len) {
            if (self.program.instructions.items[p].opcode == .look_start) {
                depth += 1;
            } else if (self.program.instructions.items[p].opcode == .look_end) {
                depth -= 1;
                if (depth == 0) return p + 1;
            }
            p += 1;
        }
        return p;
    }

    /// Run a lookaround body. When `end_target` is set (lookbehind
    /// trials), reaching look_end at any other position fails the
    /// current thread and backtracks into the remaining alternatives
    /// instead of accepting the first path that ends elsewhere.
    fn runLookaroundInternal(self: *const Vm, input: []const u8, thread: *Thread, stack: *std.ArrayList(Thread), flags: Flags, end_target: ?u32) StepResult {
        while (true) {
            var pc = thread.pc;
            while (pc < self.program.instructions.items.len) {
                const inst = self.program.instructions.items[pc];
                if (inst.opcode == .look_end) {
                    if (end_target) |target| {
                        if (thread.input_pos != target) break;
                    }
                    thread.saves[1] = thread.input_pos;
                    thread.pc = pc + 1;
                    return .matched;
                }
                if (inst.opcode == .match) {
                    if (end_target) |target| {
                        if (thread.input_pos != target) break;
                    }
                    thread.saves[1] = thread.input_pos;
                    return .matched;
                }
                switch (inst.opcode) {
                    .match => unreachable,
                    .fail => break,
                    .char => {
                        const cp = inst.operand1;
                        if (thread.input_pos >= input.len) break;
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        if (flags.unicode or flags.unicode_sets) {
                            const d = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                            const matches = if (ignore_case)
                                canonicalize(d.cp, true) == canonicalize(cp, true)
                            else
                                d.cp == cp;
                            if (!matches) break;
                            pc += 1;
                            thread.input_pos += d.len;
                        } else if (cp > 127) {
                            const d = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                            const matches = if (ignore_case)
                                canonicalize(d.cp, false) == canonicalize(cp, false)
                            else
                                d.cp == cp;
                            if (!matches) break;
                            pc += 1;
                            thread.input_pos += d.len;
                        } else {
                            const ch = input[thread.input_pos];
                            if (!charsEqual(ch, @as(u21, @intCast(cp)), ignore_case)) break;
                            pc += 1;
                            thread.input_pos += 1;
                        }
                    },
                    .any => {
                        if (thread.input_pos >= input.len) break;
                        if (flags.unicode or flags.unicode_sets) {
                            const d = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                            if (isLineTerminator(d.cp) and !effectiveFlag(flags.dot_all, inst.operand2, INLINE_S_ON, INLINE_S_OFF)) break;
                            pc += 1;
                            thread.input_pos += d.len;
                        } else {
                            const adv = dotAdvanceNonUnicode(input, thread.input_pos);
                            if (isLineTerminator(adv.cp) and !effectiveFlag(flags.dot_all, inst.operand2, INLINE_S_ON, INLINE_S_OFF)) break;
                            pc += 1;
                            thread.input_pos += adv.len;
                        }
                    },
                    .class => {
                        if (thread.input_pos >= input.len) break;
                        const class_idx = inst.operand1;
                        if (class_idx >= self.program.class_data.items.len) break;
                        const class_info = self.program.class_data.items[class_idx];
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const d: Decoded = decodeAt(input, thread.input_pos, flags.unicode or flags.unicode_sets);
                        var in_class = classContains(class_info, d.cp, ignore_case, flags.unicode or flags.unicode_sets);
                        if (class_info.negated) in_class = !in_class;
                        if (!in_class) break;
                        pc += 1;
                        thread.input_pos += d.len;
                    },
                    .jmp => {
                        if (inst.operand2 == 1 and thread.iter_pc == inst.operand1 and thread.iter_pos == thread.input_pos) break;
                        if (inst.operand1 <= pc) {
                            if (thread.last_loop_pc == pc and thread.last_loop_pos == thread.input_pos) break;
                            thread.last_loop_pc = pc;
                            thread.last_loop_pos = thread.input_pos;
                        }
                        pc = inst.operand1;
                    },
                    .split => {
                        var pushed = Thread{
                            .pc = inst.operand2,
                            .input_pos = thread.input_pos,
                            .saves = thread.saves,
                            .last_loop_pc = thread.last_loop_pc,
                            .last_loop_pos = thread.last_loop_pos,
                            .iter_pc = thread.iter_pc,
                            .iter_pos = thread.iter_pos,
                        };
                        if (inst.aux == 2) {
                            pushed.iter_pc = pc;
                            pushed.iter_pos = thread.input_pos;
                        }
                        stack.append(self.allocator, pushed) catch return .failed;
                        if (inst.aux == 1) {
                            thread.iter_pc = pc;
                            thread.iter_pos = thread.input_pos;
                        }
                        pc = inst.operand1;
                    },
                    .save => {
                        const slot = inst.operand1;
                        if (slot < SAVE_SLOTS) {
                            thread.saves[slot] = thread.input_pos;
                        }
                        pc += 1;
                    },
                    .assert_bol => {
                        const is_start = thread.input_pos == 0;
                        const multiline = effectiveFlag(flags.multiline, inst.operand2, INLINE_M_ON, INLINE_M_OFF);
                        const at_newline = if (multiline and thread.input_pos > 0)
                            isLineTerminator(prevCpAt(input, thread.input_pos))
                        else
                            false;
                        if (!is_start and !at_newline) break;
                        pc += 1;
                    },
                    .assert_eol => {
                        const is_end = thread.input_pos >= input.len;
                        const multiline = effectiveFlag(flags.multiline, inst.operand2, INLINE_M_ON, INLINE_M_OFF);
                        const at_newline = if (multiline and thread.input_pos < input.len)
                            isLineTerminator(decodeAt(input, thread.input_pos, false).cp)
                        else
                            false;
                        if (!is_end and !at_newline) break;
                        pc += 1;
                    },
                    .assert_wb => {
                        const inverted = inst.operand1 != 0;
                        const unicode_mode = flags.unicode or flags.unicode_sets;
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const left_w = thread.input_pos > 0 and isWordCp(prevCpAt(input, thread.input_pos), unicode_mode, ignore_case);
                        const right_w = thread.input_pos < input.len and isWordCp(decodeAt(input, thread.input_pos, unicode_mode).cp, unicode_mode, ignore_case);
                        const is_boundary = left_w != right_w;
                        if (inverted) {
                            if (is_boundary) break;
                        } else {
                            if (!is_boundary) break;
                        }
                        pc += 1;
                    },
                    .backref => {
                        const cap_idx = inst.operand1;
                        const start_slot = cap_idx * 2;
                        const end_slot = cap_idx * 2 + 1;
                        const cap_start = thread.saves[start_slot];
                        const cap_end = thread.saves[end_slot];
                        if (cap_start == SAVE_UNSET or cap_end == SAVE_UNSET or cap_end <= cap_start) {
                            pc += 1;
                            continue;
                        }
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const consumed = backrefConsume(input, thread.input_pos, cap_start, cap_end, ignore_case, flags.unicode or flags.unicode_sets) orelse break;
                        thread.input_pos += consumed;
                        pc += 1;
                    },
                    .backref_named => {
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const consumed = self.namedBackrefConsume(thread, inst.operand1, input, ignore_case, flags.unicode or flags.unicode_sets) orelse break;
                        thread.input_pos += consumed;
                        pc += 1;
                    },
                    .clear_captures => {
                        self.applyClearCaptures(thread, inst.operand1);
                        pc += 1;
                    },
                    .iter_empty_fail => {
                        if (thread.iter_pc == inst.operand1 and thread.iter_pos == thread.input_pos) break;
                        pc += 1;
                    },
                    .char_rev => {
                        if (thread.input_pos == 0) break;
                        const cp = inst.operand1;
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const unicode_mode = flags.unicode or flags.unicode_sets;
                        const d = decodePrevAt(input, thread.input_pos, unicode_mode);
                        const matches = if (ignore_case)
                            canonicalize(d.cp, unicode_mode) == canonicalize(cp, unicode_mode)
                        else
                            d.cp == cp;
                        if (!matches) break;
                        pc += 1;
                        thread.input_pos -= d.len;
                    },
                    .any_rev => {
                        if (thread.input_pos == 0) break;
                        const unicode_mode = flags.unicode or flags.unicode_sets;
                        if (unicode_mode) {
                            const d = decodePrevAt(input, thread.input_pos, true);
                            if (isLineTerminator(@intCast(d.cp)) and !effectiveFlag(flags.dot_all, inst.operand2, INLINE_S_ON, INLINE_S_OFF)) break;
                            pc += 1;
                            thread.input_pos -= d.len;
                        } else {
                            const adv = dotPrevNonUnicode(input, thread.input_pos);
                            if (isLineTerminator(adv.cp) and !effectiveFlag(flags.dot_all, inst.operand2, INLINE_S_ON, INLINE_S_OFF)) break;
                            pc += 1;
                            thread.input_pos -= adv.len;
                        }
                    },
                    .class_rev => {
                        if (thread.input_pos == 0) break;
                        const class_idx = inst.operand1;
                        if (class_idx >= self.program.class_data.items.len) break;
                        const class_info = self.program.class_data.items[class_idx];
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const unicode_mode = flags.unicode or flags.unicode_sets;
                        const d = decodePrevAt(input, thread.input_pos, unicode_mode);
                        var in_class = classContains(class_info, @intCast(d.cp), ignore_case, unicode_mode);
                        if (class_info.negated) in_class = !in_class;
                        if (!in_class) break;
                        pc += 1;
                        thread.input_pos -= d.len;
                    },
                    .backref_rev => {
                        const cap_idx = inst.operand1;
                        const start_slot = cap_idx * 2;
                        const end_slot = cap_idx * 2 + 1;
                        const cap_start = thread.saves[start_slot];
                        const cap_end = thread.saves[end_slot];
                        if (cap_start == SAVE_UNSET or cap_end == SAVE_UNSET or cap_end <= cap_start) {
                            pc += 1;
                            continue;
                        }
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const consumed = backrefConsumeReverse(input, thread.input_pos, cap_start, cap_end, ignore_case, flags.unicode or flags.unicode_sets) orelse break;
                        thread.input_pos -= consumed;
                        pc += 1;
                    },
                    .backref_named_rev => {
                        const ignore_case = effectiveFlag(flags.ignore_case, inst.operand2, INLINE_I_ON, INLINE_I_OFF);
                        const consumed = self.namedBackrefConsumeReverse(thread, inst.operand1, input, ignore_case, flags.unicode or flags.unicode_sets) orelse break;
                        thread.input_pos -= consumed;
                        pc += 1;
                    },
                    .look_start => {
                        // Nested assertion inside a lookaround body:
                        // evaluate it (forward span or reverse segment)
                        // and resume this loop after the span, keeping
                        // capture propagation; never fall through to the
                        // outer program the way runThread would.
                        const positive = inst.operand1 != 0;
                        const saved_pos = thread.input_pos;
                        var inner_thread = Thread{
                            .pc = pc + 1,
                            .input_pos = saved_pos,
                            .saves = thread.saves,
                        };
                        var inner_stack = std.ArrayList(Thread).initCapacity(self.allocator, 0) catch return .failed;
                        defer inner_stack.deinit(self.allocator);
                        const result = runLookaroundInternal(self, input, &inner_thread, &inner_stack, flags, null);
                        if (result == .matched) {
                            if (!positive) break;
                            thread.saves = inner_thread.saves;
                            thread.input_pos = saved_pos;
                            pc = skipLookEnd(self, pc + 1);
                        } else {
                            if (positive) break;
                            pc = skipLookEnd(self, pc + 1);
                        }
                    },
                    .look_end => {
                        thread.pc = pc;
                        return .matched;
                    },
                }
            }
            if (stack.items.len > 0) {
                thread.* = stack.pop().?;
            } else {
                return .failed;
            }
        }
    }

    fn buildMatchResult(self: *const Vm, saves: [SAVE_SLOTS]u32, start: u32, end: u32, has_indices: bool) !MatchResult {
        const allocator = self.allocator;

        var captures = try allocator.alloc(Capture, self.group_count);
        for (0..self.group_count) |i| {
            const s = saves[i * 2 + 2];
            const e = saves[i * 2 + 3];
            if (s != SAVE_UNSET and e != SAVE_UNSET) {
                captures[i] = .{ .span = .{ .start = s, .end = e } };
            } else {
                captures[i] = .{ .span = null };
            }
        }

        var named: ?[]NamedCapture = null;
        if (self.named_groups) |ng| {
            named = try allocator.alloc(NamedCapture, ng.len);
            for (ng, 0..) |entry, j| {
                const cap_idx = entry.index - 1;
                named.?[j] = .{
                    .name = entry.name,
                    .span = captures[cap_idx].span,
                };
            }
        }

        var indices: ?[]Span = null;
        if (has_indices) {
            indices = try allocator.alloc(Span, self.group_count + 1);
            indices.?[0] = .{ .start = start, .end = end };
            for (0..self.group_count) |i| {
                if (captures[i].span) |s| {
                    indices.?[i + 1] = s;
                } else {
                    indices.?[i + 1] = .{ .start = 0, .end = 0 };
                }
            }
        }

        return .{
            .span = .{ .start = start, .end = end },
            .captures = captures,
            .named = named,
            .indices = indices,
        };
    }

    fn decodeCpManual(input: []const u8, pos: u32) Decoded {
        const b = input[pos];
        if (b < 0x80) return .{ .cp = b, .len = 1 };
        const len: usize = if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else return .{ .cp = b, .len = 1 };
        if (pos + len > input.len) return .{ .cp = b, .len = 1 };
        var cp: u32 = b & (if (len == 4) @as(u32, 0x07) else if (len == 3) @as(u32, 0x0F) else @as(u32, 0x1F));
        for (input[pos + 1 .. pos + len]) |cont| {
            if (cont & 0xC0 != 0x80) return .{ .cp = b, .len = 1 };
            cp = (cp << 6) | (cont & 0x3F);
        }
        return .{ .cp = @intCast(cp), .len = @intCast(len) };
    }

    /// Decode at `pos`; in Unicode mode a CESU-8 surrogate pair
    /// combines into a single astral code point.
    fn decodeAt(input: []const u8, pos: u32, unicode: bool) Decoded {
        const d = decodeCpManual(input, pos);
        if (unicode and d.cp >= 0xD800 and d.cp <= 0xDBFF) {
            const next_pos = pos + d.len;
            if (next_pos < input.len) {
                const d2 = decodeCpManual(input, next_pos);
                if (d2.cp >= 0xDC00 and d2.cp <= 0xDFFF) {
                    const cp: u21 = @intCast(0x10000 + ((@as(u32, d.cp) - 0xD800) << 10) + (@as(u32, d2.cp) - 0xDC00));
                    return .{ .cp = cp, .len = d.len + d2.len };
                }
            }
        }
        return d;
    }

    fn isLineTerminator(cp: u21) bool {
        return cp == '\n' or cp == '\r' or cp == 0x2028 or cp == 0x2029;
    }

    fn classContains(class_info: compiler.Program.ClassInfo, cp: u21, ignore_case: bool, unicode: bool) bool {
        if (!ignore_case) {
            for (class_info.ranges) |r| {
                if (cp >= r.start and cp <= r.end) return true;
            }
            return false;
        }
        // IgnoreCase expansion (spec CanonicalizeRanges): a char matches
        // when it, its fold, or its uppercase form is in a range, or when
        // its fold lands in a range after endpoint canonicalization
        // (covers fold-equivalences like U+212A -> k). This also gives
        // \P{...} under (?i) the complemented-set expansion browsers do.
        const folded = canonicalize(cp, unicode);
        const upper = canonicalize(cp, false);
        for (class_info.ranges) |r| {
            if (cp >= r.start and cp <= r.end) return true;
            if (folded >= r.start and folded <= r.end) return true;
            if (upper >= r.start and upper <= r.end) return true;
            var lo = canonicalize(r.start, unicode);
            var hi = canonicalize(r.end, unicode);
            if (lo > hi) {
                const tmp = lo;
                lo = hi;
                hi = tmp;
            }
            if (folded >= lo and folded <= hi) return true;
        }
        return false;
    }

    /// ECMAScript Canonicalize for ignoreCase matching: simple case
    /// folding in Unicode mode, simple uppercase mapping otherwise.
    fn canonicalize(cp_in: u32, unicode: bool) u32 {
        if (cp_in < 128) {
            const c: u8 = @intCast(cp_in);
            return if (unicode) std.ascii.toLower(c) else std.ascii.toUpper(c);
        }
        if (cp_in > 0x10FFFF) return cp_in;
        const cp: u21 = @intCast(cp_in);
        if (unicode) return casefold.simpleCaseFoldKey(cp) orelse cp_in;
        return casefold.simpleUpperKey(cp) orelse cp_in;
    }

    /// Bytes consumed at `pos` when matching the capture
    /// `input[cap_start..cap_end]` as a backreference, or null.
    fn backrefConsume(input: []const u8, pos: u32, cap_start: u32, cap_end: u32, ignore_case: bool, unicode: bool) ?u32 {
        const cap_text = input[cap_start..cap_end];
        if (ignore_case and unicode) {
            var ci: u32 = cap_start;
            var pi: u32 = pos;
            while (ci < cap_end) {
                if (pi >= input.len) return null;
                const dc = decodeAt(input, ci, unicode);
                const dp = decodeAt(input, pi, unicode);
                if (canonicalize(dc.cp, true) != canonicalize(dp.cp, true)) return null;
                ci += dc.len;
                pi += dp.len;
            }
            return pi - pos;
        }
        if (pos + cap_text.len > input.len) return null;
        const candidate = input[pos .. pos + cap_text.len];
        const matches = if (ignore_case) std.ascii.eqlIgnoreCase(candidate, cap_text) else std.mem.eql(u8, candidate, cap_text);
        return if (matches) @as(u32, @intCast(cap_text.len)) else null;
    }

    fn isWordChar(ch: u8) bool {
        return switch (ch) {
            'A'...'Z', 'a'...'z', '0'...'9', '_' => true,
            else => false,
        };
    }

    /// One non-Unicode `.` step: consumes one UTF-16 code unit — a full
    /// BMP code point, or half of an astral code point (2 of its 4
    /// UTF-8 bytes; match slicing transcodes halves to CESU-8).
    fn dotAdvanceNonUnicode(input: []const u8, pos: u32) struct { cp: u21, len: u32 } {
        if ((input[pos] & 0xC0) == 0x80) {
            var start = pos;
            while (start > 0 and (input[start] & 0xC0) == 0x80) start -= 1;
            const lead = decodeAt(input, start, false);
            if (lead.cp > 0xFFFF) return .{ .cp = @intCast(lead.cp), .len = (start + lead.len) - pos };
            return .{ .cp = input[pos], .len = 1 };
        }
        const d = decodeAt(input, pos, false);
        return .{ .cp = @intCast(d.cp), .len = if (d.cp <= 0xFFFF) d.len else 2 };
    }

    /// Code point ending at `pos` (pos > 0): walk back over UTF-8
    /// continuation bytes to the lead byte and decode.
    fn prevCpAt(input: []const u8, pos: u32) u21 {
        if (pos == 0 or pos > input.len) return 0;
        var start = pos - 1;
        while (start > 0 and (input[start] & 0xC0) == 0x80) start -= 1;
        return @intCast(decodeAt(input, start, true).cp);
    }

    /// Word-character test for \b: the ASCII set, extended under an
    /// ignoreCase modifier in Unicode mode by Canonicalize membership
    /// (e.g. U+017F and U+212A become word chars via folding to s/k).
    fn isWordCp(cp: u32, unicode: bool, ignore_case: bool) bool {
        if (cp < 128 and isWordChar(@intCast(cp))) return true;
        if (ignore_case and unicode) {
            const folded = canonicalize(cp, true);
            if (folded < 128) return isWordChar(@intCast(folded));
        }
        return false;
    }

    fn charsEqual(a: u8, b: u21, ignore_case: bool) bool {
        if (ignore_case) {
            return canonicalize(a, false) == canonicalize(b, false);
        }
        return a == b;
    }
};

pub const Flags = struct {
    global: bool = false,
    ignore_case: bool = false,
    multiline: bool = false,
    dot_all: bool = false,
    unicode: bool = false,
    unicode_sets: bool = false,
    sticky: bool = false,
    has_indices: bool = false,
};

// Inline modifier bits stored in an instruction's operand2. One pair of
// force-on/force-off bits per settable flag (i, m, s).
const INLINE_I_ON: u32 = 0b000001;
const INLINE_I_OFF: u32 = 0b000010;
const INLINE_M_ON: u32 = 0b000100;
const INLINE_M_OFF: u32 = 0b001000;
const INLINE_S_ON: u32 = 0b010000;
const INLINE_S_OFF: u32 = 0b100000;

fn effectiveFlag(base: bool, bits: u32, on_bit: u32, off_bit: u32) bool {
    if (bits & off_bit != 0) return false;
    if (bits & on_bit != 0) return true;
    return base;
}
