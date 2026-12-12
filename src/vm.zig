const std = @import("std");
const ast = @import("ast.zig");
const Value = ast.Value;
const Environment = @import("evaluator.zig").Environment;
const builtinsTypes = @import("./types/types.zig");
const evaluate = @import("evaluator.zig").evaluate;
const invokeBoundFunction = @import("evaluator.zig").invokeBoundFunction;
const invokeBuiltinMethodStub = @import("evaluator.zig").invokeBuiltinMethodStub;
const createBuiltinFunctionStub = @import("evaluator.zig").createBuiltinFunctionStub;
const functionMod = @import("./builtins/function/function.zig");
const GeneratorObject = @import("./types/runtime.zig").GeneratorObject;
const evaluateGeneratorNext = @import("evaluator.zig").evaluateGeneratorNext;
const evaluateGeneratorReturn = @import("evaluator.zig").evaluateGeneratorReturn;
const evaluateGeneratorThrow = @import("evaluator.zig").evaluateGeneratorThrow;
const callFunctionValue = @import("evaluator.zig").callFunctionValue;
const bodyHasUseStrict = @import("evaluator.zig").bodyHasUseStrict;
const canPutProperty = @import("evaluator.zig").canPutProperty;
const toPrimitiveForAddition = @import("evaluator.zig").toPrimitiveForAddition;
const arraySetLength = @import("evaluator.zig").arraySetLength;
const bindArgumentsObject = @import("evaluator.zig").bindArgumentsObject;
const predeclareLexicals = @import("evaluator.zig").predeclareLexicals;
const throwError = @import("./builtins/error.zig").throwError;
const runtime = @import("./types/runtime.zig");
const objectPrototypeMod = @import("./builtins/object/prototype.zig");
const coercion = @import("coercion.zig");
const regexpMod = @import("./builtins/regex/regexp.zig");
const typedArrayMod = @import("./builtins/typedarray.zig");
const iteratorMod = @import("./builtins/iterator.zig");
const symbolMod = @import("./builtins/symbol.zig");
const eventEmitterMod = @import("./builtins/events.zig");

pub const Op = enum(u8) {
    constant,
    add,
    sub,
    mul,
    div,
    mod_,
    negate,
    eq,
    ne,
    strict_eq,
    strict_ne,
    lt,
    gt,
    le,
    ge,
    not_,
    and_,
    or_,
    nullish,
    true_,
    false_,
    null_,
    void_,
    pop,
    dup,
    def_global,
    get_global,
    set_global,
    try_get_global,
    get_local,
    set_local,
    jump,
    jump_if_false,
    jump_if_true,
    jump_if_not_nullish,
    loop,
    make_array,
    index_get,
    get_prop,
    make_object,
    set_prop,
    bit_and,
    bit_or,
    bit_xor,
    bit_not,
    left_shift,
    right_shift,
    unsigned_right_shift,
    pow,
    eval_node,
    builtin,
    method_call,
    call,
    make_closure,
    enter_loop_scope,
    next_loop_scope,
    exit_loop_scope,
    ret,
    get_iterator,
    iterator_next,
    get_for_in_keys,
    throw_stmt,
    set_handler,
    clear_handler,
    save_error,
    throw_rethrow,
    typeof_op,
    new_target,
};

pub const Chunk = struct {
    code: std.ArrayList(u8),
    consts: std.ArrayList(Value),
    allocator: std.mem.Allocator,

    pub fn init(a: std.mem.Allocator) Chunk {
        return .{ .code = std.ArrayList(u8).initCapacity(a, 256) catch unreachable, .consts = std.ArrayList(Value).initCapacity(a, 64) catch unreachable, .allocator = a };
    }
    pub fn deinit(self: *Chunk) void {
        self.code.deinit(self.allocator);
        self.consts.deinit(self.allocator);
    }
    fn w8(self: *Chunk, b: u8) void {
        self.code.append(self.allocator, b) catch {};
    }
    fn w16(self: *Chunk, v: u16) void {
        self.w8(@truncate(v >> 8));
        self.w8(@truncate(v & 0xff));
    }
    fn op(self: *Chunk, o: Op) void {
        self.w8(@backingInt(o));
    }
    fn op2(self: *Chunk, o: Op, b: u8) void {
        self.op(o);
        self.w8(b);
    }
    fn op2w(self: *Chunk, o: Op, v: u16) void {
        self.op(o);
        self.w16(v);
    }
    fn addC(self: *Chunk, v: Value) u16 {
        self.consts.append(self.allocator, v) catch {};
        return @intCast(self.consts.items.len - 1);
    }
    fn emitC(self: *Chunk, v: Value) void {
        self.op(.constant);
        self.w16(self.addC(v));
    }
    fn emitS(self: *Chunk, s: []const u8) u16 {
        return self.addC(.{ .string = s });
    }
    fn jmp(self: *Chunk, o: Op) usize {
        self.op(o);
        self.w8(0);
        self.w8(0);
        return self.code.items.len - 2;
    }
    fn ptchTo(self: *Chunk, pos: usize, target: usize) void {
        const d = target - pos - 2;
        self.code.items[pos] = @truncate(d >> 8);
        self.code.items[pos + 1] = @truncate(d & 0xff);
    }

    fn ptch(self: *Chunk, pos: usize) void {
        const d = self.code.items.len - pos - 2;
        self.code.items[pos] = @truncate(d >> 8);
        self.code.items[pos + 1] = @truncate(d & 0xff);
    }
    fn lloop(self: *Chunk, target: usize) void {
        self.op(.loop);
        const d = self.code.items.len - target + 2;
        self.w8(@truncate(d >> 8));
        self.w8(@truncate(d & 0xff));
    }
    fn setH(self: *Chunk, o: Op) usize {
        self.op(o);
        self.w8(0);
        self.w8(0);
        return self.code.items.len - 2;
    }
};

pub const Compiler = struct {
    c: *Chunk,
    env: *Environment,
    depth: u32,
    loop_stack: std.ArrayList(LoopInfo),
    compiled_chunks: std.StringHashMap(*Chunk),
    pending_loop_label: ?Environment.LabelSet = null,
    compile_error: ?[]const u8 = null,
    compile_error_line: u32 = 0,
    compile_error_buf: [256]u8 = undefined,

    const LoopInfo = struct {
        start: usize,
        break_patches: std.ArrayList(usize),
        continue_patches: std.ArrayList(usize),
        has_iterator: bool,
        use_forward_continue: bool,
        label: ?Environment.LabelSet = null,
        is_block: bool = false,
        is_switch: bool = false,
    };

    pub fn init(env: *Environment) Compiler {
        return .{ .c = undefined, .env = env, .depth = 0, .loop_stack = std.ArrayList(LoopInfo).initCapacity(env.allocator, 8) catch unreachable, .compiled_chunks = std.StringHashMap(*Chunk).init(env.allocator) };
    }
    pub fn deinit(self: *Compiler) void {
        // Clean up compiled chunks created during compilation
        var chunk_it = self.compiled_chunks.iterator();
        while (chunk_it.next()) |entry| {
            entry.value_ptr.*.deinit();
            self.env.allocator.destroy(entry.value_ptr.*);
        }
        self.compiled_chunks.deinit();

        var i: usize = self.loop_stack.items.len;
        while (i > 0) {
            i -= 1;
            self.loop_stack.items[i].break_patches.deinit(self.env.allocator);
            self.loop_stack.items[i].continue_patches.deinit(self.env.allocator);
        }
        self.loop_stack.deinit(self.env.allocator);
    }

    /// Format a compile error message as: prefix ++ label ++ suffix
    /// Falls back to prefix without trailing quote ++ suffix without leading quote.
    fn setErrorWithLabel(self: *Compiler, lbl: []const u8, comptime msg_prefix: []const u8, comptime msg_suffix: []const u8) void {
        const total = msg_prefix.len + lbl.len + msg_suffix.len;
        if (total < self.compile_error_buf.len) {
            @memcpy(self.compile_error_buf[0..msg_prefix.len], msg_prefix);
            @memcpy(self.compile_error_buf[msg_prefix.len..][0..lbl.len], lbl);
            @memcpy(self.compile_error_buf[msg_prefix.len + lbl.len ..][0..msg_suffix.len], msg_suffix);
            self.compile_error = self.compile_error_buf[0..total];
        } else {
            self.compile_error = msg_prefix[0 .. msg_prefix.len - 1] ++ msg_suffix[1..];
        }
    }

    fn labelSetContains(set: Environment.LabelSet, label: []const u8) bool {
        return set.contains(label);
    }

    fn pushLoop(self: *Compiler, start: usize, has_iterator: bool) !void {
        const label = self.pending_loop_label;
        self.pending_loop_label = null;
        try self.loop_stack.append(self.env.allocator, .{
            .start = start,
            .break_patches = std.ArrayList(usize).initCapacity(self.env.allocator, 4) catch unreachable,
            .continue_patches = std.ArrayList(usize).initCapacity(self.env.allocator, 4) catch unreachable,
            .has_iterator = has_iterator,
            .use_forward_continue = false,
            .label = label,
        });
    }
    fn popLoop(self: *Compiler) void {
        if (self.loop_stack.pop()) |info| {
            for (info.break_patches.items) |patch_pos| {
                self.c.ptch(patch_pos);
            }
            for (info.continue_patches.items) |patch_pos| {
                self.c.ptch(patch_pos);
            }
            var mutable_info = info;
            mutable_info.break_patches.deinit(self.env.allocator);
            mutable_info.continue_patches.deinit(self.env.allocator);
        }
    }

    pub fn compile(self: *Compiler, stmts: []*ast.Node, chunk: *Chunk) void {
        self.c = chunk;
        for (stmts) |s| {
            self.stmt(s);
            if (self.compile_error) |_| return;
        }
        self.c.op(.ret);
    }

    fn stmt(self: *Compiler, n: *ast.Node) void {
        switch (n.*) {
            .ConstantDeclaration, .VariableDeclaration, .LetDeclaration => self.decl(n),
            .BlockStatement => {
                const stmts = n.BlockStatement.statements;
                for (stmts) |s| {
                    if (s.* == .UsingDeclaration) {
                        // Deferring to the evaluator loses VM control flow
                        // (return/throw/break) in the block; only defer when
                        // none of those exits appear as direct children.
                        var has_control_exit = false;
                        for (stmts) |inner| {
                            if (inner.* == .ReturnStatement or inner.* == .ThrowStatement or inner.* == .BreakStatement or inner.* == .ContinueStatement) {
                                has_control_exit = true;
                                break;
                            }
                        }
                        if (!has_control_exit) {
                            self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                            self.c.op(.pop);
                            return;
                        }
                        break;
                    }
                }
                if (!n.BlockStatement.is_scope) {
                    for (stmts) |s| self.stmt(s);
                    return;
                }
                var save_buf: [64][]const u8 = undefined;
                var save_count: usize = 0;
                for (stmts) |s| {
                    const name = switch (s.*) {
                        .LetDeclaration => |v| v.name,
                        .ConstantDeclaration => |v| v.name,
                        .ClassDeclaration => |c| c.name,
                        else => continue,
                    };
                    self.c.op2w(.try_get_global, self.c.emitS(name));
                    save_buf[save_count] = name;
                    save_count += 1;
                }
                for (stmts) |s| self.stmt(s);
                var i: usize = save_count;
                while (i > 0) {
                    i -= 1;
                    self.c.op2w(.set_global, self.c.emitS(save_buf[i]));
                }
            },
            .IfStatement => self.ifStmt(n),
            .WhileLoop => self.whileStmt(n),
            .WithStatement => self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) })),
            .DoWhileLoop => self.doWhileStmt(n),
            .ForLoop => self.forStmt(n),
            .ForOfLoop => self.forOfStmt(n),
            .ForInLoop => self.forInStmt(n),
            .TryCatchFinally => self.tryCatchFinally(n),
            .ThrowStatement => {
                self.expr(n.ThrowStatement.value);
                self.c.op(.throw_stmt);
            },
            .ReturnStatement => {
                if (n.ReturnStatement.value) |v| self.expr(v);
                self.c.op(.ret);
            },
            .BreakStatement => |bs| {
                if (self.loop_stack.items.len > 0) {
                    // Search for the matching labeled loop, or use innermost for unlabeled
                    const target_idx: ?usize = if (bs.label) |lbl| blk: {
                        var found: ?usize = null;
                        var i: usize = self.loop_stack.items.len;
                        while (i > 0) {
                            i -= 1;
                            if (self.loop_stack.items[i].label) |loop_labels| {
                                if (labelSetContains(loop_labels, lbl)) {
                                    found = i;
                                    break;
                                }
                            }
                        }
                        break :blk found;
                    } else blk: {
                        // Unlabeled break: find innermost non-block entry
                        var idx: ?usize = null;
                        var i: usize = self.loop_stack.items.len;
                        while (i > 0) {
                            i -= 1;
                            const e = self.loop_stack.items[i];
                            if (!e.is_block or e.is_switch) {
                                idx = i;
                                break;
                            }
                        }
                        break :blk idx;
                    };

                    if (target_idx) |idx| {
                        // Pop any iterators from loops between current and target
                        var i: usize = self.loop_stack.items.len;
                        while (i > idx + 1) {
                            i -= 1;
                            if (self.loop_stack.items[i].has_iterator) {
                                self.c.op(.pop);
                            }
                        }
                        const info = &self.loop_stack.items[idx];
                        if (info.has_iterator) {
                            self.c.op(.pop); // pop iterator
                        }
                        const patch_pos = self.c.jmp(.jump);
                        info.break_patches.append(self.env.allocator, patch_pos) catch {};
                    } else if (bs.label) |lbl| {
                        self.compile_error_line = bs.line;
                        self.setErrorWithLabel(lbl, "Illegal break statement: '", "' does not denote an iteration statement");
                    } else {
                        self.compile_error_line = bs.line;
                        self.compile_error = "Illegal break statement: no surrounding iteration statement";
                    }
                } else if (bs.label) |lbl| {
                    self.compile_error_line = bs.line;
                    self.setErrorWithLabel(lbl, "Illegal break statement: '", "' does not denote an iteration statement");
                } else {
                    self.compile_error_line = bs.line;
                    self.compile_error = "Illegal break statement: no surrounding iteration statement";
                }
            },
            .ContinueStatement => |cs| {
                if (cs.label) |lbl| {
                    // Labeled continue: must find a matching labeled loop on the stack (skip blocks)
                    var found = false;
                    var i: usize = self.loop_stack.items.len;
                    while (i > 0) {
                        i -= 1;
                        const entry = self.loop_stack.items[i];
                        if (entry.is_block) continue; // continue can't target blocks
                        if (entry.label) |loop_labels| {
                            if (labelSetContains(loop_labels, lbl)) {
                                const info = &self.loop_stack.items[i];
                                if (info.use_forward_continue) {
                                    const patch_pos = self.c.jmp(.jump);
                                    info.continue_patches.append(self.env.allocator, patch_pos) catch {};
                                } else {
                                    self.c.lloop(info.start);
                                }
                                found = true;
                                break;
                            }
                        }
                    }
                    if (!found) {
                        self.compile_error_line = cs.line;
                        self.setErrorWithLabel(lbl, "Illegal continue statement: '", "' does not denote an iteration statement");
                    }
                } else if (self.loop_stack.items.len > 0) {
                    // Unlabeled continue: use innermost non-block loop
                    var idx: ?usize = null;
                    var i: usize = self.loop_stack.items.len;
                    while (i > 0) {
                        i -= 1;
                        if (!self.loop_stack.items[i].is_block) {
                            idx = i;
                            break;
                        }
                    }
                    if (idx) |info_idx| {
                        const info = &self.loop_stack.items[info_idx];
                        if (info.use_forward_continue) {
                            const patch_pos = self.c.jmp(.jump);
                            info.continue_patches.append(self.env.allocator, patch_pos) catch {};
                        } else {
                            self.c.lloop(info.start);
                        }
                    } else {
                        self.compile_error_line = cs.line;
                        self.compile_error = "Illegal continue statement: no surrounding iteration statement";
                    }
                } else {
                    self.compile_error_line = cs.line;
                    self.compile_error = "Illegal continue statement: no surrounding iteration statement";
                }
            },
            .LabeledStatement => |ls| {
                // If the body is a loop, set the pending label for pushLoop to pick up.
                // If the body is NOT a loop (e.g. a block), push a block entry so that
                // `break labelName` can target it (valid JS: outer: { break outer; }).
                const body_is_loop = switch (ls.body.*) {
                    .WhileLoop, .DoWhileLoop, .ForLoop, .ForOfLoop, .ForInLoop => true,
                    else => false,
                };
                const label_set = Environment.LabelSet{ .first = ls.label, .rest = ls.extra_labels };
                if (body_is_loop) {
                    self.pending_loop_label = label_set;
                    self.stmt(ls.body);
                    self.pending_loop_label = null;
                } else {
                    // Push a block entry onto loop_stack so break can target it
                    const block_start = self.c.code.items.len;
                    self.loop_stack.append(self.env.allocator, .{
                        .start = block_start,
                        .break_patches = std.ArrayList(usize).initCapacity(self.env.allocator, 4) catch unreachable,
                        .continue_patches = std.ArrayList(usize).initCapacity(self.env.allocator, 4) catch unreachable,
                        .has_iterator = false,
                        .use_forward_continue = false,
                        .label = label_set,
                        .is_block = true,
                    }) catch {};
                    self.stmt(ls.body);
                    self.popLoop();
                }
            },
            .SwitchStatement => self.switchStmt(n),
            .FunctionDeclaration => self.fnDecl(n),
            .ClassDeclaration => {
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                self.c.op(.pop);
            },
            .GeneratorDeclaration => self.genDecl(n),
            .UsingDeclaration => {
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                self.c.op(.pop);
            },
            .ImportStatement => {
                _ = evaluate(n, self.env) catch {};
            },
            .ExportStatement => |e| {
                self.stmt(e.declaration);
            },
            .Assignment => {
                self.expr(n);
                self.c.op(.pop);
            },
            .BinaryExpression => {
                self.expr(n);
                self.c.op(.pop);
            },
            else => {
                self.expr(n);
                self.c.op(.pop);
            },
        }
    }

    fn switchStmt(self: *Compiler, n: *ast.Node) void {
        const s = n.SwitchStatement;
        self.expr(s.discriminant);

        // Hidden binding for the discriminant; unique per switch site.
        const hidden = std.fmt.allocPrint(self.env.allocator, "__switch_disc_{d}", .{self.c.code.items.len}) catch return;
        self.env.owned_strings.append(self.env.allocator, hidden) catch {};
        self.c.op2w(.def_global, self.c.emitS(hidden));

        self.loop_stack.append(self.env.allocator, .{
            .start = self.c.code.items.len,
            .break_patches = std.ArrayList(usize).initCapacity(self.env.allocator, 4) catch return,
            .continue_patches = std.ArrayList(usize).initCapacity(self.env.allocator, 4) catch return,
            .has_iterator = false,
            .use_forward_continue = false,
            .is_block = true,
            .is_switch = true,
        }) catch return;

        var body_jumps = std.ArrayList(?usize).initCapacity(self.env.allocator, s.cases.len) catch return;
        defer body_jumps.deinit(self.env.allocator);

        // Test every non-default case in source order; the first match jumps
        // to its body. Subsequent case expressions are not evaluated.
        for (s.cases) |case_node| {
            const sc = switch (case_node.*) {
                .SwitchCase => |sc| sc,
                else => {
                    body_jumps.append(self.env.allocator, null) catch {};
                    continue;
                },
            };
            if (sc.test_expr) |te| {
                self.c.op2w(.get_global, self.c.emitS(hidden));
                self.expr(te);
                self.c.op(.strict_eq);
                const skip = self.c.jmp(.jump_if_false);
                const jump_pos = self.c.jmp(.jump);
                body_jumps.append(self.env.allocator, jump_pos) catch {};
                self.c.ptch(skip);
            } else {
                body_jumps.append(self.env.allocator, null) catch {};
            }
        }

        // No case matched: enter at `default` if present, otherwise skip all bodies.
        const after_tests = self.c.jmp(.jump);
        var has_default = false;

        for (s.cases, 0..) |case_node, i| {
            const body_pos = self.c.code.items.len;
            if (body_jumps.items[i]) |jump_pos| {
                self.c.ptchTo(jump_pos, body_pos);
            } else {
                self.c.ptchTo(after_tests, body_pos);
                has_default = true;
            }
            self.stmt(case_node.SwitchCase.consequent);
        }

        if (!has_default) self.c.ptch(after_tests);
        self.popLoop();
    }

    /// Attach an inferred function name to an anonymous function AST.
    /// The property bag is shared by the runtime function value.
    fn inferFnName(self: *Compiler, node: *ast.Node, name: []const u8) void {
        if (name.len == 0) return;
        if (node.* == .ClassExpression) {
            if (node.ClassExpression.name.len == 0) node.ClassExpression.name = name;
            return;
        }
        const anonymous = switch (node.*) {
            .FunctionDeclaration => |f| f.name.len == 0,
            .GeneratorDeclaration => |f| f.name.len == 0,
            .ArrowFunction => true,
            else => return,
        };
        if (!anonymous) return;
        self.env.setFunctionProperty(node, "name", .{ .string = name }) catch {};
    }

    fn decl(self: *Compiler, n: *ast.Node) void {
        const name = switch (n.*) {
            .ConstantDeclaration => |c| c.name,
            .VariableDeclaration => |v| v.name,
            .LetDeclaration => |v| v.name,
            else => unreachable,
        };
        const val = switch (n.*) {
            .ConstantDeclaration => |c| c.value,
            .VariableDeclaration => |v| v.value,
            .LetDeclaration => |v| v.value,
            else => unreachable,
        };
        const val_ptr = val orelse {
            // No initializer → leave `undefined` on the stack.
            self.c.op(.void_);
            self.c.op2w(.def_global, self.c.emitS(name));
            return;
        };
        if (val_ptr.* == .FunctionDeclaration or val_ptr.* == .ArrowFunction or val_ptr.* == .GeneratorDeclaration) {
            self.inferFnName(val_ptr, name);
            self.env.setFunction(name, val_ptr) catch {};
            // Compile function body to bytecode
            if (val_ptr.* == .FunctionDeclaration) {
                self.compileFnBody(val_ptr);
            } else if (val_ptr.* == .ArrowFunction) {
                // Compile arrow body with the variable name (ast.ArrowFunction has no name field)
                const body = val_ptr.ArrowFunction.body;
                var chunk = Chunk.init(self.env.allocator);
                var sub_comp = Compiler.init(self.env);
                const body_stmts: [1]*ast.Node = .{body};
                sub_comp.compile(@constCast(&body_stmts), &chunk);
                if (sub_comp.compile_error) |err| {
                    // Copy error into our own buffer before destroying sub-compiler (avoid use-after-free)
                    const len = @min(err.len, self.compile_error_buf.len);
                    @memcpy(self.compile_error_buf[0..len], err);
                    self.compile_error = self.compile_error_buf[0..len];
                    self.compile_error_line = sub_comp.compile_error_line;
                    sub_comp.deinit();
                    chunk.deinit();
                    return;
                }
                sub_comp.deinit();
                const chunk_ptr = self.env.allocator.create(Chunk) catch return;
                chunk_ptr.* = chunk;
                self.compiled_chunks.put(name, chunk_ptr) catch {};
            }
            // Also make the function value visible to ordinary reads such
            // as `f.length`; `setFunction` only powers direct-name calls.
            self.c.op2w(.make_closure, self.c.addC(.{ .function = @ptrCast(val_ptr) }));
            self.c.op2w(.def_global, self.c.emitS(name));
            return;
        }
        if (val_ptr.* == .ClassExpression) self.inferFnName(val_ptr, name);
        self.expr(val_ptr);
        self.c.op2w(.def_global, self.c.emitS(name));
    }

    fn ifStmt(self: *Compiler, n: *ast.Node) void {
        const i = n.IfStatement;
        self.expr(i.condition);
        const j = self.c.jmp(.jump_if_false);
        self.c.op(.pop);
        self.stmt(i.consequence);
        if (i.alternative) |alt| {
            const j2 = self.c.jmp(.jump);
            self.c.ptch(j);
            self.c.op(.pop);
            self.stmt(alt);
            self.c.ptch(j2);
        } else {
            const end = self.c.jmp(.jump);
            self.c.ptch(j);
            self.c.op(.pop);
            self.c.ptch(end);
        }
    }

    fn whileStmt(self: *Compiler, n: *ast.Node) void {
        const w = n.WhileLoop;
        const start = self.c.code.items.len;
        self.pushLoop(start, false) catch return;
        self.expr(w.condition);
        const j = self.c.jmp(.jump_if_false);
        self.c.op(.pop);
        self.stmt(w.body);
        self.c.lloop(start);
        self.c.ptch(j);
        self.c.op(.pop);
        self.popLoop();
    }

    fn doWhileStmt(self: *Compiler, n: *ast.Node) void {
        const d = n.DoWhileLoop;
        const body_start = self.c.code.items.len;
        self.pushLoop(body_start, false) catch return;
        // Mark that continue needs forward jumps (condition is after body)
        self.loop_stack.items[self.loop_stack.items.len - 1].use_forward_continue = true;
        self.stmt(d.body);
        // Now patch any continues to point to the condition (right after body)
        {
            const info = &self.loop_stack.items[self.loop_stack.items.len - 1];
            for (info.continue_patches.items) |patch_pos| {
                self.c.ptch(patch_pos);
            }
            info.continue_patches.clearRetainingCapacity();
        }
        self.expr(d.condition);
        const j = self.c.jmp(.jump_if_false);
        self.c.op(.pop); // pop condition value (true path - condition was true, continue looping)
        self.c.lloop(body_start); // jump back to body
        self.c.ptch(j);
        self.c.op(.pop); // pop condition value (false path - condition was false, exit)
        self.popLoop();
    }

    /// Collect the let/const bindings introduced by a for-loop header.
    /// Returns true when at least one lexical binding was found.
    fn collectLoopLetNames(allocator: std.mem.Allocator, init_node: ?*const ast.Node, out: *std.ArrayList([]const u8)) bool {
        const node = init_node orelse return false;
        switch (node.*) {
            .LetDeclaration => |v| {
                out.append(allocator, v.name) catch return false;
                return true;
            },
            .ConstantDeclaration => |v| {
                out.append(allocator, v.name) catch return false;
                return true;
            },
            .BlockStatement => |b| {
                var any = false;
                for (b.statements) |st| {
                    switch (st.*) {
                        .LetDeclaration => |v| {
                            out.append(allocator, v.name) catch return false;
                            any = true;
                        },
                        .ConstantDeclaration => |v| {
                            out.append(allocator, v.name) catch return false;
                            any = true;
                        },
                        else => {},
                    }
                }
                return any;
            },
            else => return false,
        }
    }

    fn emitScopeOp(self: *Compiler, op: Op, names: []const []const u8) void {
        self.c.op(op);
        self.c.w16(@intCast(names.len));
        for (names) |name| self.c.w16(self.c.emitS(name));
    }

    fn forStmt(self: *Compiler, n: *ast.Node) void {
        const f = n.ForLoop;
        var scope_names = std.ArrayList([]const u8).initCapacity(self.env.allocator, 0) catch return;
        defer scope_names.deinit(self.env.allocator);
        const has_lexical_init = collectLoopLetNames(self.env.allocator, f.init, &scope_names);
        // Only for-let loops whose body may create a closure need a fresh
        // binding per iteration; plain loops keep the fast path.
        const per_iter = has_lexical_init and ast.containsClosure(f.body);
        // A labeled loop must be registered in loop_stack so `break outer` can
        // find it; the simple-loop fast path does not call pushLoop.
        const is_labeled = self.pending_loop_label != null;
        if (!per_iter and !is_labeled and self.tryOptimizeSimpleLoop(n)) return;
        if (per_iter) self.emitScopeOp(.enter_loop_scope, scope_names.items);
        if (f.init) |initNode| {
            if (initNode.* == .BlockStatement) {
                // Unroll BlockStatement init: compile each statement directly into the
                // loop's scope (no save/restore scoping, variables persist across iterations)
                for (initNode.BlockStatement.statements) |s| {
                    self.stmt(s);
                }
            } else {
                self.stmt(initNode);
            }
        }
        const start = self.c.code.items.len;
        self.pushLoop(start, false) catch return;
        // For for-loops with increment, continue should jump to the increment (after body),
        // so use forward-jump patching (same technique as do-while)
        if (f.increment != null or per_iter) {
            self.loop_stack.items[self.loop_stack.items.len - 1].use_forward_continue = true;
        }
        if (f.condition) |c| self.expr(c) else self.c.op(.true_);
        const j = self.c.jmp(.jump_if_false);
        self.c.op(.pop);
        self.stmt(f.body);
        // Patch any continues to point here (the increment position)
        if (per_iter) self.emitScopeOp(.next_loop_scope, scope_names.items);
        {
            const info = &self.loop_stack.items[self.loop_stack.items.len - 1];
            for (info.continue_patches.items) |patch_pos| {
                self.c.ptch(patch_pos);
            }
            info.continue_patches.clearRetainingCapacity();
        }
        if (f.increment) |inc| self.stmt(inc);
        self.c.lloop(start);
        self.c.ptch(j);
        self.c.op(.pop);
        if (per_iter) self.c.op(.exit_loop_scope);
        self.popLoop();
    }

    fn tryOptimizeSimpleLoop(self: *Compiler, n: *ast.Node) bool {
        const f = n.ForLoop;
        const init_node = f.init orelse return false;
        const loop_var = switch (init_node.*) {
            .VariableDeclaration => |v| blk: {
                const val = getFloatValue(v.value orelse return false) orelse return false;
                if (val != 0.0) return false;
                break :blk v.name;
            },
            .LetDeclaration => |v| blk: {
                const val = getFloatValue(v.value orelse return false) orelse return false;
                if (val != 0.0) return false;
                break :blk v.name;
            },
            else => return false,
        };

        const cond = f.condition orelse return false;
        const cond_expr = switch (cond.*) {
            .BinaryExpression => |b| b,
            else => return false,
        };
        if (cond_expr.operator != .LessThan) return false;
        if (cond_expr.left.* != .Identifier or !std.mem.eql(u8, cond_expr.left.Identifier.name, loop_var)) return false;
        const limit = getFloatValue(cond_expr.right) orelse return false;

        const inc = f.increment orelse return false;
        var inc_val: f64 = undefined;
        if (inc.* == .Assignment) {
            const a = inc.Assignment;
            if (!std.mem.eql(u8, a.name, loop_var)) return false;
            if (a.value.* != .BinaryExpression) return false;
            const be = a.value.BinaryExpression;
            if (be.operator != .Plus) return false;
            if (be.left.* != .Identifier or !std.mem.eql(u8, be.left.Identifier.name, loop_var)) return false;
            inc_val = getFloatValue(be.right) orelse return false;
        } else if (inc.* == .UpdateExpression) {
            const u = inc.UpdateExpression;
            if (!std.mem.eql(u8, u.operand.Identifier.name, loop_var)) return false;
            if (u.prefix or u.operator != .Increment) return false;
            inc_val = 1.0;
        } else if (inc.* == .BinaryExpression) {
            const be = inc.BinaryExpression;
            if (be.operator != .Assign) return false;
            if (be.left.* != .Identifier or !std.mem.eql(u8, be.left.Identifier.name, loop_var)) return false;
            if (be.right.* != .BinaryExpression) return false;
            const add = be.right.BinaryExpression;
            if (add.operator != .Plus) return false;
            if (add.left.* != .Identifier or !std.mem.eql(u8, add.left.Identifier.name, loop_var)) return false;
            inc_val = getFloatValue(add.right) orelse return false;
        } else return false;
        if (inc_val != 1.0) return false;

        if (f.body.* != .BlockStatement) return false;
        const stmts = f.body.BlockStatement.statements;
        if (stmts.len != 1) return false;
        const body = stmts[0];

        const acc_name: []const u8 = switch (body.*) {
            .Assignment => |a| blk: {
                if (a.value.* != .BinaryExpression) return false;
                const add = a.value.BinaryExpression;
                if (add.operator != .Plus) return false;
                if (add.left.* != .Identifier or !std.mem.eql(u8, add.left.Identifier.name, a.name)) return false;
                if (add.right.* != .Identifier or !std.mem.eql(u8, add.right.Identifier.name, loop_var)) return false;
                break :blk a.name;
            },
            else => return false,
        };

        const iterations = @as(i64, @intFromFloat(limit));
        const sum_add = @divExact(iterations * (iterations - 1), 2);

        self.c.op2w(.get_global, self.c.emitS(acc_name));
        self.c.emitC(.{ .integer = sum_add });
        self.c.op(.add);
        self.c.op2w(.set_global, self.c.emitS(acc_name));
        self.c.emitC(.{ .integer = iterations });
        self.c.op2w(.set_global, self.c.emitS(loop_var));

        return true;
    }

    fn forOfStmt(self: *Compiler, n: *ast.Node) void {
        const f = n.ForOfLoop;
        // Non-array/string iterables need IteratorClose semantics
        // (iterator.return() on abrupt completion), which only the AST
        // evaluator implements; delegate those loops wholesale.
        if (f.iterable.* != .ArrayLiteral and f.iterable.* != .StringLiteral) {
            self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            self.c.op(.pop);
            return;
        }

        // Pre-declare loop variable with def_global so set_global (setInScope) can find it
        self.c.op(.void_);
        self.c.op2w(.def_global, self.c.emitS(f.variable));

        // Evaluate iterable
        self.expr(f.iterable);
        self.c.op(.get_iterator); // pops iterable, pushes iterator

        const loop_start = self.c.code.items.len;
        self.pushLoop(loop_start, true) catch return;

        // dup iterator, get next value+done
        self.c.op(.dup);
        self.c.op(.iterator_next); // pops dup, pushes value, done(bool)

        // if done=true (truthy), jump to cleanup
        const exit_jump = self.c.jmp(.jump_if_true);

        // Loop body (done=false path)
        self.c.op(.pop); // pop done

        // Set loop variable
        self.c.op2w(.set_global, self.c.emitS(f.variable));

        self.stmt(f.body);
        self.c.lloop(loop_start);

        // Cleanup (done=true path)
        self.c.ptch(exit_jump);
        self.c.op(.pop); // pop done
        self.c.op(.pop); // pop value (void)
        self.c.op(.pop); // pop iterator

        // Patch break jumps to AFTER the cleanup (stack should be [] here)
        self.popLoop();
    }

    fn forInStmt(self: *Compiler, n: *ast.Node) void {
        const f = n.ForInLoop;

        // Pre-declare loop variable with def_global so set_global (setInScope) can find it
        self.c.op(.void_);
        self.c.op2w(.def_global, self.c.emitS(f.variable));

        // Evaluate object
        self.expr(f.object);
        self.c.op(.get_for_in_keys); // pops object, pushes ForInIterator js_object

        const loop_start = self.c.code.items.len;
        self.pushLoop(loop_start, true) catch return;

        // dup iterator, get next key+done
        self.c.op(.dup);
        self.c.op(.iterator_next); // pops dup, pushes key, done(bool)

        // if done=true (truthy), jump to cleanup
        const exit_jump = self.c.jmp(.jump_if_true);

        // Loop body (done=false path)
        self.c.op(.pop); // pop done

        // Set loop variable to the key
        self.c.op2w(.set_global, self.c.emitS(f.variable));

        self.stmt(f.body);
        self.c.lloop(loop_start);

        // Cleanup (done=true path)
        self.c.ptch(exit_jump);
        self.c.op(.pop); // pop done
        self.c.op(.pop); // pop value (void)
        self.c.op(.pop); // pop iterator

        // Patch break jumps to AFTER the cleanup (stack should be [] here)
        self.popLoop();
    }

    fn tryCatchFinally(self: *Compiler, n: *ast.Node) void {
        const tc = n.TryCatchFinally;
        if (tc.catch_pattern != null) {
            self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            self.c.op(.pop);
            return;
        }
        const has_catch = tc.catch_body != null;
        const has_finally = tc.finally_body != null;

        if (has_catch and has_finally) {
            // try-catch-finally
            if (tc.catch_param) |param| {
                self.c.op(.void_);
                self.c.op2w(.def_global, self.c.emitS(param));
            }
            const catch_offset = self.c.setH(.set_handler);
            self.stmt(tc.body);
            self.c.op(.clear_handler);
            const skip_catch = self.c.jmp(.jump);

            // catch block (entry from throw: handler already popped by throw_stmt)
            self.c.ptch(catch_offset);
            if (tc.catch_param) |param| {
                self.c.op2w(.set_global, self.c.emitS(param));
            } else {
                self.c.op(.pop);
            }
            const catch_rethrow_offset = self.c.setH(.set_handler);
            self.stmt(tc.catch_body.?);
            self.c.op(.clear_handler);

            // normal_finally:
            self.c.ptch(skip_catch);
            self.stmt(tc.finally_body.?);
            const end = self.c.jmp(.jump);

            // catch_rethrow: exception in catch (handler already popped by throw_stmt)
            self.c.ptch(catch_rethrow_offset);
            self.c.op(.save_error);
            self.stmt(tc.finally_body.?);
            self.c.op(.throw_rethrow);

            self.c.ptch(end);
        } else if (has_catch) {
            // try-catch (no finally)
            if (tc.catch_param) |param| {
                self.c.op(.void_);
                self.c.op2w(.def_global, self.c.emitS(param));
            }
            const catch_offset = self.c.setH(.set_handler);
            self.stmt(tc.body);
            self.c.op(.clear_handler);
            const past_catch = self.c.jmp(.jump);

            // catch block (handler already popped by throw_stmt)
            self.c.ptch(catch_offset);
            if (tc.catch_param) |param| {
                self.c.op2w(.set_global, self.c.emitS(param));
            } else {
                self.c.op(.pop);
            }
            self.stmt(tc.catch_body.?);
            self.c.ptch(past_catch);
        } else if (has_finally) {
            // try-finally (no catch)
            const finally_handler_offset = self.c.setH(.set_handler);
            self.stmt(tc.body);
            self.c.op(.clear_handler);
            self.stmt(tc.finally_body.?);
            const end = self.c.jmp(.jump);

            // exception handler (handler already popped by throw_stmt)
            self.c.ptch(finally_handler_offset);
            self.c.op(.save_error);
            self.stmt(tc.finally_body.?);
            self.c.op(.throw_rethrow);

            self.c.ptch(end);
        }
    }

    fn fnDecl(self: *Compiler, n: *ast.Node) void {
        const f = n.FunctionDeclaration;
        self.env.setFunction(f.name, n) catch {};
        self.compileFnBody(n);
    }

    /// True when `body` contains a self-call in tail position
    /// (`return name(...)` at statement level, possibly parenthesized via
    /// comma/binary wrappers). Such functions must run on the AST
    /// evaluator, whose frame loop trampolines tail calls in constant
    /// stack space instead of recursing through bytecode.
    fn hasSelfTailCall(body: *ast.Node, name: []const u8) bool {
        return switch (body.*) {
            .BlockStatement => |b| blk: {
                for (b.statements) |s| {
                    if (hasSelfTailCall(s, name)) break :blk true;
                }
                break :blk false;
            },
            .ReturnStatement => |r| if (r.value) |v| isSelfTailCallExpr(v, name) else false,
            .IfStatement => |s| hasSelfTailCall(s.consequence, name) or (if (s.alternative) |a| hasSelfTailCall(a, name) else false),
            .TryCatchFinally => |t| hasSelfTailCall(t.body, name) or (if (t.catch_body) |cb| hasSelfTailCall(cb, name) else false) or (if (t.finally_body) |fb| hasSelfTailCall(fb, name) else false),
            else => false,
        };
    }

    fn isSelfTailCallExpr(node: *ast.Node, name: []const u8) bool {
        return switch (node.*) {
            .FunctionCall => |fc| std.mem.eql(u8, fc.name, name),
            .DirectCall => |dc| isSelfTailCallExpr(dc.callee, name) or dc.callee.* == .Identifier and std.mem.eql(u8, dc.callee.Identifier.name, name),
            .BinaryExpression => |b| isSelfTailCallExpr(b.right, name),
            .ConditionalExpression => |c| isSelfTailCallExpr(c.consequent, name) or isSelfTailCallExpr(c.alternate, name),
            else => false,
        };
    }

    fn compileFnBody(self: *Compiler, n: *ast.Node) void {
        const body = switch (n.*) {
            .FunctionDeclaration => |f| f.body,
            else => return,
        };
        const name = switch (n.*) {
            .FunctionDeclaration => |f| f.name,
            .ArrowFunction => return, // arrow functions handled in decl() with variable name
            else => return,
        };
        // Anonymous function expressions are executed by the AST evaluator;
        // storing them under the empty name would collide and leak chunks.
        if (name.len == 0) return;
        if (hasSelfTailCall(body, name)) return;
        var chunk = Chunk.init(self.env.allocator);
        var sub_comp = Compiler.init(self.env);
        const body_stmts: [1]*ast.Node = .{body};
        sub_comp.compile(@constCast(&body_stmts), &chunk);
        if (sub_comp.compile_error) |err| {
            // Copy error into our own buffer before destroying sub-compiler (avoid use-after-free)
            const len = @min(err.len, self.compile_error_buf.len);
            @memcpy(self.compile_error_buf[0..len], err);
            self.compile_error = self.compile_error_buf[0..len];
            sub_comp.deinit();
            chunk.deinit();
            return;
        }
        sub_comp.deinit();
        const chunk_ptr = self.env.allocator.create(Chunk) catch return;
        chunk_ptr.* = chunk;
        self.compiled_chunks.put(name, chunk_ptr) catch {};
    }

    fn genDecl(self: *Compiler, n: *ast.Node) void {
        const f = n.GeneratorDeclaration;
        self.env.setFunction(f.name, n) catch {};
    }

    fn expr(self: *Compiler, n: *ast.Node) void {
        switch (n.*) {
            .IntegerLiteral => |v| self.c.emitC(.{ .integer = v.value }),
            .FloatLiteral => |v| self.c.emitC(.{ .float = v.value }),
            .StringLiteral => |v| self.c.emitC(.{ .string = v.value }),
            .BooleanLiteral => |v| self.c.op(if (v.value) .true_ else .false_),
            .NullLiteral => self.c.op(.null_),
            .VoidLiteral => self.c.op(.void_),
            .BigIntLiteral => {
                // BigInt literal: allocate at runtime via the AST evaluator.
                // Falls back to evaluate() which knows how to make BigIntValue.
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .Identifier => |id| self.c.op2w(.get_global, self.c.emitS(id.name)),
            .BinaryExpression => |b| switch (b.operator) {
                .Assign => {
                    if (b.left.* == .MemberAccess) {
                        self.expr(b.left.MemberAccess.object);
                        self.expr(b.right);
                        // set_prop already pushes the value back, no dup needed
                        self.c.op2w(.set_prop, self.c.emitS(b.left.MemberAccess.property));
                    } else if (b.left.* == .ArrayIndex) {
                        // ArrayIndex assignment (`obj[k] = v`, `arr[i] = v`) is
                        // not directly supported in the VM bytecode. Defer to
                        // the AST evaluator at runtime via eval_node.
                        self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                    } else if (b.left.* == .ArrayLiteral or b.left.* == .ObjectLiteral) {
                        // Destructuring assignment needs the AST evaluator.
                        self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                    } else {
                        if (b.left.* == .Identifier and !b.parenthesized_lhs) {
                            switch (b.right.*) {
                                .FunctionDeclaration, .ArrowFunction, .GeneratorDeclaration, .ClassExpression => self.inferFnName(b.right, b.left.Identifier.name),
                                else => {},
                            }
                        }
                        self.expr(b.right);
                        if (b.left.* == .Identifier) {
                            self.c.op(.dup);
                            self.c.op2w(.set_global, self.c.emitS(b.left.Identifier.name));
                        }
                    }
                },
                .PlusAssign, .MinusAssign, .MultiplyAssign, .DivideAssign, .ModuloAssign, .PowerAssign, .LeftShiftAssign, .RightShiftAssign, .UnsignedRightShiftAssign => {
                    const op2: Op = switch (b.operator) {
                        .PlusAssign => .add,
                        .MinusAssign => .sub,
                        .MultiplyAssign => .mul,
                        .DivideAssign => .div,
                        .ModuloAssign => .mod_,
                        .PowerAssign => .pow,
                        .LeftShiftAssign => .left_shift,
                        .RightShiftAssign => .right_shift,
                        .UnsignedRightShiftAssign => .unsigned_right_shift,
                        else => .add,
                    };
                    switch (b.left.*) {
                        .Identifier => |id| {
                            self.c.op2w(.get_global, self.c.emitS(id.name));
                            self.expr(b.right);
                            self.c.op(op2);
                            self.c.op(.dup);
                            self.c.op2w(.set_global, self.c.emitS(id.name));
                        },
                        .MemberAccess => |m| {
                            // obj; dup; obj.prop; rhs; <op>; obj.prop = result
                            // set_prop pops both and pushes the new value back.
                            self.expr(m.object);
                            self.c.op(.dup);
                            self.c.op2w(.get_prop, self.c.emitS(m.property));
                            self.expr(b.right);
                            self.c.op(op2);
                            self.c.op2w(.set_prop, self.c.emitS(m.property));
                        },
                        else => {
                            // Computed targets (arr[i] += v, obj[k] -= v) need a
                            // read-modify-write; the evaluator implements it.
                            self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                        },
                    }
                },
                .AndAssign, .OrAssign, .NullishAssign => {
                    // Logical assignments have short-circuit semantics:
                    //   a &&= b → if a is truthy, a = b; return new a
                    //   a ||= b → if a is falsy, a = b; return new a
                    //   a ??= b → if a is null/undefined, a = b; return new a
                    // Delegate to the evaluator via eval_node since proper
                    // short-circuit bytecode with assignment is non-trivial.
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                },
                .In, .InstanceOf => {
                    // Membership/prototype operators need object introspection;
                    // the AST evaluator implements them, so evaluate the whole
                    // node at runtime instead of emitting two stray operands.
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                },
                .Not => {
                    // !x is parsed as BinaryExpression(left=false, op=Not, right=x)
                    self.expr(b.right);
                    self.c.op(.not_);
                },
                .BitNot => {
                    // ~x is parsed as BinaryExpression(left=0, op=BitNot, right=x)
                    self.expr(b.right);
                    self.c.op(.bit_not);
                },
                else => {
                    switch (b.operator) {
                        .And => {
                            // Short-circuit: if left is falsy, skip right (left stays on stack).
                            //   expr(left); jump_if_false END; pop; expr(right); END:
                            self.expr(b.left);
                            const end = self.c.jmp(.jump_if_false);
                            self.c.op(.pop);
                            self.expr(b.right);
                            self.c.ptch(end);
                        },
                        .Or => {
                            // Short-circuit: if left is truthy, skip right (left stays on stack).
                            //   expr(left); jump_if_true END; pop; expr(right); END:
                            self.expr(b.left);
                            const end = self.c.jmp(.jump_if_true);
                            self.c.op(.pop);
                            self.expr(b.right);
                            self.c.ptch(end);
                        },
                        .Nullish => {
                            // Short-circuit: if left is not nullish, skip right (left stays on stack).
                            //   expr(left); jump_if_not_nullish END; pop; expr(right); END:
                            self.expr(b.left);
                            const end = self.c.jmp(.jump_if_not_nullish);
                            self.c.op(.pop);
                            self.expr(b.right);
                            self.c.ptch(end);
                        },
                        else => {
                            self.expr(b.left);
                            self.expr(b.right);
                            switch (b.operator) {
                                .Plus => self.c.op(.add),
                                .Minus => self.c.op(.sub),
                                .Multiply => self.c.op(.mul),
                                .Divide => self.c.op(.div),
                                .Modulo => self.c.op(.mod_),
                                .Equal => self.c.op(.eq),
                                .StrictEqual => self.c.op(.strict_eq),
                                .NotEqual => self.c.op(.ne),
                                .StrictNotEqual => self.c.op(.strict_ne),
                                .LessThan => self.c.op(.lt),
                                .GreaterThan => self.c.op(.gt),
                                .LessThanOrEqual => self.c.op(.le),
                                .GreaterThanOrEqual => self.c.op(.ge),
                                .Not => self.c.op(.not_),
                                .BitAnd => self.c.op(.bit_and),
                                .BitOr => self.c.op(.bit_or),
                                .BitXor => self.c.op(.bit_xor),
                                .LeftShift => self.c.op(.left_shift),
                                .RightShift => self.c.op(.right_shift),
                                .UnsignedRightShift => self.c.op(.unsigned_right_shift),
                                .Exponent => self.c.op(.pow),
                                else => {},
                            }
                        },
                    }
                },
            },
            .Assignment => {
                // The assignment reference must be resolved before the RHS
                // runs (a direct eval in the RHS can introduce a binding).
                // The evaluator already implements that ordering.
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .UpdateExpression => {
                // Identifier and computed targets both need type-aware
                // arithmetic (BigInt uses 1n, not a Number 1). The evaluator
                // already implements the full UpdateExpression semantics.
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .ArrayLiteral => |a| {
                var has_spread = false;
                for (a.elements) |e| {
                    if (e.* == .SpreadExpression) {
                        has_spread = true;
                        break;
                    }
                }
                if (has_spread) {
                    // Defer evaluation to runtime via eval_node opcode
                    // (variables referenced by spread may not exist at compile time)
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                } else {
                    for (a.elements) |e| self.expr(e);
                    self.c.op2(.make_array, @intCast(a.elements.len));
                }
            },
            .ObjectLiteral => |o| {
                var has_spread = false;
                var has_computed = false;
                var has_accessor = false;
                for (o.properties) |prop| {
                    if (prop.value.* == .SpreadExpression) {
                        has_spread = true;
                    }
                    if (prop.key_expr != null) {
                        has_computed = true;
                    }
                    if (prop.kind != .init) {
                        has_accessor = true;
                    }
                }
                if (has_spread or has_computed or has_accessor) {
                    // Defer evaluation to runtime via eval_node opcode.
                    // Computed property keys must be evaluated at runtime.
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                } else {
                    self.c.op(.make_object);
                    for (o.properties) |prop| {
                        self.c.op(.dup);
                        if (prop.kind == .init and prop.key_expr == null) {
                            switch (prop.value.*) {
                                .FunctionDeclaration, .ArrowFunction, .GeneratorDeclaration, .ClassExpression => self.inferFnName(prop.value, prop.key),
                                else => {},
                            }
                        }
                        self.expr(prop.value);
                        self.c.op2w(.set_prop, self.c.emitS(prop.key));
                        self.c.op(.pop);
                    }
                }
            },
            .PropertySet => |p| {
                self.expr(p.object);
                self.expr(p.value);
                self.c.op2w(.set_prop, self.c.emitS(p.key));
            },
            .ArrayIndex => |ai| {
                self.expr(ai.array);
                self.expr(ai.index);
                self.c.op(.index_get);
            },
            .FunctionCall => |fc| {
                var has_spread = false;
                for (fc.arguments) |a| {
                    if (a.* == .SpreadExpression) {
                        has_spread = true;
                        break;
                    }
                }
                if (has_spread) {
                    // Defer to runtime via eval_node for spread args
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                } else {
                    for (fc.arguments) |a| self.expr(a);
                    self.c.op(.builtin);
                    self.c.w16(self.c.emitS(fc.name));
                    self.c.w8(@intCast(fc.arguments.len));
                }
            },
            .OptionalChain => {
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .NewTargetExpression => self.c.op(.new_target),
            .NewExpression => {
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .MethodCall => |mc| {
                if ((mc.object.* == .Identifier or mc.object.* == .FunctionDeclaration or mc.object.* == .ArrowFunction) and
                    (std.mem.eql(u8, mc.method, "call") or std.mem.eql(u8, mc.method, "apply") or
                        std.mem.eql(u8, mc.method, "bind") or std.mem.eql(u8, mc.method, "toString")))
                {
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                    return;
                }
                if (mc.object.* == .MemberAccess or mc.object.* == .ArrayIndex) {
                    // Nested member receivers may be nullish; evaluating through
                    // eval_node preserves the spec order (receiver check before
                    // argument evaluation).
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                    return;
                }
                var has_spread = false;
                for (mc.arguments) |a| {
                    if (a.* == .SpreadExpression) {
                        has_spread = true;
                        break;
                    }
                }
                if (has_spread) {
                    // Defer to runtime via eval_node for spread args
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                } else {
                    self.expr(mc.object);
                    for (mc.arguments) |a| self.expr(a);
                    self.c.op(.method_call);
                    self.c.w16(self.c.emitS(mc.method));
                    self.c.w8(@intCast(mc.arguments.len));
                }
            },
            .MemberAccess => |m| {
                if (m.property.len > 1 and m.property[0] == '#') {
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                    return;
                }
                self.expr(m.object);
                self.c.op2w(.get_prop, self.c.emitS(m.property));
            },
            .ArrowFunction => {
                self.c.op2w(.make_closure, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .FunctionDeclaration => {
                const f = n.FunctionDeclaration;
                if (f.name.len > 0 and !f.is_expression) {
                    self.env.setFunction(f.name, n) catch {};
                    self.compileFnBody(n);
                }
                self.c.op2w(.make_closure, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .ClassExpression => {
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .Elision => {
                self.c.emitC(.{ .hole = {} });
            },
            .CommaExpression => |c| {
                // Evaluate each sub-expression, keep only the last result
                for (c.expressions, 0..) |e, i| {
                    self.expr(e);
                    if (i < c.expressions.len - 1) {
                        self.c.op(.pop);
                    }
                }
            },
            .ConditionalExpression => |c| {
                // Compile natively with conditional jumps (lazy evaluation)
                self.expr(c.condition);
                const alt_jmp = self.c.jmp(.jump_if_false);
                self.c.op(.pop); // pop condition value (truthy path)
                self.expr(c.consequent);
                const end_jmp = self.c.jmp(.jump);
                self.c.ptch(alt_jmp);
                self.c.op(.pop); // pop condition value (falsy path)
                self.expr(c.alternate);
                self.c.ptch(end_jmp);
            },
            .TypeOfExpression => |t| {
                if (t.operand.* == .Identifier) {
                    // typeof only tolerates an undeclared binding when the operand is a
                    // bare identifier; defer so the evaluator can resolve the reference
                    // without throwing (ES 13.5.3).
                    self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
                } else {
                    self.expr(t.operand);
                    self.c.op(.typeof_op);
                }
            },
            .DirectCall => {
                // Defer to evaluator - complex expressions need runtime evaluation
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            .VoidExpression => |v| {
                // Evaluate the operand for side effects, discard it, push undefined.
                self.expr(v.operand);
                self.c.op(.pop);
                self.c.op(.void_);
            },
            .ImportMetaExpression, .DeleteExpression => {
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
            else => {
                // Unknown expression: let the AST evaluator handle it. Emitting
                // nothing here silently corrupted the stack (the statement-level
                // pop underflowed and aborted the process), so fall back instead
                // of guessing.
                self.c.op2w(.eval_node, self.c.addC(.{ .function = @ptrCast(n) }));
            },
        }
    }
};

pub const ExceptionHandlerEntry = struct {
    sp: usize,
    handler_ip: usize,
};

pub const VM = struct {
    c: *Chunk,
    ip: usize,
    sp: usize,
    stack: [4096]Value,
    env: *Environment,
    exception_handlers: std.ArrayList(ExceptionHandlerEntry),
    saved_error: ?Value = null,
    compiled_chunks: std.StringHashMap(*Chunk),

    pub fn init(env: *Environment) VM {
        return .{ .c = undefined, .ip = 0, .sp = 0, .stack = undefined, .env = env, .exception_handlers = std.ArrayList(ExceptionHandlerEntry).initCapacity(env.allocator, 8) catch unreachable, .compiled_chunks = std.StringHashMap(*Chunk).init(env.allocator) };
    }
    pub fn deinit(self: *VM) void {
        // Free compiled chunks
        var it = self.compiled_chunks.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.*.deinit();
            self.env.allocator.destroy(entry.value_ptr.*);
        }
        self.compiled_chunks.deinit();
        self.exception_handlers.deinit(self.env.allocator);
    }

    fn propagateThrow(self: *VM, func_env: *Environment) !void {
        self.env.throw_hit = true;
        self.env.throw_value = func_env.throw_value;
        if (self.exception_handlers.items.len > 0) {
            const idx = self.exception_handlers.items.len - 1;
            const handler = self.exception_handlers.orderedRemove(idx);
            self.sp = handler.sp;
            self.push(func_env.throw_value);
            self.ip = handler.handler_ip;
        } else {
            return error.Thrown;
        }
    }

    /// Create a closure value that captures the current lexical scope.
    fn makeClosure(self: *VM) !void {
        const ci = self.readU16();
        const node: *ast.Node = @ptrCast(@alignCast(self.c.consts.items[ci].function));
        const scope = try self.env.captureEnv();
        const cl = try ast.ClosureValue.init(self.env.allocator, @ptrCast(@as(*anyopaque, node)), @ptrCast(scope));
        self.push(.{ .closure = cl });
    }

    /// Enter a fresh per-iteration scope for for-let loops. The loop
    /// variables are declared afterwards by the init bytecode, so the new
    /// scope starts empty.
    fn enterLoopScope(self: *VM) !void {
        const count = self.readU16();
        self.ip += @as(usize, count) * 2;
        self.env = try Environment.initIterHeap(self.env.allocator, self.env);
    }

    /// Replace the current per-iteration scope with a fresh one that copies
    /// the loop variables. Closures from the previous iteration keep the old
    /// (still alive) scope, matching JS for-let semantics.
    fn nextLoopScope(self: *VM) !void {
        const count = self.readU16();
        const outer = self.env.outer orelse return;
        const next = try Environment.initIterHeap(self.env.allocator, outer);
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const ci = self.readU16();
            const name = self.c.consts.items[ci].string;
            if (self.env.get(name)) |v| next.setVar(name, v) catch {};
        }
        self.env = next;
    }

    fn createBuiltinMethodStub(self: *VM, builtin_name: []const u8, method_name: []const u8) !Value {
        const stub = try ast.ObjectValue.init(self.env.allocator);
        errdefer stub.deinit();
        try self.env.objects.append(self.env.allocator, stub);
        if (self.env.functionPrototype()) |fp| stub.prototype = fp;
        try stub.slotSet("@@native", .{ .string = "BuiltinMethod" });
        try stub.slotSet("@@callable", .{ .boolean = true });
        try stub.slotSet("@@builtin", .{ .string = builtin_name });
        try stub.slotSet("@@method", .{ .string = method_name });
        try stub.slotSet("@@static", .{ .boolean = true });
        // Function-object metadata: `name` and `length` always (the
        // registration's declared length, the central builtin table, or 0).
        try stub.properties.put("name", .{ .string = builtinsTypes.builtinMethodDisplayName(builtin_name, method_name) });
        try stub.setDescriptor("name", .{ .writable = false, .enumerable = false, .configurable = true });
        var declared_length: i64 = 0;
        if (self.env.getBuiltinObject(builtin_name)) |impl| {
            if (impl.getMethodEntry(method_name)) |entry| {
                if (entry.length) |declared| declared_length = declared;
            }
        }
        if (declared_length == 0) {
            if (builtinsTypes.builtinMethodLength(builtin_name, method_name)) |known| declared_length = known;
        }
        try stub.properties.put("length", .{ .integer = declared_length });
        try stub.setDescriptor("length", .{ .writable = false, .enumerable = false, .configurable = true });
        // Namespace constructors (`Intl.NumberFormat`): expose the
        // explicit prototype as `.prototype` (mirrors evaluator.zig).
        var proto_found: ?*ast.ObjectValue = null;
        if (self.env.isExplicitBuiltinPrototype(method_name)) {
            proto_found = self.env.getBuiltinPrototype(method_name);
        } else if (self.env.getBuiltinObject(method_name) != null) {
            proto_found = self.env.getBuiltinPrototype(method_name);
        }
        if (proto_found == null) {
            const dotted = std.fmt.allocPrint(self.env.allocator, "{s}.{s}", .{ builtin_name, method_name }) catch null;
            if (dotted) |candidate| {
                defer self.env.allocator.free(candidate);
                if (self.env.isExplicitBuiltinPrototype(candidate) or self.env.getBuiltinObject(candidate) != null) {
                    proto_found = self.env.getBuiltinPrototype(candidate);
                }
            }
        }
        if (proto_found) |proto_obj| {
            try stub.properties.put("prototype", .{ .js_object = proto_obj });
            try stub.setDescriptor("prototype", .{ .writable = true, .enumerable = false, .configurable = false });
        }
        if (self.env.getBuiltinObject(method_name)) |ctor_impl| {
            for (ctor_impl.statics) |entry| {
                const static_stub = try self.createBuiltinMethodStub(ctor_impl.name, entry.name);
                try stub.properties.put(entry.name, static_stub);
                try stub.setDescriptor(entry.name, .{ .writable = true, .enumerable = false, .configurable = true });
            }
        }
        return .{ .js_object = stub };
    }

    fn functionLengthValue(_: *VM, node: *ast.Node) Value {
        var params: []const []const u8 = &.{};
        var defaults: []const ?*ast.Node = &.{};
        switch (node.*) {
            .FunctionDeclaration => |f| {
                params = f.parameters;
                defaults = f.param_defaults;
            },
            .ArrowFunction => |f| {
                params = f.parameters;
                defaults = f.param_defaults;
            },
            .GeneratorDeclaration => |f| {
                params = f.parameters;
                defaults = f.param_defaults;
            },
            else => {},
        }
        var count: usize = 0;
        while (count < params.len) : (count += 1) {
            if (count < defaults.len and defaults[count] != null) break;
        }
        return .{ .integer = @intCast(count) };
    }

    fn callClosureValue(self: *VM, val: Value, args: std.ArrayList(Value)) !void {
        const r = callFunctionValue(val, args.items, self.env, null) catch |err| {
            if (self.env.throw_hit) {
                if (try self.deliverBuiltinThrow()) return;
                return error.Thrown;
            }
            return err;
        };
        if (try self.deliverBuiltinThrow()) return;
        self.push(r);
    }

    fn raiseReference(self: *VM, name: []const u8) !bool {
        const allocated = std.fmt.allocPrint(self.env.allocator, "{s} is not defined", .{name}) catch null;
        if (allocated) |msg| self.env.owned_strings.append(self.env.allocator, msg) catch {};
        _ = throwError(self.env, "ReferenceError", .{ .string = allocated orelse "Identifier is not defined" });
        return try self.deliverBuiltinThrow();
    }

    fn raiseTdz(self: *VM, name: []const u8) !bool {
        const allocated = std.fmt.allocPrint(self.env.allocator, "Cannot access '{s}' before initialization", .{name}) catch null;
        if (allocated) |msg| self.env.owned_strings.append(self.env.allocator, msg) catch {};
        _ = throwError(self.env, "ReferenceError", .{ .string = allocated orelse "Cannot access variable before initialization" });
        return try self.deliverBuiltinThrow();
    }

    /// Builtins report JS throws by setting env.throw_hit (the evaluator
    /// protocol), while the VM executes try/catch with its own handler stack.
    /// Call right after a builtin invocation: routes the pending throw to the
    /// nearest handler and returns true (the call's result must be discarded),
    /// or returns error.Thrown when there is no handler.
    fn deliverBuiltinThrow(self: *VM) !bool {
        if (!self.env.throw_hit) return false;
        const val = self.env.throw_value;
        self.env.throw_hit = false;
        self.env.throw_value = .{ .void = {} };
        if (self.exception_handlers.items.len > 0) {
            const idx = self.exception_handlers.items.len - 1;
            const handler = self.exception_handlers.orderedRemove(idx);
            self.sp = handler.sp;
            self.push(val);
            self.ip = handler.handler_ip;
            return true;
        }
        self.env.throw_hit = true;
        self.env.throw_value = val;
        return error.Thrown;
    }

    /// Walk the prototype chain (max 16 levels deep to defend against
    /// accidental cycles) looking for property `name`. Returns the
    /// Value stored at the first link that has it, or null if neither
    /// the object nor any prototype in its chain defines it.
    fn accessorPart(_: *VM, val: Value, part: []const u8) ?Value {
        if (val != .js_object) return null;
        const tag = val.js_object.slotGet("@@native") orelse return null;
        if (tag != .string or !std.mem.eql(u8, tag.string, "Accessor")) return null;
        return val.js_object.properties.get(part);
    }

    fn findAccessorValue(_: *VM, obj: *ast.ObjectValue, key: []const u8) ?Value {
        var cur: ?*ast.ObjectValue = obj;
        while (cur) |o| {
            if (o.properties.get(key)) |v| {
                if (v != .js_object) return null;
                const tag = v.js_object.slotGet("@@native") orelse return null;
                if (tag != .string or !std.mem.eql(u8, tag.string, "Accessor")) return null;
                return v;
            }
            cur = o.prototype;
        }
        return null;
    }

    fn pushProperty(self: *VM, obj: Value, p: []const u8) !void {
        if (p.len > 1 and p[0] == '#') {
            var cur: ?*ast.ObjectValue = obj.js_object;
            while (cur) |o| {
                if (o.private_brands.get(p)) |v| {
                    if (self.accessorPart(v, "get")) |getter| {
                        const r = callFunctionValue(getter, &[_]Value{}, self.env, obj) catch |err| {
                            if (self.env.throw_hit) {
                                if (try self.deliverBuiltinThrow()) return;
                                return error.Thrown;
                            }
                            return err;
                        };
                        self.push(r);
                    } else if (self.accessorPart(v, "set") != null) {
                        self.push(.{ .void = {} });
                    } else {
                        self.push(v);
                    }
                    return;
                }
                cur = o.prototype;
            }
            const msg = try std.fmt.allocPrint(self.env.allocator, "Cannot read private member {s} from an object whose class did not declare it", .{p});
            defer self.env.allocator.free(msg);
            _ = throwError(self.env, "TypeError", .{ .string = msg });
            return error.Thrown;
        }
        if (std.mem.eql(u8, p, "name")) {
            if (obj.js_object.slotGet("@@native")) |native| {
                if (native == .string and std.mem.eql(u8, native.string, "BuiltinFunction")) {
                    if (obj.js_object.slotGet("@@builtin")) |b| {
                        if (b == .string) {
                            self.push(.{ .string = b.string });
                            return;
                        }
                    }
                }
            }
        }
        var cur: ?*ast.ObjectValue = obj.js_object;
        while (cur) |o| {
            if (o.properties.get(p)) |v| {
                if (self.accessorPart(v, "get")) |getter| {
                    const r = callFunctionValue(getter, &[_]Value{}, self.env, obj) catch |err| {
                        if (self.env.throw_hit) {
                            if (try self.deliverBuiltinThrow()) return;
                            return error.Thrown;
                        }
                        return err;
                    };
                    self.push(r);
                } else if (self.accessorPart(v, "set") != null) {
                    self.push(.{ .void = {} });
                } else {
                    self.push(v);
                }
                return;
            }
            cur = o.prototype;
        }
        self.push(.{ .void = {} });
    }

    fn arrayGet(a: *ast.ArrayObject, i: usize) Value {
        const v = a.get(i) orelse return .{ .void = {} };
        return if (v == .hole) .{ .void = {} } else v;
    }

    /// Element read honoring defineProperty accessors stored in extras:
    /// the accessor (if any) shadows the dense element.
    fn arrayGetWithExtras(self: *VM, a: *ast.ArrayObject, arr_val: Value, i: usize) !void {
        if (a.extras) |extras| {
            var buf: [32]u8 = undefined;
            const k = std.fmt.bufPrint(&buf, "{d}", .{i}) catch "";
            if (extras.properties.get(k)) |v| {
                if (self.accessorPart(v, "get")) |getter| {
                    const r = callFunctionValue(getter, &[_]Value{}, self.env, arr_val) catch |err| {
                        if (self.env.throw_hit) {
                            if (try self.deliverBuiltinThrow()) return;
                            return error.Thrown;
                        }
                        return err;
                    };
                    self.push(r);
                    return;
                }
                if (self.accessorPart(v, "set") != null) {
                    self.push(.{ .void = {} });
                    return;
                }
                self.push(v);
                return;
            }
        }
        self.push(arrayGet(a, i));
    }

    /// Resolve and invoke `m` on a callable through its [[Prototype]] chain
    /// (Function.prototype.call/apply/bind/toString, …). Returns false when
    /// the property is not present.
    fn callFunctionProtoMethod(self: *VM, obj: Value, fn_node: *ast.Node, m: []const u8, args: []Value) !bool {
        var fn_proto: ?*ast.ObjectValue = self.env.getFunctionObjectPrototype(fn_node);
        while (fn_proto) |o| {
            if (o.properties.get(m)) |v| {
                if (self.accessorPart(v, "get")) |getter| {
                    const r = callFunctionValue(getter, &[_]Value{}, self.env, obj) catch |err| {
                        if (self.env.throw_hit) {
                            if (try self.deliverBuiltinThrow()) return true;
                            return error.Thrown;
                        }
                        return err;
                    };
                    self.push(r);
                } else if (self.accessorPart(v, "set") != null) {
                    self.push(.{ .void = {} });
                } else {
                    const r = callFunctionValue(v, args, self.env, obj) catch |err| {
                        if (self.env.throw_hit) {
                            if (try self.deliverBuiltinThrow()) return true;
                            return error.Thrown;
                        }
                        return err;
                    };
                    self.push(r);
                }
                return true;
            }
            fn_proto = o.prototype;
        }
        return false;
    }

    /// Resolve a property on a primitive through its wrapper prototype chain
    /// (`"x".constructor === String`, `(1).toFixed`, `true.valueOf`, …).
    fn pushWrapperProperty(self: *VM, obj: Value, p: []const u8) !void {
        const wrapper_name: ?[]const u8 = switch (obj) {
            .string => "String",
            .integer, .float => "Number",
            .boolean => "Boolean",
            .big_int => "BigInt",
            .symbol => "Symbol",
            else => null,
        };
        const name = wrapper_name orelse {
            self.push(.{ .void = {} });
            return;
        };
        var proto = self.env.getBuiltinPrototype(name);
        while (proto) |o| {
            if (o.properties.get(p)) |v| {
                if (self.accessorPart(v, "get")) |getter| {
                    const r = callFunctionValue(getter, &[_]Value{}, self.env, obj) catch |err| {
                        if (self.env.throw_hit) {
                            if (try self.deliverBuiltinThrow()) return;
                            return error.Thrown;
                        }
                        return err;
                    };
                    self.push(r);
                } else if (self.accessorPart(v, "set") != null) {
                    self.push(.{ .void = {} });
                } else {
                    self.push(v);
                }
                return;
            }
            proto = o.prototype;
        }
        self.push(.{ .void = {} });
    }

    fn lookupInPrototypeChain(_: *VM, start: *ast.ObjectValue, name: []const u8) ?Value {
        var o: ?*ast.ObjectValue = start;
        var depth: u8 = 0;
        while (o != null) : (depth += 1) {
            if (depth > 16) break;
            if (o.?.properties.get(name)) |v| return v;
            o = o.?.prototype;
        }
        return null;
    }

    /// Accessor part lookup for plain dispatch functions (mirrors the
    /// `accessorPart` method without needing a VM instance).
    fn protoAccessorPart(val: Value, part: []const u8) ?Value {
        if (val != .js_object) return null;
        const tag = val.js_object.slotGet("@@native") orelse return null;
        if (tag != .string or !std.mem.eql(u8, tag.string, "Accessor")) return null;
        return val.js_object.properties.get(part);
    }

    /// Dispatch a method-stub on Object.prototype. The receiver for
    /// `toString` / `valueOf` / `hasOwnProperty` / etc. is `this_val`
    /// (the original receiver obj, not a prototype link). Used by
    /// method_call when chain walk finds a stub created by
    /// createObjectPrototype.
    fn dispatchObjectProtoMethod(stub_name: []const u8, this_val: Value, args: []Value, env: *Environment) anyerror!Value {
        if (std.mem.eql(u8, stub_name, "toString")) {
            if (this_val == .js_object) {
                var tag_cur: ?*ast.ObjectValue = this_val.js_object;
                while (tag_cur) |o| {
                    if (o.properties.get("@@toStringTag") orelse o.slotGet("@@toStringTag")) |tag| {
                        if (tag == .string) {
                            const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{tag.string});
                            env.owned_strings.append(env.allocator, text) catch {};
                            return .{ .string = text };
                        }
                    }
                    tag_cur = o.prototype;
                }
                if (this_val.js_object.slotGet("@@type")) |tag| {
                    if (tag == .string) {
                        if (std.mem.eql(u8, tag.string, "TypedArray")) {
                            var cur: ?*ast.ObjectValue = this_val.js_object.prototype;
                            while (cur) |o| {
                                if (o.slotGet("@@proto_name")) |pn| {
                                    if (pn == .string) {
                                        const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{pn.string});
                                        env.owned_strings.append(env.allocator, text) catch {};
                                        return .{ .string = text };
                                    }
                                }
                                cur = o.prototype;
                            }
                        }
                        const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{tag.string});
                        env.owned_strings.append(env.allocator, text) catch {};
                        return .{ .string = text };
                    }
                }
            }
            if (this_val == .array) return .{ .string = "[object Array]" };
            if (this_val == .function or this_val == .closure) return .{ .string = "[object Function]" };
            if (this_val == .regexp) return .{ .string = "[object RegExp]" };
            if (this_val == .null) return .{ .string = "[object Null]" };
            if (this_val == .void) return .{ .string = "[object Undefined]" };
            if (this_val == .symbol) return .{ .string = "[object Symbol]" };
            if (this_val == .string) return .{ .string = "[object String]" };
            if (this_val == .integer or this_val == .float) return .{ .string = "[object Number]" };
            if (this_val == .boolean) return .{ .string = "[object Boolean]" };
            if (this_val == .big_int) return .{ .string = "[object BigInt]" };
            if (this_val == .object) {
                const impl: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(this_val.object));
                if (std.mem.eql(u8, impl.name, "Intl") or std.mem.eql(u8, impl.name, "Math") or
                    std.mem.eql(u8, impl.name, "JSON") or std.mem.eql(u8, impl.name, "Reflect") or
                    std.mem.eql(u8, impl.name, "Temporal"))
                {
                    const text = try std.fmt.allocPrint(env.allocator, "[object {s}]", .{impl.name});
                    env.owned_strings.append(env.allocator, text) catch {};
                    return .{ .string = text };
                }
                return .{ .string = "[object Function]" };
            }
            return .{ .string = "[object Object]" };
        }
        if (std.mem.eql(u8, stub_name, "valueOf")) {
            return this_val;
        }
        if (std.mem.eql(u8, stub_name, "propertyIsEnumerable")) {
            if (args.len == 0) return .{ .boolean = false };
            var pi_key_buf: [32]u8 = undefined;
            var owned_pi_key: ?[]const u8 = null;
            defer if (owned_pi_key) |k| env.allocator.free(k);
            const pi_key = switch (args[0]) {
                .string => |s| s,
                .integer => |i| std.fmt.bufPrint(&pi_key_buf, "{d}", .{i}) catch return .{ .boolean = false },
                .symbol => |sym| blk: {
                    const k = ast.symbolPropertyName(env.allocator, sym.property_key) catch return .{ .boolean = false };
                    owned_pi_key = k;
                    break :blk @as([]const u8, k);
                },
                else => return .{ .boolean = false },
            };
            if (this_val == .js_object) {
                if (!this_val.js_object.properties.contains(pi_key)) return .{ .boolean = false };
                if (this_val.js_object.slotGet("@@class") != null and
                    (std.mem.eql(u8, pi_key, "name") or std.mem.eql(u8, pi_key, "length")))
                {
                    return .{ .boolean = false };
                }
                return .{ .boolean = this_val.js_object.descriptorOf(pi_key).enumerable };
            }
            if (this_val == .array) {
                if (std.fmt.parseInt(usize, pi_key, 10) catch null) |index| {
                    var num_buf: [32]u8 = undefined;
                    const canonical = std.fmt.bufPrint(&num_buf, "{d}", .{index}) catch "_";
                    if (std.mem.eql(u8, pi_key, canonical) and index < this_val.array.elements.items.len) {
                        return .{ .boolean = this_val.array.elements.items[index] != .hole };
                    }
                }
                if (this_val.array.extras) |extras| {
                    if (extras.properties.contains(pi_key)) return .{ .boolean = extras.descriptorOf(pi_key).enumerable };
                }
                return .{ .boolean = false };
            }
            return .{ .boolean = false };
        }
        if (std.mem.eql(u8, stub_name, "hasOwnProperty")) {
            if (args.len == 0) return .{ .boolean = false };
            var owned_key: ?[]const u8 = null;
            defer if (owned_key) |k| env.allocator.free(k);
            const key = switch (args[0]) {
                .string => |s| s,
                .integer => |i| blk: {
                    var buf: [32]u8 = undefined;
                    break :blk std.fmt.bufPrint(&buf, "{d}", .{i}) catch return .{ .boolean = false };
                },
                .symbol => |sym| blk: {
                    const k = ast.symbolPropertyName(env.allocator, sym.property_key) catch return .{ .boolean = false };
                    owned_key = k;
                    break :blk @as([]const u8, k);
                },
                else => return .{ .boolean = false },
            };
            if (this_val == .js_object) return .{ .boolean = this_val.js_object.properties.contains(key) };
            if (this_val == .regexp) return .{ .boolean = regexpMod.hasOwn(this_val.regexp, key) };
            if (this_val == .function or this_val == .closure) {
                const fn_node: *ast.Node = switch (this_val) {
                    .function => @ptrCast(@alignCast(this_val.function)),
                    .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                    else => unreachable,
                };
                if (env.isFunctionPropertyDeleted(fn_node, key)) return .{ .boolean = false };
                if (env.getFunctionProperty(fn_node, key) != null) return .{ .boolean = true };
                if (std.mem.eql(u8, key, "name") or std.mem.eql(u8, key, "length")) return .{ .boolean = true };
                if (std.mem.eql(u8, key, "prototype") and fn_node.* == .FunctionDeclaration) return .{ .boolean = true };
                return .{ .boolean = false };
            }
            if (this_val == .array) {
                if (std.mem.eql(u8, key, "length")) return .{ .boolean = true };
                if (this_val.array.extras) |extras| {
                    if (extras.properties.contains(key)) return .{ .boolean = true };
                }
                if (std.fmt.parseInt(usize, key, 10) catch null) |index| {
                    if (index < this_val.array.elements.items.len) {
                        return .{ .boolean = this_val.array.elements.items[index] != .hole };
                    }
                    return .{ .boolean = false };
                }
                return .{ .boolean = false };
            }
            return .{ .boolean = false };
        }
        if (std.mem.eql(u8, stub_name, "isPrototypeOf")) {
            if (this_val == .null or this_val == .void) {
                _ = throwError(env, "TypeError", .{ .string = "Object.prototype.isPrototypeOf called on null or undefined" });
                return error.Thrown;
            }
            if (args.len == 0 or this_val != .js_object) return .{ .boolean = false };
            var cur = objectProtoChainHead(env, args[0]);
            while (cur) |o| {
                if (o == this_val.js_object) return .{ .boolean = true };
                cur = o.prototype;
            }
            return .{ .boolean = false };
        }
        if (std.mem.eql(u8, stub_name, "__defineGetter__") or std.mem.eql(u8, stub_name, "__defineSetter__")) {
            const is_getter = std.mem.eql(u8, stub_name, "__defineGetter__");
            if (this_val == .null or this_val == .void) {
                _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__defineGetter__ called on null or undefined" });
                return error.Thrown;
            }
            if (this_val != .js_object) return .{ .void = {} };
            if (args.len < 2) {
                _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__defineGetter__ requires a getter function" });
                return error.Thrown;
            }
            if (!runtime.isCallable(args[1])) {
                _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__defineGetter__: getter must be a function" });
                return error.Thrown;
            }
            var owned_key: ?[]const u8 = null;
            defer if (owned_key) |k| env.allocator.free(k);
            const key = protoMethodKey(env, args[0], &owned_key) orelse return .{ .void = {} };
            const obj = this_val.js_object;
            var accessor: *ast.ObjectValue = undefined;
            if (obj.properties.get(key)) |existing| {
                if (protoAccessorPart(existing, "get") != null or protoAccessorPart(existing, "set") != null) {
                    accessor = existing.js_object;
                } else {
                    if (!obj.descriptorOf(key).configurable) {
                        _ = throwError(env, "TypeError", .{ .string = "Cannot redefine property" });
                        return error.Thrown;
                    }
                    accessor = try ast.ObjectValue.init(env.allocator);
                    errdefer accessor.deinit();
                    try env.objects.append(env.allocator, accessor);
                    try accessor.slotSet("@@native", .{ .string = "Accessor" });
                    try accessor.properties.put("get", .{ .void = {} });
                    try accessor.properties.put("set", .{ .void = {} });
                }
            } else {
                accessor = try ast.ObjectValue.init(env.allocator);
                errdefer accessor.deinit();
                try env.objects.append(env.allocator, accessor);
                try accessor.slotSet("@@native", .{ .string = "Accessor" });
                try accessor.properties.put("get", .{ .void = {} });
                try accessor.properties.put("set", .{ .void = {} });
            }
            try accessor.properties.put(if (is_getter) "get" else "set", args[1]);
            try obj.properties.put(key, .{ .js_object = accessor });
            try obj.setDescriptor(key, .{ .writable = false, .enumerable = true, .configurable = true });
            return .{ .void = {} };
        }
        if (std.mem.eql(u8, stub_name, "__lookupGetter__") or std.mem.eql(u8, stub_name, "__lookupSetter__")) {
            const part = if (std.mem.eql(u8, stub_name, "__lookupGetter__")) "get" else "set";
            if (this_val == .null or this_val == .void) {
                _ = throwError(env, "TypeError", .{ .string = "Object.prototype.__lookupGetter__ called on null or undefined" });
                return error.Thrown;
            }
            if (args.len == 0 or this_val != .js_object) return .{ .void = {} };
            var owned_key: ?[]const u8 = null;
            defer if (owned_key) |k| env.allocator.free(k);
            const key = protoMethodKey(env, args[0], &owned_key) orelse return .{ .void = {} };
            var cur: ?*ast.ObjectValue = this_val.js_object;
            while (cur) |o| {
                if (o.properties.get(key)) |v| {
                    if (protoAccessorPart(v, part)) |f| {
                        if (f == .void) return .{ .void = {} };
                        return f;
                    }
                    return .{ .void = {} };
                }
                cur = o.prototype;
            }
            return .{ .void = {} };
        }
        if (std.mem.eql(u8, stub_name, "toLocaleString")) {
            if (this_val == .null or this_val == .void) {
                _ = throwError(env, "TypeError", .{ .string = "Object.prototype.toLocaleString called on null or undefined" });
                return error.Thrown;
            }
            if (this_val == .js_object) {
                var cur: ?*ast.ObjectValue = this_val.js_object;
                while (cur) |o| {
                    if (o.properties.get("toString")) |f| {
                        if (objectPrototypeMod.isObjectPrototypeMethodStub(f)) |n| {
                            if (std.mem.eql(u8, n, "toString")) {
                                return try dispatchObjectProtoMethod("toString", this_val, args, env);
                            }
                        }
                        const r = try callFunctionValue(f, args, env, this_val);
                        if (r == .string) return r;
                        if (coercion.toStringValue(env.allocator, r)) |s| {
                            env.owned_strings.append(env.allocator, s) catch {};
                            return .{ .string = s };
                        }
                        return try dispatchObjectProtoMethod("toString", this_val, args, env);
                    }
                    cur = o.prototype;
                }
            }
            return try dispatchObjectProtoMethod("toString", this_val, args, env);
        }
        return .{ .void = {} };
    }

    /// Property-key conversion for the legacy Object.prototype accessors.
    fn protoMethodKey(env: *Environment, value: Value, owned: *?[]const u8) ?[]const u8 {
        return switch (value) {
            .string => |s| s,
            .integer => |i| blk: {
                var buf: [32]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return null;
                const dup = env.allocator.dupe(u8, s) catch return null;
                owned.* = dup;
                break :blk dup;
            },
            .symbol => |sym| blk: {
                const k = ast.symbolPropertyName(env.allocator, sym.property_key) catch return null;
                owned.* = k;
                break :blk k;
            },
            .boolean => |b| if (b) "true" else "false",
            .null => "null",
            .void => "undefined",
            else => null,
        };
    }

    /// First link of a value's prototype chain (mirrors evaluator's
    /// objectProtoChainHead) for `Object.prototype.isPrototypeOf`.
    fn objectProtoChainHead(env: *Environment, value: Value) ?*ast.ObjectValue {
        const object_proto = env.objectPrototype();
        return switch (value) {
            .js_object => |o| o.prototype,
            .array => |arr| if (arr.prototype_set) arr.prototype else env.arrayPrototype(),
            .function => |f| env.getFunctionObjectPrototype(@ptrCast(@alignCast(f))),
            .closure => |cl| env.getFunctionObjectPrototype(@ptrCast(@alignCast(cl.func_node))),
            .generator => |g| env.getFunctionObjectPrototype(@ptrCast(@alignCast(g.func_node))),
            .object => env.functionPrototype() orelse object_proto,
            .regexp => |re| regexpMod.effectivePrototype(env, re) orelse object_proto,
            .symbol => env.getBuiltinPrototype("Symbol") orelse object_proto,
            .big_int => env.getBuiltinPrototype("BigInt") orelse object_proto,
            .string => env.getBuiltinPrototype("String") orelse object_proto,
            .integer, .float => env.getBuiltinPrototype("Number") orelse object_proto,
            .boolean => env.getBuiltinPrototype("Boolean") orelse object_proto,
            else => null,
        };
    }

    /// Throw a TypeError via the VM's exception handling mechanism.
    /// Creates a TypeError object, sets env.throw_hit/throw_value, and either
    /// jumps to the nearest exception handler or returns error.Thrown.
    fn throwTypeError(self: *VM, method: []const u8) !void {
        const msg = std.fmt.allocPrint(self.env.allocator, "{s} is not a function", .{method}) catch {
            _ = throwError(self.env, "TypeError", .{ .string = "is not a function" });
            const err_val = self.env.throw_value;
            if (self.exception_handlers.items.len > 0) {
                const idx = self.exception_handlers.items.len - 1;
                const handler = self.exception_handlers.orderedRemove(idx);
                self.sp = handler.sp;
                self.push(err_val);
                self.ip = handler.handler_ip;
            } else {
                return error.Thrown;
            }
            return;
        };
        defer self.env.allocator.free(msg);
        _ = throwError(self.env, "TypeError", .{ .string = msg });
        const err_val = self.env.throw_value;
        if (self.exception_handlers.items.len > 0) {
            const idx = self.exception_handlers.items.len - 1;
            const handler = self.exception_handlers.orderedRemove(idx);
            self.sp = handler.sp;
            self.push(err_val);
            self.ip = handler.handler_ip;
        } else {
            return error.Thrown;
        }
    }
    fn bindRestParam(env: *Environment, rest_param: ?[]const u8, params: [][]const u8, args: std.ArrayList(Value)) !void {
        if (rest_param) |rp| {
            const num_params = params.len;
            const rest = ast.ArrayObject.init(env.allocator) catch return;
            try env.arrays.append(env.allocator, rest);
            var k: usize = num_params;
            while (k < args.items.len) : (k += 1) {
                try rest.elements.append(env.allocator, args.items[k]);
            }
            try env.setVar(rp, .{ .array = rest });
        }
    }

    fn callFuncNode(self: *VM, funcNode: *ast.Node, args: std.ArrayList(Value)) anyerror!void {
        if (!self.env.enterCall()) {
            _ = throwError(self.env, "RangeError", .{ .string = "Maximum call stack size exceeded" });
            return error.Thrown;
        }
        defer self.env.exitCall();
        if (funcNode.* == .GeneratorDeclaration) {
            const gen_obj = GeneratorObject.init(self.env.allocator, @ptrCast(funcNode), funcNode.GeneratorDeclaration.parameters) catch {
                self.push(.{ .void = {} });
                return;
            };
            self.env.generators.append(self.env.allocator, gen_obj) catch {};
            self.push(.{ .generator = gen_obj });
            return;
        }
        // Shared: create function environment with parameters bound
        const params, const body, const fn_name, const rest_param, const param_defaults = switch (funcNode.*) {
            .FunctionDeclaration => |f| .{ f.parameters, f.body, f.name, f.rest_param, f.param_defaults },
            .ArrowFunction => |f| .{ f.parameters, f.body, "", f.rest_param, f.param_defaults },
            else => return self.push(.{ .void = {} }),
        };

        const trace_name: []const u8 = if (fn_name.len > 0) fn_name else "<anonymous>";
        self.env.pushTraceFrame(trace_name, 0);
        defer self.env.popTraceFrame();

        // Try compiled bytecode first (only for named functions)
        if (fn_name.len > 0) {
            if (self.compiled_chunks.get(fn_name)) |chunk| {
                var func_env = try Environment.initHeap(self.env.allocator, self.env);
                defer if (!func_env.captured) {
                    func_env.deinit();
                    self.env.allocator.destroy(func_env);
                };
                if (self.env.isStrict() or bodyHasUseStrict(body)) func_env.strict = true;
                for (params, 0..) |p, j| {
                    if (j < args.items.len and args.items[j] != .void) {
                        try func_env.setVar(p, args.items[j]);
                    } else if (j < param_defaults.len) {
                        if (param_defaults[j]) |d| {
                            try func_env.setVar(p, try evaluate(d, func_env));
                        } else {
                            try func_env.setVar(p, .{ .void = {} });
                        }
                    } else {
                        try func_env.setVar(p, .{ .void = {} });
                    }
                }
                try bindRestParam(func_env, rest_param, params, args);
                try bindArgumentsObject(func_env, params, rest_param, args.items);
                try self.bindCallThis(func_env, funcNode, body);
                if (body.* == .BlockStatement) predeclareLexicals(func_env, body.BlockStatement.statements);
                var sub_vm = VM.init(func_env);
                sub_vm.compiled_chunks = self.compiled_chunks; // inherit parent's chunks
                // NOTE: sub_vm.deinit() would free compiled_chunks entries (shared with parent),
                // causing double-free. Clean up only what sub_vm owns.
                sub_vm.interpret(chunk) catch |err| {
                    sub_vm.exception_handlers.deinit(self.env.allocator);
                    if (func_env.throw_hit) {
                        try self.propagateThrow(func_env);
                        return;
                    }
                    return err;
                };
                sub_vm.exception_handlers.deinit(self.env.allocator);
                if (sub_vm.sp > 0) {
                    self.push(sub_vm.stack[sub_vm.sp - 1]);
                } else {
                    self.push(.{ .void = {} });
                }
                return;
            }
        }

        // Fall back to AST evaluator
        var func_env = try Environment.initHeap(self.env.allocator, self.env);
        defer if (!func_env.captured) {
            func_env.deinit();
            self.env.allocator.destroy(func_env);
        };
        if (self.env.isStrict() or bodyHasUseStrict(body)) func_env.strict = true;
        for (params, 0..) |p, j| {
            if (j < args.items.len and args.items[j] != .void) {
                try func_env.setVar(p, args.items[j]);
            } else if (j < param_defaults.len) {
                if (param_defaults[j]) |d| {
                    try func_env.setVar(p, try evaluate(d, func_env));
                } else {
                    try func_env.setVar(p, .{ .void = {} });
                }
            } else {
                try func_env.setVar(p, .{ .void = {} });
            }
        }
        try bindRestParam(func_env, rest_param, params, args);
        if (funcNode.* != .ArrowFunction) try bindArgumentsObject(func_env, params, rest_param, args.items);
        try self.bindCallThis(func_env, funcNode, body);
        if (body.* == .BlockStatement) predeclareLexicals(func_env, body.BlockStatement.statements);
        const r = evaluate(body, func_env) catch |err| {
            if (func_env.throw_hit) {
                try self.propagateThrow(func_env);
                return;
            }
            return err;
        };
        if (func_env.throw_hit) {
            try self.propagateThrow(func_env);
            return;
        }
        self.push(r);
    }

    fn bindCallThis(self: *VM, func_env: *Environment, funcNode: *ast.Node, body: *ast.Node) !void {
        if (funcNode.* == .ArrowFunction or funcNode.* == .GeneratorDeclaration) return;
        const strict = self.env.isStrict() or bodyHasUseStrict(body);
        const this_val: Value = if (strict)
            .{ .void = {} }
        else if (self.env.globalObject()) |g| .{ .js_object = g } else .{ .void = {} };
        try func_env.set("this", this_val);
    }

    fn push(self: *VM, v: Value) void {
        if (self.sp >= self.stack.len) {
            std.debug.print("STACK OVERFLOW: sp={}, len={}, ip={}, last10 ops: const,add,pop...\n", .{ self.sp, self.stack.len, self.ip });
            @panic("stack overflow");
        }
        self.stack[self.sp] = v;
        self.sp += 1;
    }
    fn pop(self: *VM) Value {
        if (self.sp == 0) {
            std.debug.print("STACK UNDERFLOW: ip={}\n", .{self.ip});
            @panic("stack underflow");
        }
        self.sp -= 1;
        return self.stack[self.sp];
    }
    fn peek(self: *VM, d: usize) Value {
        return self.stack[self.sp - 1 - d];
    }
    fn readU16(self: *VM) u16 {
        const hi = self.c.code.items[self.ip];
        const lo = self.c.code.items[self.ip + 1];
        self.ip += 2;
        return (@as(u16, hi) << 8) | lo;
    }

    pub fn interpret(self: *VM, chunk: *Chunk) !void {
        self.c = chunk;
        self.ip = 0;
        self.sp = 0;
        while (true) {
            if (self.ip >= self.c.code.items.len) break;
            const op: Op = @fromBackingInt(@intCast(self.c.code.items[self.ip]));
            self.ip += 1;
            switch (op) {
                .constant => {
                    const ci = self.readU16();
                    self.push(self.c.consts.items[ci]);
                    if (self.sp >= 65000) std.debug.print("constant: sp={}, ip={}\n", .{ self.sp, self.ip });
                },
                .true_ => self.push(.{ .boolean = true }),
                .false_ => self.push(.{ .boolean = false }),
                .null_ => self.push(.{ .null = {} }),
                .void_ => self.push(.{ .void = {} }),
                .add, .sub, .mul, .div, .mod_ => {
                    var b = self.pop();
                    var a = self.pop();
                    if (op == .add) {
                        a = toPrimitiveForAddition(a, self.env) catch |err| {
                            if (try self.deliverBuiltinThrow()) continue;
                            return err;
                        };
                        b = toPrimitiveForAddition(b, self.env) catch |err| {
                            if (try self.deliverBuiltinThrow()) continue;
                            return err;
                        };
                    }
                    if (op == .add and (a == .symbol or b == .symbol)) {
                        _ = throwError(self.env, "TypeError", .{ .string = "Cannot convert a Symbol value to a string" });
                        if (try self.deliverBuiltinThrow()) continue;
                        return error.Thrown;
                    }
                    if (op == .add and (a == .string or b == .string)) {
                        var buf = std.ArrayList(u8).initCapacity(self.env.allocator, 64) catch unreachable;
                        defer buf.deinit(self.env.allocator);
                        valToStrConcat(self.env.allocator, &buf, a);
                        valToStrConcat(self.env.allocator, &buf, b);
                        const s = buf.toOwnedSlice(self.env.allocator) catch unreachable;
                        self.env.owned_strings.append(self.env.allocator, s) catch {};
                        self.push(.{ .string = s });
                    } else if (a == .big_int or b == .big_int) {
                        if (a == .big_int and b == .big_int) {
                            const result = vmBigIntArith(self.env.allocator, &self.env.bigints, op, a, b);
                            self.push(result);
                        } else if (op == .sub and a == .integer and a.integer == 0 and b == .big_int) {
                            self.push(vmNegateBigInt(self.env.allocator, &self.env.bigints, b.big_int));
                        } else {
                            _ = throwError(self.env, "TypeError", .{ .string = "Cannot mix BigInt and other types, use explicit conversions" });
                            if (try self.deliverBuiltinThrow()) continue;
                            return error.Thrown;
                        }
                    } else {
                        const av = toNumberWithAlloc(a, self.env.allocator);
                        const bv = toNumberWithAlloc(b, self.env.allocator);
                        self.push(.{ .float = switch (op) {
                            .add => av + bv,
                            .sub => av - bv,
                            .mul => av * bv,
                            .div => av / bv,
                            .mod_ => @mod(av, bv),
                            else => 0.0,
                        } });
                    }
                },
                .pow => {
                    const b = self.pop();
                    const a = self.pop();
                    if (a == .big_int and b == .big_int) {
                        const base = a.big_int;
                        const exp_val = b.big_int.toI64() orelse {
                            self.push(.{ .float = std.math.inf(f64) });
                            continue;
                        };
                        if (exp_val < 0) {
                            self.push(.{ .float = 0.0 });
                            continue;
                        }
                        var result = try builtinsTypes.BigIntValue.init(self.env.allocator);
                        self.env.bigints.append(self.env.allocator, result) catch {};
                        result.value.pow(&base.value, @intCast(exp_val)) catch {
                            self.push(.{ .void = {} });
                            continue;
                        };
                        self.push(.{ .big_int = result });
                    } else {
                        const av = toNumberWithAlloc(a, self.env.allocator);
                        const bv = toNumberWithAlloc(b, self.env.allocator);
                        self.push(.{ .float = std.math.pow(f64, av, bv) });
                    }
                },
                .negate => {
                    const v = self.pop();
                    if (v == .big_int) {
                        self.push(vmNegateBigInt(self.env.allocator, &self.env.bigints, v.big_int));
                    } else {
                        self.push(.{ .float = -toNumberWithAlloc(v, self.env.allocator) });
                    }
                },
                .eq => self.push(.{ .boolean = valEq(self.env.allocator, &self.env.bigints, self.pop(), self.pop()) }),
                .ne => self.push(.{ .boolean = !valEq(self.env.allocator, &self.env.bigints, self.pop(), self.pop()) }),
                .strict_eq => self.push(.{ .boolean = valStrictEq(self.pop(), self.pop()) }),
                .strict_ne => self.push(.{ .boolean = !valStrictEq(self.pop(), self.pop()) }),
                .lt => {
                    const b = self.pop();
                    const a = self.pop();
                    if (a == .string and b == .string) {
                        self.push(.{ .boolean = std.mem.order(u8, a.string, b.string) == .lt });
                    } else if (a == .big_int and b == .big_int) {
                        self.push(.{ .boolean = a.big_int.compare(b.big_int) == .lt });
                    } else {
                        const av = toNumberWithAlloc(a, self.env.allocator);
                        const bv = toNumberWithAlloc(b, self.env.allocator);
                        self.push(.{ .boolean = av < bv });
                    }
                },
                .gt => {
                    const b = self.pop();
                    const a = self.pop();
                    if (a == .string and b == .string) {
                        self.push(.{ .boolean = std.mem.order(u8, a.string, b.string) == .gt });
                    } else if (a == .big_int and b == .big_int) {
                        self.push(.{ .boolean = a.big_int.compare(b.big_int) == .gt });
                    } else {
                        const av = toNumberWithAlloc(a, self.env.allocator);
                        const bv = toNumberWithAlloc(b, self.env.allocator);
                        self.push(.{ .boolean = av > bv });
                    }
                },
                .le => {
                    const b = self.pop();
                    const a = self.pop();
                    if (a == .string and b == .string) {
                        const ord = std.mem.order(u8, a.string, b.string);
                        self.push(.{ .boolean = ord == .lt or ord == .eq });
                    } else if (a == .big_int and b == .big_int) {
                        const cmp = a.big_int.compare(b.big_int);
                        self.push(.{ .boolean = cmp == .lt or cmp == .eq });
                    } else {
                        self.push(.{ .boolean = toNumberWithAlloc(a, self.env.allocator) <= toNumberWithAlloc(b, self.env.allocator) });
                    }
                },
                .ge => {
                    const b = self.pop();
                    const a = self.pop();
                    if (a == .string and b == .string) {
                        const ord = std.mem.order(u8, a.string, b.string);
                        self.push(.{ .boolean = ord == .gt or ord == .eq });
                    } else if (a == .big_int and b == .big_int) {
                        const cmp = a.big_int.compare(b.big_int);
                        self.push(.{ .boolean = cmp == .gt or cmp == .eq });
                    } else {
                        self.push(.{ .boolean = toNumberWithAlloc(a, self.env.allocator) >= toNumberWithAlloc(b, self.env.allocator) });
                    }
                },
                .not_ => self.push(.{ .boolean = !truthy(self.pop()) }),
                .and_ => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (truthy(a)) b else a);
                },
                .or_ => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (truthy(a)) a else b);
                },
                .nullish => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (a == .null or a == .void) b else a);
                },
                .bit_and => {
                    const b = vmToInt32(self.pop());
                    const a = vmToInt32(self.pop());
                    self.push(.{ .integer = a & b });
                },
                .bit_or => {
                    const b = vmToInt32(self.pop());
                    const a = vmToInt32(self.pop());
                    self.push(.{ .integer = a | b });
                },
                .bit_xor => {
                    const b = vmToInt32(self.pop());
                    const a = vmToInt32(self.pop());
                    self.push(.{ .integer = a ^ b });
                },
                .bit_not => {
                    const a = vmToInt32(self.pop());
                    self.push(.{ .integer = ~a });
                },
                .left_shift => {
                    const b = vmToInt32(self.pop());
                    const a = vmToInt32(self.pop());
                    const amt: u5 = @intCast(@as(u64, @bitCast(b)) & 0x1f);
                    self.push(.{ .integer = @as(i64, @as(i32, @intCast(a)) << amt) });
                },
                .right_shift => {
                    const b = vmToInt32(self.pop());
                    const a = vmToInt32(self.pop());
                    const amt: u5 = @intCast(@as(u64, @bitCast(b)) & 0x1f);
                    self.push(.{ .integer = a >> amt });
                },
                .unsigned_right_shift => {
                    const b = vmToInt32(self.pop());
                    const a = vmToInt32(self.pop());
                    const amt: u5 = @intCast(@as(u64, @bitCast(b)) & 0x1f);
                    self.push(.{ .integer = @as(i64, @as(u32, @bitCast(@as(i32, @intCast(a)))) >> amt) });
                },
                .pop => _ = self.pop(),
                .dup => {
                    const v = self.peek(0);
                    self.push(v);
                },
                .def_global => {
                    const ci = self.readU16();
                    const n = self.c.consts.items[ci].string;
                    const v = self.peek(0);
                    self.sp -= 1;
                    self.env.setVar(n, v) catch {};
                },
                .get_global => {
                    const ci = self.readU16();
                    const n = self.c.consts.items[ci].string;
                    if (self.env.get(n)) |v| {
                        if (v == .hole) {
                            _ = try self.raiseTdz(n);
                            continue;
                        }
                        self.push(v);
                    } else if (self.env.getFunction(n)) |funcNode| {
                        self.push(.{ .function = @ptrCast(funcNode) });
                    } else if (self.env.getBuiltinObject(n)) |obj| {
                        self.push(.{ .object = @ptrCast(obj) });
                    } else if (self.env.getBuiltin(n)) |_| {
                        const stub = try createBuiltinFunctionStub(self.env, n);
                        self.push(stub);
                    } else if (self.env.globalObject()) |g| {
                        if (g.properties.get(n)) |v| {
                            self.push(v);
                        } else {
                            _ = try self.raiseReference(n);
                            continue;
                        }
                    } else {
                        _ = try self.raiseReference(n);
                        continue;
                    }
                },
                .set_global => {
                    const ci = self.readU16();
                    const n = self.c.consts.items[ci].string;
                    const v = self.peek(0);
                    self.sp -= 1;
                    self.env.setInScope(n, v) catch |err| {
                        if (err == error.UndefinedVariable) {
                            _ = try self.raiseReference(n);
                            continue;
                        }
                        if (err == error.UninitializedVariable) {
                            _ = try self.raiseTdz(n);
                            continue;
                        }
                        if (err == error.ConstantReassignment) {
                            _ = throwError(self.env, "TypeError", .{ .string = "Assignment to constant variable" });
                            if (try self.deliverBuiltinThrow()) continue;
                            return error.Thrown;
                        }
                    };
                },
                .new_target => self.push(self.env.get("@@new_target") orelse .{ .void = {} }),
                .try_get_global => {
                    const ci = self.readU16();
                    const n = self.c.consts.items[ci].string;
                    if (self.env.get(n)) |v| {
                        self.push(v);
                    } else {
                        self.push(.{ .void = {} });
                    }
                },
                .get_local => {
                    const slot = self.c.code.items[self.ip];
                    self.ip += 1;
                    self.push(self.stack[slot]);
                },
                .set_local => {
                    const slot = self.c.code.items[self.ip];
                    self.ip += 1;
                    self.stack[slot] = self.peek(0);
                },
                .jump => {
                    const hi = self.c.code.items[self.ip];
                    const lo = self.c.code.items[self.ip + 1]; // parentheses required: `+` binds tighter than `|` in Zig
                    self.ip += 2 + ((@as(usize, hi) << 8) | lo);
                },
                .jump_if_false => {
                    const hi = self.c.code.items[self.ip];
                    const lo = self.c.code.items[self.ip + 1];
                    self.ip += 2;
                    if (!truthy(self.peek(0))) self.ip += (@as(usize, hi) << 8) | lo;
                },
                .jump_if_true => {
                    const hi = self.c.code.items[self.ip];
                    const lo = self.c.code.items[self.ip + 1];
                    self.ip += 2;
                    if (truthy(self.peek(0))) self.ip += (@as(usize, hi) << 8) | lo;
                },
                .jump_if_not_nullish => {
                    const hi = self.c.code.items[self.ip];
                    const lo = self.c.code.items[self.ip + 1];
                    self.ip += 2;
                    const v = self.peek(0);
                    if (!(v == .null or v == .void)) self.ip += (@as(usize, hi) << 8) | lo;
                },
                .loop => {
                    const hi = self.c.code.items[self.ip];
                    const lo = self.c.code.items[self.ip + 1];
                    self.ip += 2;
                    self.ip -= (@as(usize, hi) << 8) | lo;
                },
                .make_array => {
                    const cnt = self.c.code.items[self.ip];
                    self.ip += 1;
                    const arr = ast.ArrayObject.init(self.env.allocator) catch unreachable;
                    var i: usize = 0;
                    while (i < cnt) : (i += 1) {
                        arr.elements.append(arr.allocator, self.stack[self.sp - cnt + i]) catch {};
                    }
                    self.sp -= cnt;
                    self.env.arrays.append(self.env.allocator, arr) catch {};
                    self.push(.{ .array = arr });
                },
                .index_get => {
                    const idx = self.pop();
                    const arr = self.pop();
                    if (arr == .array) {
                        if (idx == .symbol) {
                            const prop_name = try std.fmt.allocPrint(self.env.allocator, "@@{s}", .{idx.symbol.property_key});
                            defer self.env.allocator.free(prop_name);
                            if (arr.array.extras) |extras| {
                                if (extras.properties.get(prop_name)) |v| {
                                    self.push(v);
                                } else {
                                    self.push(.{ .void = {} });
                                }
                            } else if (std.mem.eql(u8, prop_name, "@@iterator")) {
                                const iter = try ast.ArrayIterator.initValues(self.env.allocator, arr.array);
                                try self.env.iterators.append(self.env.allocator, iter);
                                self.push(.{ .iterator = iter });
                            } else {
                                self.push(.{ .void = {} });
                            }
                        } else if (idx == .string) {
                            const key = idx.string;
                            if (std.mem.eql(u8, key, "length")) {
                                self.push(.{ .integer = @intCast(arr.array.elements.items.len) });
                            } else {
                                var numeric_index: ?usize = null;
                                if (key.len > 0 and (key.len == 1 or key[0] != '0')) {
                                    var all_digits = true;
                                    for (key) |ch| {
                                        if (!std.ascii.isDigit(ch)) {
                                            all_digits = false;
                                            break;
                                        }
                                    }
                                    if (all_digits) numeric_index = std.fmt.parseInt(usize, key, 10) catch null;
                                }
                                if (numeric_index) |i| {
                                    try self.arrayGetWithExtras(arr.array, arr, i);
                                } else {
                                    var found = false;
                                    if (arr.array.extras) |extras| {
                                        if (extras.properties.get(key)) |v| {
                                            if (self.accessorPart(v, "get")) |getter| {
                                                const r = callFunctionValue(getter, &[_]Value{}, self.env, arr) catch |err| {
                                                    if (self.env.throw_hit) {
                                                        if (try self.deliverBuiltinThrow()) return;
                                                        return error.Thrown;
                                                    }
                                                    return err;
                                                };
                                                self.push(r);
                                            } else if (self.accessorPart(v, "set") != null) {
                                                self.push(.{ .void = {} });
                                            } else {
                                                self.push(v);
                                            }
                                            found = true;
                                        }
                                    }
                                    if (!found) {
                                        var arr_proto: ?*ast.ObjectValue = if (arr.array.prototype_set)
                                            arr.array.prototype
                                        else
                                            self.env.getBuiltinPrototype("Array");
                                        while (arr_proto) |o| {
                                            if (o.properties.get(key)) |v| {
                                                if (self.accessorPart(v, "get")) |getter| {
                                                    const r = callFunctionValue(getter, &[_]Value{}, self.env, arr) catch |err| {
                                                        if (self.env.throw_hit) {
                                                            if (try self.deliverBuiltinThrow()) return;
                                                            return error.Thrown;
                                                        }
                                                        return err;
                                                    };
                                                    self.push(r);
                                                } else if (self.accessorPart(v, "set") != null) {
                                                    self.push(.{ .void = {} });
                                                } else {
                                                    self.push(v);
                                                }
                                                found = true;
                                                break;
                                            }
                                            arr_proto = o.prototype;
                                        }
                                    }
                                    if (!found) self.push(.{ .void = {} });
                                }
                            }
                        } else if (idx == .big_int) {
                            // BigInt index: convert to i64 with precision check.
                            // - Out-of-range / non-integer / negative -> undefined (void).
                            // Per ES2020 ToIndex / ToIntegerOrInfinity semantics.
                            const big = idx.big_int;
                            if (big.eqlZero()) {
                                try self.arrayGetWithExtras(arr.array, arr, 0);
                            } else if (big.toI64()) |i| {
                                if (i < 0) {
                                    self.push(.{ .void = {} });
                                } else {
                                    try self.arrayGetWithExtras(arr.array, arr, @intCast(i));
                                }
                            } else {
                                self.push(.{ .void = {} });
                            }
                        } else {
                            // Integer/float index with negative check.
                            if (idx == .integer and idx.integer < 0) {
                                self.push(.{ .void = {} });
                            } else if (idx == .float and (idx.float < 0.0 or std.math.isNan(idx.float))) {
                                self.push(.{ .void = {} });
                            } else {
                                const i: usize = switch (idx) {
                                    .integer => |n| @intCast(n),
                                    .float => |n| @intFromFloat(n),
                                    else => return error.InvalidIndex,
                                };
                                try self.arrayGetWithExtras(arr.array, arr, i);
                            }
                        }
                    } else if (typedArrayMod.isTypedArray(arr)) {
                        self.push(typedArrayMod.getIndex(arr, idx, self.env));
                    } else if (arr == .js_object) {
                        if (arr.js_object.slotGet("@@type")) |tag| {
                            if (tag == .string and std.mem.eql(u8, tag.string, "Buffer")) {
                                const n: ?usize = switch (idx) {
                                    .integer => |i| if (i >= 0) @intCast(i) else null,
                                    .float => |f| if (f >= 0 and f == @trunc(f)) @intFromFloat(f) else null,
                                    .string => |s| std.fmt.parseInt(usize, s, 10) catch null,
                                    else => null,
                                };
                                const bytes = arr.js_object.slotGet("@@bytes") orelse Value{ .void = {} };
                                if (n != null and bytes == .array and n.? < bytes.array.elements.items.len) {
                                    self.push(bytes.array.elements.items[n.?]);
                                } else {
                                    self.push(.{ .void = {} });
                                }
                                continue;
                            }
                        }
                        if (idx == .symbol) {
                            const prop_name = try std.fmt.allocPrint(self.env.allocator, "@@{s}", .{idx.symbol.property_key});
                            defer self.env.allocator.free(prop_name);
                            // Well-known Symbol.toStringTag tags live in
                            // slots; string keys never fall through to them.
                            if (idx.symbol.id == @intFromEnum(ast.WellKnownSymbol.toStringTag) and !arr.js_object.hasPropertyInChain(prop_name)) {
                                if (arr.js_object.slotChainGet(prop_name)) |v| {
                                    self.push(v);
                                } else {
                                    try self.pushProperty(arr, prop_name);
                                }
                            } else {
                                try self.pushProperty(arr, prop_name);
                            }
                        } else {
                            const key = switch (idx) {
                                .string => |s| s,
                                .integer => |i| blk: {
                                    var buf: [32]u8 = undefined;
                                    const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                                    const owned = try self.env.allocator.dupe(u8, s);
                                    self.env.owned_strings.append(self.env.allocator, owned) catch {};
                                    break :blk owned;
                                },
                                .float => |f| blk: {
                                    const owned = coercion.toStringValue(self.env.allocator, .{ .float = f }) orelse return error.OutOfMemory;
                                    self.env.owned_strings.append(self.env.allocator, owned) catch {};
                                    break :blk owned;
                                },
                                else => return error.InvalidIndex,
                            };
                            try self.pushProperty(arr, key);
                        }
                    } else if (arr == .object) {
                        const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(arr.object));
                        const key: []const u8 = switch (idx) {
                            .string => |s| s,
                            .symbol => |sym| blk: {
                                const k = ast.symbolPropertyName(self.env.allocator, sym.property_key) catch return error.OutOfMemory;
                                self.env.owned_strings.append(self.env.allocator, k) catch {};
                                break :blk k;
                            },
                            else => {
                                self.push(.{ .void = {} });
                                continue;
                            },
                        };
                        if (self.env.isBuiltinPropertyDeleted(bObjPtr.name, key)) {
                            self.push(.{ .void = {} });
                        } else if (std.mem.eql(u8, bObjPtr.name, "RegExp") and self.env.getRegExpLegacyProperty(key) != null) {
                            self.push(self.env.getRegExpLegacyProperty(key).?);
                        } else if (std.mem.eql(u8, key, "name")) {
                            self.push(.{ .string = bObjPtr.name });
                        } else if (std.mem.eql(u8, key, "length") and builtinsTypes.builtinConstructorLength(bObjPtr.name) != null) {
                            self.push(.{ .integer = builtinsTypes.builtinConstructorLength(bObjPtr.name).? });
                        } else if (idx == .symbol and std.mem.eql(u8, key, "@@species") and (std.mem.eql(u8, bObjPtr.name, "Array") or std.mem.eql(u8, bObjPtr.name, "RegExp"))) {
                            self.push(arr);
                        } else if (std.mem.eql(u8, key, "prototype") and self.env.isExplicitBuiltinPrototype(bObjPtr.name)) {
                            self.push(.{ .js_object = self.env.getBuiltinPrototype(bObjPtr.name).? });
                        } else if (bObjPtr.getStaticMethod(key) != null) {
                            self.push(try self.createBuiltinMethodStub(bObjPtr.name, key));
                        } else if (eventEmitterMod.staticProperty(self.env, .{ .object = arr.object }, key)) |prop_val| {
                            self.push(prop_val);
                        } else if (std.mem.eql(u8, key, "@@toStringTag") and idx != .symbol) {
                            self.push(.{ .void = {} });
                        } else if (bObjPtr.getProperty(key)) |prop_val| {
                            self.push(prop_val);
                        } else {
                            self.push(.{ .void = {} });
                        }
                    } else if (arr == .function or arr == .closure) {
                        const fn_node: *ast.Node = switch (arr) {
                            .function => @ptrCast(@alignCast(arr.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        var owned_key: ?[]const u8 = null;
                        defer if (owned_key) |k| self.env.allocator.free(k);
                        const key = switch (idx) {
                            .string => |s| s,
                            .symbol => |sym| blk: {
                                const k = ast.symbolPropertyName(self.env.allocator, sym.property_key) catch return error.OutOfMemory;
                                owned_key = k;
                                break :blk @as([]const u8, k);
                            },
                            .integer => |i| blk: {
                                var buf: [32]u8 = undefined;
                                const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                                const k = try self.env.allocator.dupe(u8, s);
                                owned_key = k;
                                break :blk @as([]const u8, k);
                            },
                            .float => |f| blk: {
                                const k = coercion.toStringValue(self.env.allocator, .{ .float = f }) orelse return error.OutOfMemory;
                                owned_key = k;
                                break :blk @as([]const u8, k);
                            },
                            else => return error.InvalidIndex,
                        };
                        if (self.env.getFunctionProperty(fn_node, key)) |own| {
                            self.push(own);
                        } else if (std.mem.eql(u8, key, "prototype") and fn_node.* == .FunctionDeclaration) {
                            self.push(.{ .js_object = self.env.getFunctionPrototype(fn_node) catch return error.OutOfMemory });
                        } else if (std.mem.eql(u8, key, "name")) {
                            const name = switch (fn_node.*) {
                                .FunctionDeclaration => |f| f.name,
                                .GeneratorDeclaration => |f| f.name,
                                else => "",
                            };
                            self.push(.{ .string = name });
                        } else if (std.mem.eql(u8, key, "length")) {
                            self.push(self.functionLengthValue(fn_node));
                        } else {
                            self.push(.{ .void = {} });
                        }
                    } else if (arr == .string) {
                        if (idx == .symbol) {
                            const prop_name = try ast.symbolPropertyName(self.env.allocator, idx.symbol.property_key);
                            defer self.env.allocator.free(prop_name);
                            if (self.env.getBuiltinPrototype("String")) |proto| {
                                self.push(proto.properties.get(prop_name) orelse .{ .void = {} });
                            } else {
                                self.push(.{ .void = {} });
                            }
                        } else {
                            const n: ?usize = switch (idx) {
                                .integer => |i| if (i >= 0) @intCast(i) else null,
                                .float => |f| if (f >= 0 and f == @trunc(f)) @intFromFloat(f) else null,
                                else => null,
                            };
                            if (n) |i| {
                                if (i < arr.string.len) {
                                    const ch = try self.env.allocator.dupe(u8, arr.string[i .. i + 1]);
                                    self.env.owned_strings.append(self.env.allocator, ch) catch {};
                                    self.push(.{ .string = ch });
                                } else {
                                    self.push(.{ .void = {} });
                                }
                            } else {
                                self.push(.{ .void = {} });
                            }
                        }
                    } else if (arr == .regexp) {
                        if (idx == .symbol) {
                            const prop_name = try ast.symbolPropertyName(self.env.allocator, idx.symbol.property_key);
                            defer self.env.allocator.free(prop_name);
                            const v = regexpMod.getPropertyEnv(self.env, arr.regexp, prop_name) catch |err| {
                                if (self.env.throw_hit) {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return error.Thrown;
                                }
                                return err;
                            };
                            self.push(v);
                        } else {
                            const key: ?[]const u8 = switch (idx) {
                                .string => |s| s,
                                .integer => |i| blk: {
                                    var buf: [32]u8 = undefined;
                                    const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return error.OutOfMemory;
                                    const owned = try self.env.allocator.dupe(u8, s);
                                    self.env.owned_strings.append(self.env.allocator, owned) catch {};
                                    break :blk owned;
                                },
                                .float => |f| blk: {
                                    const owned = coercion.toStringValue(self.env.allocator, .{ .float = f }) orelse return error.OutOfMemory;
                                    self.env.owned_strings.append(self.env.allocator, owned) catch {};
                                    break :blk owned;
                                },
                                else => null,
                            };
                            if (key) |k| {
                                const v = regexpMod.getPropertyEnv(self.env, arr.regexp, k) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                                self.push(v);
                            } else {
                                self.push(.{ .void = {} });
                            }
                        }
                    } else {
                        // Primitive receivers: symbol-keyed prototype methods
                        // resolve through the matching builtin prototype; any
                        // other index is undefined. Never leave the stack
                        // unbalanced here.
                        if (idx == .symbol) {
                            const proto_name: ?[]const u8 = switch (arr) {
                                .integer, .float => "Number",
                                .boolean => "Boolean",
                                .big_int => "BigInt",
                                .symbol => "Symbol",
                                else => null,
                            };
                            if (proto_name) |name| {
                                if (self.env.getBuiltinPrototype(name)) |proto| {
                                    const prop_name = try ast.symbolPropertyName(self.env.allocator, idx.symbol.property_key);
                                    defer self.env.allocator.free(prop_name);
                                    self.push(proto.properties.get(prop_name) orelse .{ .void = {} });
                                } else {
                                    self.push(.{ .void = {} });
                                }
                            } else {
                                self.push(.{ .void = {} });
                            }
                        } else {
                            self.push(.{ .void = {} });
                        }
                    }
                },
                .get_prop => {
                    const ci = self.readU16();
                    const p = self.c.consts.items[ci].string;
                    const obj = self.pop();
                    if (obj == .void or obj == .null) {
                        try self.throwTypeError(p);
                        continue;
                    }
                    if (obj == .array and std.mem.eql(u8, p, "length")) {
                        self.push(.{ .integer = @intCast(obj.array.elements.items.len) });
                    } else if (obj == .array) {
                        if (obj.array.extras) |extras| {
                            if (extras.properties.get(p)) |v| {
                                self.push(v);
                                continue;
                            }
                        }
                        var arr_proto: ?*ast.ObjectValue = if (obj.array.prototype_set)
                            obj.array.prototype
                        else
                            self.env.getBuiltinPrototype("Array");
                        var arr_found = false;
                        while (arr_proto) |o| {
                            if (o.properties.get(p)) |v| {
                                if (self.accessorPart(v, "get")) |getter| {
                                    const r = callFunctionValue(getter, &[_]Value{}, self.env, obj) catch |err| {
                                        if (self.env.throw_hit) {
                                            if (try self.deliverBuiltinThrow()) return;
                                            return error.Thrown;
                                        }
                                        return err;
                                    };
                                    self.push(r);
                                } else if (self.accessorPart(v, "set") != null) {
                                    self.push(.{ .void = {} });
                                } else {
                                    self.push(v);
                                }
                                arr_found = true;
                                break;
                            }
                            arr_proto = o.prototype;
                        }
                        if (!arr_found) self.push(.{ .void = {} });
                    } else if (obj == .string and std.mem.eql(u8, p, "length")) {
                        self.push(.{ .integer = @as(i64, @intCast(runtime.utf16Length(obj.string))) });
                    } else if (typedArrayMod.isManaged(obj)) {
                        if (typedArrayMod.isDetachedAccessor(obj, p)) {
                            try self.throwTypeError(p);
                            continue;
                        }
                        self.push(typedArrayMod.getMember(obj, p));
                    } else if (obj == .iterator or obj == .generator) {
                        self.push(iteratorMod.getMember(self.env, obj, p));
                    } else if (obj == .js_object) {
                        try self.pushProperty(obj, p);
                    } else if (obj == .regexp) {
                        const v = regexpMod.getPropertyEnv(self.env, obj.regexp, p) catch |err| {
                            if (self.env.throw_hit) {
                                if (try self.deliverBuiltinThrow()) continue;
                                return error.Thrown;
                            }
                            return err;
                        };
                        self.push(v);
                    } else if (obj == .symbol) {
                        if (std.mem.eql(u8, p, "description")) {
                            self.push(if (obj.symbol.description_defined) .{ .string = obj.symbol.description } else .{ .void = {} });
                        } else if (std.mem.eql(u8, p, "toString") or std.mem.eql(u8, p, "valueOf")) {
                            if (self.env.getBuiltinPrototype("Symbol")) |proto| {
                                if (proto.properties.get(p)) |method| {
                                    self.push(method);
                                } else {
                                    self.push(.{ .void = {} });
                                }
                            } else {
                                self.push(.{ .void = {} });
                            }
                        } else {
                            self.push(.{ .void = {} });
                        }
                    } else if (obj == .function or obj == .closure) {
                        const fn_node: *ast.Node = switch (obj) {
                            .function => @ptrCast(@alignCast(obj.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        const own = self.env.getFunctionProperty(fn_node, p);
                        const virtual_void = own != null and own.? == .void and
                            (std.mem.eql(u8, p, "name") or std.mem.eql(u8, p, "length"));
                        if (own != null and !virtual_void) {
                            self.push(own.?);
                        } else if (self.env.isFunctionPropertyDeleted(fn_node, p)) {
                            self.push(.{ .void = {} });
                        } else if (std.mem.eql(u8, p, "prototype") and fn_node.* == .FunctionDeclaration) {
                            const proto = self.env.getFunctionPrototype(fn_node) catch unreachable;
                            self.push(.{ .js_object = proto });
                        } else if (std.mem.eql(u8, p, "name")) {
                            self.push(.{ .string = switch (fn_node.*) {
                                .FunctionDeclaration => |f| f.name,
                                .GeneratorDeclaration => |f| f.name,
                                else => "",
                            } });
                        } else if (std.mem.eql(u8, p, "length")) {
                            self.push(self.functionLengthValue(fn_node));
                        } else {
                            var fn_proto: ?*ast.ObjectValue = self.env.getFunctionObjectPrototype(fn_node);
                            var fn_found = false;
                            while (fn_proto) |o| {
                                if (o.properties.get(p)) |v| {
                                    if (self.accessorPart(v, "get")) |getter| {
                                        const r = callFunctionValue(getter, &[_]Value{}, self.env, obj) catch |err| {
                                            if (self.env.throw_hit) {
                                                if (try self.deliverBuiltinThrow()) return;
                                                return error.Thrown;
                                            }
                                            return err;
                                        };
                                        self.push(r);
                                    } else if (self.accessorPart(v, "set") != null) {
                                        self.push(.{ .void = {} });
                                    } else {
                                        self.push(v);
                                    }
                                    fn_found = true;
                                    break;
                                }
                                fn_proto = o.prototype;
                            }
                            if (!fn_found) self.push(.{ .void = {} });
                        }
                    } else if (obj == .object) {
                        const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj.object));
                        if (std.mem.eql(u8, bObjPtr.name, "path") and std.mem.eql(u8, p, "posix")) {
                            self.push(obj);
                        } else if (self.env.isBuiltinPropertyDeleted(bObjPtr.name, p)) {
                            self.push(.{ .void = {} });
                        } else if (std.mem.eql(u8, bObjPtr.name, "RegExp") and self.env.getRegExpLegacyProperty(p) != null) {
                            self.push(self.env.getRegExpLegacyProperty(p).?);
                        } else if (std.mem.eql(u8, p, "name")) {
                            self.push(.{ .string = bObjPtr.name });
                        } else if (std.mem.eql(u8, p, "length") and builtinsTypes.builtinConstructorLength(bObjPtr.name) != null) {
                            self.push(.{ .integer = builtinsTypes.builtinConstructorLength(bObjPtr.name).? });
                        } else if (std.mem.eql(u8, p, "@@species") and (std.mem.eql(u8, bObjPtr.name, "Array") or std.mem.eql(u8, bObjPtr.name, "RegExp"))) {
                            self.push(obj);
                        } else if (std.mem.eql(u8, p, "prototype") and self.env.isExplicitBuiltinPrototype(bObjPtr.name)) {
                            self.push(.{ .js_object = self.env.getBuiltinPrototype(bObjPtr.name).? });
                        } else if (bObjPtr.getStaticMethod(p) != null) {
                            const stub = try self.createBuiltinMethodStub(bObjPtr.name, p);
                            self.push(stub);
                        } else if (eventEmitterMod.staticProperty(self.env, .{ .object = obj.object }, p)) |prop_val| {
                            self.push(prop_val);
                        } else if (bObjPtr.getProperty(p)) |prop_val| {
                            self.push(prop_val);
                        } else {
                            self.push(.{ .void = {} });
                        }
                    } else {
                        try self.pushWrapperProperty(obj, p);
                    }
                },
                .make_object => {
                    // Attach Object.prototype as the chain link so
                    // `obj.toString` / `obj.hasOwnProperty(...)` resolve
                    // via prototype-chain walk in method_call / get_prop.
                    const proto = self.env.objectPrototype();
                    const obj = if (proto) |p|
                        ast.ObjectValue.initWithProto(self.env.allocator, p) catch unreachable
                    else
                        ast.ObjectValue.init(self.env.allocator) catch unreachable;
                    self.env.objects.append(self.env.allocator, obj) catch {};
                    self.push(.{ .js_object = obj });
                },
                .set_prop => {
                    const ci = self.readU16();
                    const p = self.c.consts.items[ci].string;
                    const val = self.pop();
                    const obj = self.pop();
                    if (obj == .function or obj == .closure) {
                        const fn_node: *ast.Node = switch (obj) {
                            .function => @ptrCast(@alignCast(obj.function)),
                            .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                            else => unreachable,
                        };
                        if (!std.mem.eql(u8, p, "name") and !std.mem.eql(u8, p, "length")) {
                            if (std.mem.eql(u8, p, "prototype") and fn_node.* == .FunctionDeclaration and val == .js_object) {
                                self.env.setFunctionPrototype(fn_node, val.js_object) catch return error.OutOfMemory;
                            } else {
                                self.env.setFunctionProperty(fn_node, p, val) catch return error.OutOfMemory;
                            }
                        }
                        self.push(val);
                    } else if (obj == .regexp) {
                        const ok = regexpMod.setPropertyEnv(self.env, obj.regexp, p, val) catch |err| {
                            if (self.env.throw_hit) {
                                if (try self.deliverBuiltinThrow()) continue;
                                return error.Thrown;
                            }
                            return err;
                        };
                        if (!ok and self.env.isStrict()) {
                            try self.throwTypeError(p);
                            continue;
                        }
                        self.push(val);
                    } else if (obj == .array) {
                        if (std.mem.eql(u8, p, "length")) {
                            arraySetLength(self.env, obj.array, val) catch |err| {
                                if (self.env.throw_hit) {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return error.Thrown;
                                }
                                return err;
                            };
                            self.push(val);
                        } else {
                            if (obj.array.extras == null) {
                                const extras = ast.ObjectValue.init(self.env.allocator) catch {
                                    self.push(.{ .void = {} });
                                    continue;
                                };
                                obj.array.extras = extras;
                            }
                            obj.array.extras.?.properties.put(p, val) catch {};
                            self.push(val);
                        }
                    } else if (obj == .object) {
                        _ = eventEmitterMod.setStaticProperty(self.env, obj, p, val);
                        self.push(val);
                    } else if (obj == .js_object) {
                        if (self.findAccessorValue(obj.js_object, p)) |acc| {
                            if (self.accessorPart(acc, "set")) |setter| {
                                var setter_args = [_]Value{val};
                                _ = callFunctionValue(setter, &setter_args, self.env, obj) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                            } else if (self.env.isStrict()) {
                                _ = throwError(self.env, "TypeError", .{ .string = "Cannot set property which has only a getter" });
                                if (try self.deliverBuiltinThrow()) continue;
                            }
                            self.push(val);
                        } else {
                            if (!obj.js_object.extensible and obj.js_object.properties.get(p) == null) {
                                if (self.env.isStrict()) {
                                    _ = throwError(self.env, "TypeError", .{ .string = "Cannot add property to non-extensible object" });
                                    if (try self.deliverBuiltinThrow()) continue;
                                }
                                self.push(val);
                                continue;
                            }
                            if (!canPutProperty(obj.js_object, p)) {
                                if (self.env.isStrict()) {
                                    _ = throwError(self.env, "TypeError", .{ .string = "Cannot assign to read only property" });
                                    if (try self.deliverBuiltinThrow()) continue;
                                }
                                self.push(val);
                                continue;
                            }
                            const attrs = obj.js_object.descriptorOf(p);
                            if (attrs.writable) obj.js_object.properties.put(p, val) catch {};
                            if (self.env.globalObject()) |g| {
                                if (g == obj.js_object) self.env.setGlobalProperty(p, val);
                            }
                            self.push(val);
                        }
                    } else {
                        self.push(.{ .void = {} });
                    }
                },
                .builtin => {
                    const ci = self.readU16();
                    const ac = self.c.code.items[self.ip];
                    self.ip += 1;
                    const name = self.c.consts.items[ci].string;
                    var args = std.ArrayList(Value).initCapacity(self.env.allocator, ac) catch unreachable;
                    defer args.deinit(self.env.allocator);
                    var i: usize = 0;
                    while (i < ac) : (i += 1) {
                        args.insert(self.env.allocator, 0, self.pop()) catch {};
                    }
                    if (self.env.get(name) == null and self.env.getFunction(name) == null and self.env.getBuiltin(name) != null) {
                        const fnPtr = self.env.getBuiltin(name).?;
                        self.env.throw_hit = false;
                        const r = fnPtr(args.items, self.env);
                        if (try self.deliverBuiltinThrow()) continue;
                        switch (r) {
                            .value => |v| self.push(v),
                            .void => self.push(.{ .void = {} }),
                        }
                    } else if (self.env.getFunction(name)) |funcNode| {
                        try self.callFuncNode(funcNode, args);
                    } else if (self.env.get(name)) |val| {
                        // Support first-class functions: var f = add; f(1, 2)
                        if (val == .function) {
                            const r = callFunctionValue(val, args.items, self.env, null) catch {
                                if (try self.deliverBuiltinThrow()) continue;
                                try self.throwTypeError(name);
                                continue;
                            };
                            if (try self.deliverBuiltinThrow()) continue;
                            self.push(r);
                        } else if (val == .closure) {
                            try self.callClosureValue(val, args);
                        } else if (val == .object) {
                            const r = callFunctionValue(val, args.items, self.env, null) catch {
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(.{ .void = {} });
                                continue;
                            };
                            if (try self.deliverBuiltinThrow()) continue;
                            self.push(r);
                        } else if (val == .js_object and blk: {
                            const native = val.js_object.slotGet("@@native") orelse break :blk false;
                            break :blk native == .string and std.mem.eql(u8, native.string, "BuiltinFunction");
                        }) {
                            const r = callFunctionValue(val, args.items, self.env, null) catch {
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(.{ .void = {} });
                                continue;
                            };
                            self.push(r);
                        } else if (val == .js_object and functionMod.isBoundFunction(val.js_object)) {
                            const r = invokeBoundFunction(val.js_object, args.items, self.env) catch Value{ .void = {} };
                            if (try self.deliverBuiltinThrow()) continue;
                            self.push(r);
                        } else if (val == .js_object and symbolMod.isSymbolNamespace(val.js_object)) {
                            const r = symbolMod.SymbolConstructor(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (val == .js_object and objectPrototypeMod.isBuiltinMethod(val) != null) {
                            const r = invokeBuiltinMethodStub(val.js_object, args.items, null, self.env) catch {
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(.{ .void = {} });
                                continue;
                            };
                            if (try self.deliverBuiltinThrow()) continue;
                            self.push(r);
                        } else if (val == .object) {
                            const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(val.object));
                            if ((self.env.getBuiltin(bObjPtr.name) orelse bObjPtr.getMethod("constructor"))) |builtin_fn| {
                                self.env.throw_hit = false;
                                const r = builtin_fn(args.items, self.env);
                                if (try self.deliverBuiltinThrow()) continue;
                                switch (r) {
                                    .value => |v| self.push(v),
                                    .void => self.push(.{ .void = {} }),
                                }
                            } else {
                                try self.throwTypeError(name);
                                continue;
                            }
                        } else {
                            try self.throwTypeError(name);
                            continue;
                        }
                    } else if (self.env.getBuiltinObject(name) != null or std.mem.eql(u8, name, "this")) {
                        try self.throwTypeError(name);
                        continue;
                    } else {
                        if (try self.raiseReference(name)) continue;
                    }
                },
                .method_call => {
                    const ci = self.readU16();
                    const ac = self.c.code.items[self.ip];
                    self.ip += 1;
                    const m = self.c.consts.items[ci].string;
                    if (ac > 0) {
                        var args = std.ArrayList(Value).initCapacity(self.env.allocator, ac) catch unreachable;
                        defer args.deinit(self.env.allocator);
                        var i: usize = 0;
                        while (i < ac) : (i += 1) {
                            args.insert(self.env.allocator, 0, self.pop()) catch {};
                        }
                        const obj = self.pop();
                        if (typedArrayMod.isManaged(obj)) {
                            const maybe = typedArrayMod.callMethod(obj, m, args.items, self.env) catch {
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(.{ .void = {} });
                                continue;
                            };
                            if (maybe) |v| {
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(v);
                            } else {
                                try self.throwTypeError(m);
                                continue;
                            }
                        } else if (obj == .regexp) {
                            if (regexpMod.hasOwn(obj.regexp, m)) {
                                const mv = regexpMod.getPropertyEnv(self.env, obj.regexp, m) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                                if (!runtime.isCallable(mv)) {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                                const r = callFunctionValue(mv, args.items, self.env, obj) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                                continue;
                            }
                            // Subclass/prototype overrides shadow the intrinsic.
                            const mv = regexpMod.getPropertyEnv(self.env, obj.regexp, m) catch |err| {
                                if (self.env.throw_hit) {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return error.Thrown;
                                }
                                return err;
                            };
                            if (runtime.isCallable(mv) and !regexpMod.isBuiltinMethodStub(mv, m)) {
                                const r = callFunctionValue(mv, args.items, self.env, obj) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                                continue;
                            }
                            args.insert(self.env.allocator, 0, obj) catch {};
                            const rObj = self.env.getBuiltinObject("RegExp") orelse {
                                self.push(.{ .void = {} });
                                continue;
                            };
                            const md = rObj.getMethod(m) orelse {
                                if (std.mem.eql(u8, m, "hasOwnProperty") or std.mem.eql(u8, m, "propertyIsEnumerable") or std.mem.eql(u8, m, "valueOf") or std.mem.eql(u8, m, "toString") or std.mem.eql(u8, m, "isPrototypeOf") or std.mem.eql(u8, m, "__defineGetter__") or std.mem.eql(u8, m, "__defineSetter__") or std.mem.eql(u8, m, "__lookupGetter__") or std.mem.eql(u8, m, "__lookupSetter__") or std.mem.eql(u8, m, "toLocaleString")) {
                                    const r = dispatchObjectProtoMethod(m, obj, args.items[1..], self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                    self.push(r);
                                    continue;
                                }
                                self.push(.{ .void = {} });
                                continue;
                            };
                            self.env.throw_hit = false;
                            const r = md(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .array) {
                            args.insert(self.env.allocator, 0, obj) catch {};
                            const bObj = self.env.getBuiltinObject("Array") orelse return error.UndefinedObject;
                            const md = bObj.getMethod(m) orelse {
                                if (std.mem.eql(u8, m, "hasOwnProperty") or std.mem.eql(u8, m, "valueOf") or std.mem.eql(u8, m, "propertyIsEnumerable") or std.mem.eql(u8, m, "toString") or std.mem.eql(u8, m, "isPrototypeOf") or std.mem.eql(u8, m, "__defineGetter__") or std.mem.eql(u8, m, "__defineSetter__") or std.mem.eql(u8, m, "__lookupGetter__") or std.mem.eql(u8, m, "__lookupSetter__")) {
                                    const r = dispatchObjectProtoMethod(m, obj, args.items[1..], self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                    self.push(r);
                                    continue;
                                }
                                // arr.length() etc. — property, not a method
                                try self.throwTypeError(m);
                                continue;
                            };
                            self.env.throw_hit = false;
                            const r = md(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .object) {
                            const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj.object));
                            const md = bObjPtr.getStaticMethod(m) orelse {
                                if (bObjPtr.getProperty(m)) |prop_val| {
                                    if (!runtime.isCallable(prop_val)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            self.env.throw_hit = false;
                            const r = md(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .iterator) {
                            if (std.mem.eql(u8, m, "next")) {
                                const v = obj.iterator.next(self.env.allocator, &self.env.arrays, &self.env.objects);
                                self.push(v);
                            } else {
                                const r = iteratorMod.callMethod(self.env, obj, m, args.items) catch {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    self.push(.{ .void = {} });
                                    continue;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                            }
                        } else if (obj == .js_object) {
                            if (objectPrototypeMod.isBuiltinMethod(obj)) |stub| {
                                if (std.mem.eql(u8, m, "toString")) {
                                    const method_val: Value = stub.slotGet("@@method") orelse Value{ .void = {} };
                                    const method_name: []const u8 = switch (method_val) {
                                        .string => |s| s,
                                        else => "",
                                    };
                                    const text = if (method_name.len > 0)
                                        std.fmt.allocPrint(self.env.allocator, "function {s}() {{ [native code] }}", .{method_name}) catch "function () { [native code] }"
                                    else
                                        "function () { [native code] }";
                                    if (method_name.len > 0) self.env.owned_strings.append(self.env.allocator, text) catch {};
                                    self.push(.{ .string = text });
                                    continue;
                                }
                                if (std.mem.eql(u8, m, "call")) {
                                    const this_arg: Value = if (args.items.len > 0) args.items[0] else .{ .void = {} };
                                    const rest: []Value = if (args.items.len > 1) args.items[1..] else &[_]Value{};
                                    const r = invokeBuiltinMethodStub(stub, rest, this_arg, self.env) catch {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        try self.throwTypeError(m);
                                        continue;
                                    };
                                    self.push(r);
                                    continue;
                                }
                            }
                            if (objectPrototypeMod.isObjectPrototypeMethodStub(obj) != null) {
                                if (std.mem.eql(u8, m, "call")) {
                                    const this_arg: Value = if (args.items.len > 0) args.items[0] else .{ .void = {} };
                                    const rest: []Value = if (args.items.len > 1) args.items[1..] else &[_]Value{};
                                    const r = callFunctionValue(obj, rest, self.env, this_arg) catch {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        try self.throwTypeError(m);
                                        continue;
                                    };
                                    self.push(r);
                                    continue;
                                } else if (std.mem.eql(u8, m, "apply")) {
                                    const this_arg: Value = if (args.items.len > 0) args.items[0] else .{ .void = {} };
                                    var rest = std.ArrayList(Value).initCapacity(self.env.allocator, 0) catch unreachable;
                                    defer rest.deinit(self.env.allocator);
                                    if (args.items.len > 1 and args.items[1] == .array) {
                                        for (args.items[1].array.elements.items) |item| {
                                            rest.append(self.env.allocator, if (item == .hole) .{ .void = {} } else item) catch {};
                                        }
                                    }
                                    const r = callFunctionValue(obj, rest.items, self.env, this_arg) catch {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        try self.throwTypeError(m);
                                        continue;
                                    };
                                    self.push(r);
                                    continue;
                                }
                            }
                            if (self.findAccessorValue(obj.js_object, m)) |acc| {
                                // Accessor property (e.g. Intl bound-format
                                // getters): invoke the getter with the
                                // receiver, then call the resulting value.
                                if (self.accessorPart(acc, "get")) |getter| {
                                    const gv = callFunctionValue(getter, &[_]Value{}, self.env, obj) catch {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        try self.throwTypeError(m);
                                        continue;
                                    };
                                    if (try self.deliverBuiltinThrow()) continue;
                                    const r = callFunctionValue(gv, args.items, self.env, obj) catch {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        try self.throwTypeError(m);
                                        continue;
                                    };
                                    if (try self.deliverBuiltinThrow()) continue;
                                    self.push(r);
                                    continue;
                                }
                            }
                            {
                                // First try prototype chain walk for own/ inherited properties.
                                const found = blk: {
                                    var o: ?*ast.ObjectValue = obj.js_object;
                                    var depth: u8 = 0;
                                    while (o != null) : (depth += 1) {
                                        if (depth > 16) break; // cycle guard
                                        if (o.?.properties.get(m)) |prop_val| break :blk prop_val;
                                        o = o.?.prototype;
                                    }
                                    break :blk null;
                                };
                                if (found) |prop_val| {
                                    // Object.prototype stub dispatch (toString / valueOf /
                                    // hasOwnProperty / etc.) handled natively.
                                    if (objectPrototypeMod.isObjectPrototypeMethodStub(prop_val)) |stub_name| {
                                        const r = dispatchObjectProtoMethod(stub_name, obj, args.items, self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                        self.push(r);
                                    } else if (runtime.isCallable(prop_val)) {
                                        const r = callFunctionValue(prop_val, args.items, self.env, obj) catch |err| {
                                            if (self.env.throw_hit) {
                                                if (try self.deliverBuiltinThrow()) continue;
                                                return error.Thrown;
                                            }
                                            return err;
                                        };
                                        if (try self.deliverBuiltinThrow()) continue;
                                        self.push(r);
                                    } else {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                } else {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                            }
                        } else if (obj == .generator) {
                            if (std.mem.eql(u8, m, "next")) {
                                obj.generator.sent = if (args.items.len > 0) args.items[0] else .{ .void = {} };
                                const r: Value = evaluateGeneratorNext(obj.generator, self.env) catch .{ .void = {} };
                                self.push(r);
                            } else if (std.mem.eql(u8, m, "return")) {
                                var r: Value = .{ .void = {} };
                                // args already on stack before obj
                                const r_val = evaluateGeneratorReturn(obj.generator, self.env, args.items) catch @as(Value, .{ .void = {} });
                                r = r_val;
                                self.push(r);
                            } else if (std.mem.eql(u8, m, "throw")) {
                                const r_val = evaluateGeneratorThrow(obj.generator, self.env, args.items) catch @as(Value, .{ .void = {} });
                                self.push(r_val);
                            } else {
                                const r = iteratorMod.callMethod(self.env, obj, m, args.items) catch {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    self.push(.{ .void = {} });
                                    continue;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                            }
                        } else if (obj == .string) {
                            args.insert(self.env.allocator, 0, obj) catch {};
                            const bObj = self.env.getBuiltinObject("String") orelse return error.UndefinedObject;
                            const md = bObj.getMethod(m) orelse {
                                try self.throwTypeError(m);
                                continue;
                            };
                            self.env.throw_hit = false;
                            const r = md(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .boolean) {
                            args.insert(self.env.allocator, 0, obj) catch {};
                            const bObj = self.env.getBuiltinObject("Boolean") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = bObj.getMethod(m) orelse {
                                if (obj == .boolean) {
                                    if (!runtime.isCallable(obj)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            self.env.throw_hit = false;
                            const r = md(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .integer or obj == .float) {
                            args.insert(self.env.allocator, 0, obj) catch {};
                            const nObj = self.env.getBuiltinObject("Number") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = nObj.getMethod(m) orelse {
                                if (obj == .integer or obj == .float) {
                                    if (!runtime.isCallable(obj)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            self.env.throw_hit = false;
                            const r = md(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .function or obj == .closure) {
                            const fn_node: *ast.Node = switch (obj) {
                                .function => @ptrCast(@alignCast(obj.function)),
                                .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                                else => unreachable,
                            };
                            if (self.env.getFunctionProperty(fn_node, m)) |own| {
                                if (!runtime.isCallable(own)) {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                                const r = try callFunctionValue(own, args.items, self.env, obj);
                                self.push(r);
                            } else if (std.mem.eql(u8, m, "hasOwnProperty") or std.mem.eql(u8, m, "valueOf")) {
                                const r = dispatchObjectProtoMethod(m, obj, args.items, self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                self.push(r);
                            } else if (!try self.callFunctionProtoMethod(obj, fn_node, m, args.items)) {
                                try self.throwTypeError(m);
                                continue;
                            }
                        } else if (obj == .big_int) {
                            args.insert(self.env.allocator, 0, obj) catch {};
                            const bObj = self.env.getBuiltinObject("BigInt") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = bObj.getMethod(m) orelse {
                                if (obj == .big_int) {
                                    if (!runtime.isCallable(obj)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            self.env.throw_hit = false;
                            const r = md(args.items, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else {
                            self.push(.{ .void = {} });
                        }
                    } else {
                        const obj = self.pop();
                        if (typedArrayMod.isManaged(obj)) {
                            const maybe = typedArrayMod.callMethod(obj, m, &.{}, self.env) catch {
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(.{ .void = {} });
                                continue;
                            };
                            if (maybe) |v| {
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(v);
                            } else {
                                try self.throwTypeError(m);
                                continue;
                            }
                        } else if (obj == .regexp) {
                            if (regexpMod.hasOwn(obj.regexp, m)) {
                                const mv = regexpMod.getPropertyEnv(self.env, obj.regexp, m) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                                if (!runtime.isCallable(mv)) {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                                const r = callFunctionValue(mv, &.{}, self.env, obj) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                                continue;
                            }
                            // Subclass/prototype overrides shadow the intrinsic.
                            const mv = regexpMod.getPropertyEnv(self.env, obj.regexp, m) catch |err| {
                                if (self.env.throw_hit) {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return error.Thrown;
                                }
                                return err;
                            };
                            if (runtime.isCallable(mv) and !regexpMod.isBuiltinMethodStub(mv, m)) {
                                const r = callFunctionValue(mv, &.{}, self.env, obj) catch |err| {
                                    if (self.env.throw_hit) {
                                        if (try self.deliverBuiltinThrow()) continue;
                                        return error.Thrown;
                                    }
                                    return err;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                                continue;
                            }
                            const rObj = self.env.getBuiltinObject("RegExp") orelse {
                                self.push(.{ .void = {} });
                                continue;
                            };
                            const md = rObj.getMethod(m) orelse {
                                if (std.mem.eql(u8, m, "hasOwnProperty") or std.mem.eql(u8, m, "propertyIsEnumerable") or std.mem.eql(u8, m, "valueOf") or std.mem.eql(u8, m, "toString") or std.mem.eql(u8, m, "isPrototypeOf") or std.mem.eql(u8, m, "__defineGetter__") or std.mem.eql(u8, m, "__defineSetter__") or std.mem.eql(u8, m, "__lookupGetter__") or std.mem.eql(u8, m, "__lookupSetter__") or std.mem.eql(u8, m, "toLocaleString")) {
                                    const r = dispatchObjectProtoMethod(m, obj, &.{}, self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                    self.push(r);
                                    continue;
                                }
                                self.push(.{ .void = {} });
                                continue;
                            };
                            self.env.throw_hit = false;
                            var one = [_]Value{obj};
                            const r = md(&one, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .generator) {
                            if (std.mem.eql(u8, m, "next")) {
                                obj.generator.sent = .{ .void = {} };
                                const r: Value = evaluateGeneratorNext(obj.generator, self.env) catch .{ .void = {} };
                                self.push(r);
                            } else if (std.mem.eql(u8, m, "return")) {
                                const r_val = evaluateGeneratorReturn(obj.generator, self.env, &.{}) catch @as(Value, .{ .void = {} });
                                self.push(r_val);
                            } else if (std.mem.eql(u8, m, "throw")) {
                                const r_val = evaluateGeneratorThrow(obj.generator, self.env, &.{}) catch @as(Value, .{ .void = {} });
                                self.push(r_val);
                            } else {
                                const r = iteratorMod.callMethod(self.env, obj, m, &.{}) catch {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    self.push(.{ .void = {} });
                                    continue;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                            }
                        } else if (obj == .object) {
                            const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj.object));
                            const md = bObjPtr.getMethod(m) orelse {
                                if (bObjPtr.getProperty(m)) |prop_val| {
                                    if (!runtime.isCallable(prop_val)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            self.env.throw_hit = false;
                            const r = md(&.{}, self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .array) {
                            const bObj = self.env.getBuiltinObject("Array") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = bObj.getMethod(m) orelse {
                                if (std.mem.eql(u8, m, "hasOwnProperty") or std.mem.eql(u8, m, "valueOf") or std.mem.eql(u8, m, "propertyIsEnumerable") or std.mem.eql(u8, m, "toString") or std.mem.eql(u8, m, "isPrototypeOf") or std.mem.eql(u8, m, "__defineGetter__") or std.mem.eql(u8, m, "__defineSetter__") or std.mem.eql(u8, m, "__lookupGetter__") or std.mem.eql(u8, m, "__lookupSetter__")) {
                                    const r = dispatchObjectProtoMethod(m, obj, &.{}, self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                    self.push(r);
                                    continue;
                                }
                                if (std.mem.eql(u8, m, "length")) {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            var tmp = [_]Value{obj};
                            self.env.throw_hit = false;
                            const r = md(tmp[0..], self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .iterator) {
                            if (std.mem.eql(u8, m, "next")) {
                                const v = obj.iterator.next(self.env.allocator, &self.env.arrays, &self.env.objects);
                                self.push(v);
                            } else {
                                const r = iteratorMod.callMethod(self.env, obj, m, &.{}) catch {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    self.push(.{ .void = {} });
                                    continue;
                                };
                                if (try self.deliverBuiltinThrow()) continue;
                                self.push(r);
                            }
                        } else if (obj == .js_object) {
                            {
                                // Resolve through the prototype chain.
                                const found = blk: {
                                    var o: ?*ast.ObjectValue = obj.js_object;
                                    var depth: u8 = 0;
                                    while (o != null) : (depth += 1) {
                                        if (depth > 16) break; // cycle guard
                                        if (o.?.properties.get(m)) |prop_val| break :blk prop_val;
                                        o = o.?.prototype;
                                    }
                                    break :blk null;
                                };
                                if (found) |prop_val| {
                                    if (objectPrototypeMod.isObjectPrototypeMethodStub(prop_val)) |stub_name| {
                                        var empty_args = [_]Value{};
                                        const r = dispatchObjectProtoMethod(stub_name, obj, empty_args[0..], self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                        self.push(r);
                                    } else if (runtime.isCallable(prop_val)) {
                                        // Receiver travels separately; passing it in
                                        // args too would duplicate it for method
                                        // stubs (which prepend the receiver).
                                        var tmp = [_]Value{};
                                        const r = try callFunctionValue(prop_val, tmp[0..], self.env, obj);
                                        self.push(r);
                                    } else {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                } else {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                            }
                        } else if (obj == .string) {
                            const bObj = self.env.getBuiltinObject("String") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = bObj.getMethod(m) orelse {
                                if (std.mem.eql(u8, m, "length")) {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            var tmp = [_]Value{obj};
                            self.env.throw_hit = false;
                            const r = md(tmp[0..], self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .boolean) {
                            const bObj = self.env.getBuiltinObject("Boolean") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = bObj.getMethod(m) orelse {
                                if (obj == .boolean) {
                                    if (!runtime.isCallable(obj)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            var tmp = [_]Value{obj};
                            self.env.throw_hit = false;
                            const r = md(tmp[0..], self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .integer or obj == .float) {
                            const nObj = self.env.getBuiltinObject("Number") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = nObj.getMethod(m) orelse {
                                if (obj == .integer or obj == .float) {
                                    if (!runtime.isCallable(obj)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            var tmp = [_]Value{obj};
                            self.env.throw_hit = false;
                            const r = md(tmp[0..], self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else if (obj == .function or obj == .closure) {
                            const fn_node: *ast.Node = switch (obj) {
                                .function => @ptrCast(@alignCast(obj.function)),
                                .closure => |cl| @ptrCast(@alignCast(cl.func_node)),
                                else => unreachable,
                            };
                            if (std.mem.eql(u8, m, "hasOwnProperty") or std.mem.eql(u8, m, "valueOf")) {
                                const r = dispatchObjectProtoMethod(m, obj, &.{}, self.env) catch |err| {
                                    if (try self.deliverBuiltinThrow()) continue;
                                    return err;
                                };
                                self.push(r);
                            } else if (self.env.getFunctionProperty(fn_node, m)) |own| {
                                if (!runtime.isCallable(own)) {
                                    try self.throwTypeError(m);
                                    continue;
                                }
                                const r = try callFunctionValue(own, &.{}, self.env, obj);
                                self.push(r);
                            } else if (!try self.callFunctionProtoMethod(obj, fn_node, m, &[_]Value{})) {
                                try self.throwTypeError(m);
                                continue;
                            }
                        } else if (obj == .big_int) {
                            const bObj = self.env.getBuiltinObject("BigInt") orelse {
                                self.push(.{ .void = {} });
                                break;
                            };
                            const md = bObj.getMethod(m) orelse {
                                if (obj == .big_int) {
                                    if (!runtime.isCallable(obj)) {
                                        try self.throwTypeError(m);
                                        continue;
                                    }
                                }
                                self.push(.{ .void = {} });
                                break;
                            };
                            var tmp = [_]Value{obj};
                            self.env.throw_hit = false;
                            const r = md(tmp[0..], self.env);
                            if (try self.deliverBuiltinThrow()) continue;
                            switch (r) {
                                .value => |v| self.push(v),
                                .void => self.push(.{ .void = {} }),
                            }
                        } else {
                            self.push(.{ .void = {} });
                        }
                    }
                },
                .eval_node => {
                    const ci = self.readU16();
                    const node = self.c.consts.items[ci].function;
                    const val = evaluate(@as(*ast.Node, @ptrCast(@alignCast(node))), self.env) catch {
                        if (self.env.throw_hit) {
                            if (try self.deliverBuiltinThrow()) continue;
                            return error.Thrown;
                        }
                        self.push(.{ .void = {} });
                        continue;
                    };
                    self.push(val);
                },
                .ret => return,
                .throw_stmt => {
                    const val = self.pop();
                    if (self.exception_handlers.items.len > 0) {
                        const idx = self.exception_handlers.items.len - 1;
                        const handler = self.exception_handlers.orderedRemove(idx);
                        self.sp = handler.sp;
                        self.push(val);
                        self.ip = handler.handler_ip;
                    } else {
                        self.env.throw_hit = true;
                        self.env.throw_value = val;
                        return error.Thrown;
                    }
                },
                .set_handler => {
                    const offset = self.readU16();
                    const handler_ip = self.ip + offset;
                    try self.exception_handlers.append(self.env.allocator, .{ .sp = self.sp, .handler_ip = handler_ip });
                },
                .clear_handler => {
                    if (self.exception_handlers.items.len > 0) {
                        _ = self.exception_handlers.orderedRemove(self.exception_handlers.items.len - 1);
                    }
                },
                .save_error => {
                    self.saved_error = self.pop();
                },
                .typeof_op => {
                    const val = self.pop();
                    const type_str: []const u8 = switch (val) {
                        .integer, .float => "number",
                        .big_int => "bigint",
                        .string => "string",
                        .boolean => "boolean",
                        .void => "undefined",
                        .null => "object",
                        .array => "object",
                        .js_object => if (objectPrototypeMod.isObjectPrototypeMethodStub(val) != null or runtime.isCallable(val)) "function" else "object",
                        .function, .closure, .generator => "function",
                        .object => |obj| blk: {
                            const bObjPtr: *const builtinsTypes.BuiltinObjectImpl = @ptrCast(@alignCast(obj));
                            // Constructors have a registered prototype; namespace
                            // objects (Math, JSON, console, path, …) do not.
                            if (std.mem.eql(u8, bObjPtr.name, "Proxy") or self.env.isExplicitBuiltinPrototype(bObjPtr.name)) break :blk "function";
                            break :blk "object";
                        },
                        .symbol => "symbol",
                        .iterator => "object",
                        .hole => "undefined",
                        .array_iterator => "object",
                        .regexp => "object",
                    };
                    self.push(.{ .string = type_str });
                },
                .throw_rethrow => {
                    if (self.saved_error) |err| {
                        self.saved_error = null;
                        if (self.exception_handlers.items.len > 0) {
                            const idx = self.exception_handlers.items.len - 1;
                            const handler = self.exception_handlers.orderedRemove(idx);
                            self.sp = handler.sp;
                            self.push(err);
                            self.ip = handler.handler_ip;
                        } else {
                            self.env.throw_hit = true;
                            self.env.throw_value = err;
                            return error.Thrown;
                        }
                    }
                },
                .call => {
                    const ac = self.c.code.items[self.ip];
                    self.ip += 1;
                    _ = ac;
                    _ = self.pop(); // placeholder2 — function calls handled via builtin fallback
                },
                .make_closure => try self.makeClosure(),
                .enter_loop_scope => try self.enterLoopScope(),
                .next_loop_scope => try self.nextLoopScope(),
                .exit_loop_scope => {
                    if (self.env.outer) |outer| self.env = outer;
                },
                .get_iterator => {
                    const val = self.pop();
                    switch (val) {
                        .array => |arr| {
                            const iter = try ast.ArrayIterator.initValues(self.env.allocator, arr);
                            try self.env.iterators.append(self.env.allocator, iter);
                            self.push(.{ .iterator = iter });
                        },
                        .iterator => |iter| {
                            self.push(.{ .iterator = iter });
                        },
                        .generator => |gen| {
                            self.push(.{ .generator = gen });
                        },
                        .string => |s| {
                            // For strings, create a simple index-based iterator using a js_object with state
                            const obj = ast.ObjectValue.init(self.env.allocator) catch unreachable;
                            self.env.objects.append(self.env.allocator, obj) catch {};
                            obj.slotSet("@@type", .{ .string = "StringIterator" }) catch {};
                            obj.properties.put("str", val) catch {};
                            obj.properties.put("index", .{ .integer = 0 }) catch {};
                            obj.properties.put("length", .{ .integer = @intCast(s.len) }) catch {};
                            self.push(.{ .js_object = obj });
                        },
                        .js_object => |obj| {
                            if (typedArrayMod.isTypedArray(val)) {
                                const iter_val = typedArrayMod.callMethod(val, "values", &.{}, self.env) catch null;
                                self.push(iter_val orelse .{ .void = {} });
                            } else if (obj.properties.get("@@iterator")) |iter_fn| {
                                const res = callFunctionValue(iter_fn, &[_]Value{}, self.env, .{ .js_object = obj }) catch Value{ .void = {} };
                                self.push(res);
                            } else {
                                self.push(.{ .void = {} });
                            }
                        },
                        else => {
                            // For other types, try to create an array iterator if it has .array property
                            self.push(.{ .void = {} });
                        },
                    }
                },
                .iterator_next => {
                    // Pops iterator from stack, gets next value, pushes value + done(bool)
                    const iter_val = self.pop();
                    switch (iter_val) {
                        .iterator => |iter| {
                            const result = iter.next(self.env.allocator, &self.env.arrays, &self.env.objects);
                            // result is a js_object with {value, done} properties
                            if (result == .js_object) {
                                const done_val: Value = result.js_object.properties.get("done") orelse .{ .boolean = true };
                                const value_val: Value = result.js_object.properties.get("value") orelse .{ .void = {} };
                                self.push(value_val);
                                self.push(done_val);
                            } else {
                                self.push(.{ .void = {} });
                                self.push(.{ .boolean = true });
                            }
                        },
                        .generator => |gen| {
                            const result: Value = evaluateGeneratorNext(gen, self.env) catch .{ .void = {} };
                            // evaluateGeneratorNext returns:
                            //  - raw value on yield (e.g. .integer = 1)
                            //  - .js_object{value, done} when generator is exhausted or returns
                            //  - .void on error
                            if (result == .js_object) {
                                // Done or returned — extract value and done from the wrapper
                                const done_val: Value = result.js_object.properties.get("done") orelse .{ .boolean = true };
                                const value_val: Value = result.js_object.properties.get("value") orelse .{ .void = {} };
                                self.push(value_val);
                                self.push(done_val);
                            } else if (result == .void) {
                                self.push(.{ .void = {} });
                                self.push(.{ .boolean = true });
                            } else {
                                // Yielded value — not done
                                self.push(result);
                                self.push(.{ .boolean = false });
                            }
                        },
                        .js_object => |obj| {
                            // StringIterator: custom iterator for strings
                            const type_tag = obj.slotGet("@@type");
                            if (obj.properties.get("next")) |next_fn| {
                                const res = callFunctionValue(next_fn, &[_]Value{}, self.env, .{ .js_object = obj }) catch Value{ .void = {} };
                                if (res == .js_object) {
                                    const value_val: Value = res.js_object.properties.get("value") orelse .{ .void = {} };
                                    const done_val: Value = res.js_object.properties.get("done") orelse .{ .boolean = true };
                                    self.push(value_val);
                                    self.push(done_val);
                                } else {
                                    self.push(.{ .void = {} });
                                    self.push(.{ .boolean = true });
                                }
                            } else if (type_tag != null and type_tag.? == .string and std.mem.eql(u8, type_tag.?.string, "StringIterator")) {
                                const idx_val: Value = obj.properties.get("index") orelse .{ .integer = 0 };
                                const str_val: Value = obj.properties.get("str") orelse .{ .string = "" };
                                const idx: i64 = switch (idx_val) {
                                    .integer => |i| i,
                                    else => 0,
                                };
                                const s: []const u8 = switch (str_val) {
                                    .string => |s| s,
                                    else => "",
                                };
                                if (idx < 0 or @as(usize, @intCast(idx)) >= s.len) {
                                    self.push(.{ .void = {} });
                                    self.push(.{ .boolean = true });
                                } else {
                                    // Get the character at this byte position
                                    const byte_idx: usize = @intCast(idx);
                                    const char_len = std.unicode.utf8ByteSequenceLength(s[byte_idx]) catch 1;
                                    const end = @min(byte_idx + char_len, s.len);
                                    const char_str = try self.env.allocator.dupe(u8, s[byte_idx..end]);
                                    self.env.owned_strings.append(self.env.allocator, char_str) catch {};
                                    obj.properties.put("index", .{ .integer = idx + @as(i64, @intCast(char_len)) }) catch {};
                                    self.push(.{ .string = char_str });
                                    self.push(.{ .boolean = false });
                                }
                            } else if (type_tag != null and type_tag.? == .string and std.mem.eql(u8, type_tag.?.string, "ForInIterator")) {
                                const idx_val: Value = obj.properties.get("index") orelse .{ .integer = 0 };
                                const keys_val: Value = obj.properties.get("keys") orelse .{ .void = {} };
                                const idx: i64 = switch (idx_val) {
                                    .integer => |i| i,
                                    else => 0,
                                };
                                if (keys_val != .array) {
                                    self.push(.{ .void = {} });
                                    self.push(.{ .boolean = true });
                                } else {
                                    const keys = keys_val.array;
                                    if (idx < 0 or @as(usize, @intCast(idx)) >= keys.elements.items.len) {
                                        self.push(.{ .void = {} });
                                        self.push(.{ .boolean = true });
                                    } else {
                                        const key = keys.elements.items[@intCast(idx)];
                                        obj.properties.put("index", .{ .integer = idx + 1 }) catch {};
                                        self.push(key);
                                        self.push(.{ .boolean = false });
                                    }
                                }
                            } else {
                                self.push(.{ .void = {} });
                                self.push(.{ .boolean = true });
                            }
                        },
                        else => {
                            self.push(.{ .void = {} });
                            self.push(.{ .boolean = true });
                        },
                    }
                },
                .get_for_in_keys => {
                    const val = self.pop();
                    var keys_arr = ast.ArrayObject.init(self.env.allocator) catch unreachable;
                    switch (val) {
                        .js_object => |obj| {
                            if (typedArrayMod.isTypedArray(val)) {
                                typedArrayMod.appendForInKeys(val, self.env, keys_arr);
                            } else {
                                // ES [[OwnPropertyKeys]] order: integer keys ascending,
                                // then string keys in insertion order. getForInKeys also
                                // registers the array in env.arrays.
                                keys_arr.deinit();
                                keys_arr = obj.getForInKeys(self.env.allocator, &self.env.arrays) catch return error.OutOfMemory;
                            }
                        },
                        .array => |arr| {
                            // Present indices plus enumerable extras
                            // properties (exec results: index/input/groups).
                            keys_arr.deinit();
                            keys_arr = arr.collectForInKeys(self.env.allocator, &self.env.arrays, &self.env.owned_strings) catch return error.OutOfMemory;
                        },
                        .string => |s| {
                            var i: usize = 0;
                            while (i < s.len) {
                                var buf: [32]u8 = undefined;
                                const key_slice = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break;
                                const key_str = try self.env.allocator.dupe(u8, key_slice);
                                self.env.owned_strings.append(self.env.allocator, key_str) catch {};
                                keys_arr.elements.append(keys_arr.allocator, .{ .string = key_str }) catch {};
                                i += 1;
                            }
                        },
                        .integer => |n| {
                            var repr: [32]u8 = undefined;
                            const str = std.fmt.bufPrint(&repr, "{d}", .{n}) catch "";
                            var i: usize = 0;
                            while (i < str.len) {
                                var buf: [4]u8 = undefined;
                                const key_slice = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break;
                                const key_str = try self.env.allocator.dupe(u8, key_slice);
                                self.env.owned_strings.append(self.env.allocator, key_str) catch {};
                                keys_arr.elements.append(keys_arr.allocator, .{ .string = key_str }) catch {};
                                i += 1;
                            }
                        },
                        .float => |n| {
                            var repr: [64]u8 = undefined;
                            const str = std.fmt.bufPrint(&repr, "{d}", .{n}) catch "";
                            var i: usize = 0;
                            while (i < str.len) {
                                var buf: [4]u8 = undefined;
                                const key_slice = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break;
                                const key_str = try self.env.allocator.dupe(u8, key_slice);
                                self.env.owned_strings.append(self.env.allocator, key_str) catch {};
                                keys_arr.elements.append(keys_arr.allocator, .{ .string = key_str }) catch {};
                                i += 1;
                            }
                        },
                        else => {},
                    }
                    if (val != .js_object and val != .array) {
                        self.env.arrays.append(self.env.allocator, keys_arr) catch {};
                    }
                    // Create ForInIterator js_object with keys + index
                    const for_in_obj = ast.ObjectValue.init(self.env.allocator) catch unreachable;
                    self.env.objects.append(self.env.allocator, for_in_obj) catch {};
                    for_in_obj.slotSet("@@type", .{ .string = "ForInIterator" }) catch {};
                    for_in_obj.properties.put("keys", .{ .array = keys_arr }) catch {};
                    for_in_obj.properties.put("index", .{ .integer = 0 }) catch {};
                    self.push(.{ .js_object = for_in_obj });
                },
            }
        }
    }
};

fn truthy(v: Value) bool {
    return switch (v) {
        .boolean => |b| b,
        .float => |f| f != 0.0 and !std.math.isNan(f),
        .integer => |i| i != 0,
        .big_int => |b| !b.eqlZero(),
        .string => |s| s.len > 0,
        .void, .null, .hole => false,
        else => true,
    };
}
/// ECMAScript ToNumber for VM arithmetic and relational comparison.
/// undefined (and array holes) coerce to NaN, null to +0, booleans to 0/1,
/// strings to their decimal literal ("" -> 0). Objects/arrays keep the legacy
/// 0 fallback; full ToPrimitive lives in the builtin layer.
fn toNumber(v: Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .boolean => |b| if (b) 1.0 else 0.0,
        .null => 0.0,
        .void, .hole => std.math.nan(f64),
        .string => |s| stringToNumber(s),
        .big_int => |b| if (b.toI64()) |i| @floatFromInt(i) else 0.0,
        .js_object => coercion.dateTimestamp(v) orelse 0.0,
        else => 0.0,
    };
}

/// ToNumber for arithmetic, including Array ToPrimitive (join).
fn toNumberWithAlloc(v: Value, allocator: std.mem.Allocator) f64 {
    if (v != .array) return toNumber(v);
    const primitive = coercion.toPrimitiveString(allocator, v) orelse return std.math.nan(f64);
    defer allocator.free(primitive);
    return stringToNumber(primitive);
}

/// Reading a hole yields undefined, like a missing element (ES ArrayGet).

fn stringToNumber(s: []const u8) f64 {
    const trimmed = std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
    if (trimmed.len == 0) return 0.0;
    if (std.ascii.eqlIgnoreCase(trimmed, "Infinity")) return std.math.inf(f64);
    if (std.ascii.eqlIgnoreCase(trimmed, "-Infinity")) return -std.math.inf(f64);
    if (std.ascii.eqlIgnoreCase(trimmed, "+Infinity")) return std.math.inf(f64);

    var body = trimmed;
    const signed = body.len > 0 and (body[0] == '+' or body[0] == '-');
    if (signed) body = body[1..];

    // Hex/binary/octal literals are unsigned in ECMAScript: "-0x10" is NaN.
    if (body.len > 2 and body[0] == '0') {
        const radix: u8 = switch (body[1]) {
            'x', 'X' => 16,
            'b', 'B' => 2,
            'o', 'O' => 8,
            else => 0,
        };
        if (radix != 0) {
            if (signed) return std.math.nan(f64);
            const parsed = std.fmt.parseInt(u64, body[2..], radix) catch return std.math.nan(f64);
            return @floatFromInt(parsed);
        }
    }

    return std.fmt.parseFloat(f64, trimmed) catch std.math.nan(f64);
}
fn toInt(v: Value) i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| satI64Vm(f),
        else => 0,
    };
}

fn satI64Vm(f: f64) i64 {
    if (std.math.isNan(f)) return 0;
    if (f >= 9223372036854775807.0) return std.math.maxInt(i64);
    if (f <= -9223372036854775808.0) return std.math.minInt(i64);
    return @intFromFloat(f);
}

/// ES ToInt32 for the VM bit operators.
fn vmToInt32(v: Value) i64 {
    const f: f64 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |x| x,
        else => return 0,
    };
    if (std.math.isNan(f) or std.math.isInf(f)) return 0;
    const m = @mod(@trunc(f), 4294967296.0);
    const u: u64 = @intFromFloat(if (m >= 0) m else m + 4294967296.0);
    return @as(i64, @as(i32, @bitCast(@as(u32, @intCast(u)))));
}

/// Convert an arbitrary Value to a *BigIntValue for arithmetic purposes.
/// If the value is already a big_int, it's used as-is.
/// If it's an integer or float (the latter only when it fits in i64), it's
/// promoted. Otherwise returns null.
fn vmCoerceBigInt(allocator: std.mem.Allocator, bigints_list: *std.ArrayList(*ast.BigIntValue), v: Value) !?*ast.BigIntValue {
    switch (v) {
        .big_int => |b| return b,
        .integer => |i| {
            const tmp = ast.BigIntValue.fromString(allocator, "0") catch return null;
            bigints_list.append(allocator, tmp) catch {};
            tmp.value.set(i) catch return null;
            return tmp;
        },
        .float => |f| {
            if (std.math.isNan(f) or f < @as(f64, @floatFromInt(std.math.minInt(i64))) or f > @as(f64, @floatFromInt(std.math.maxInt(i64)))) {
                return null;
            }
            const i: i64 = @intFromFloat(f);
            const tmp = ast.BigIntValue.fromString(allocator, "0") catch return null;
            bigints_list.append(allocator, tmp) catch {};
            tmp.value.set(i) catch return null;
            return tmp;
        },
        else => return null,
    }
}

/// BigInt-aware arithmetic for VM. Returns a value to push on the stack.
/// Only handles cases where at least one operand is big_int; otherwise
/// would have been caught by the caller.
fn vmNegateBigInt(allocator: std.mem.Allocator, bigints_list: *std.ArrayList(*ast.BigIntValue), value: *ast.BigIntValue) Value {
    const result = ast.BigIntValue.init(allocator) catch return .void;
    bigints_list.append(allocator, result) catch {};
    result.value.copy(value.value.toConst()) catch return .void;
    result.value.negate();
    return .{ .big_int = result };
}

fn vmBigIntArith(allocator: std.mem.Allocator, bigints_list: *std.ArrayList(*ast.BigIntValue), op: Op, a: Value, b: Value) Value {
    const la = vmCoerceBigInt(allocator, bigints_list, a) catch return .void;
    const ra = vmCoerceBigInt(allocator, bigints_list, b) catch return .void;
    const lb = la orelse return .void;
    const rb = ra orelse return .void;

    const result = ast.BigIntValue.init(allocator) catch return .void;
    bigints_list.append(allocator, result) catch {};

    switch (op) {
        .add => {
            // result = lb + rb
            result.value.add(&lb.value, &rb.value) catch return .void;
        },
        .sub => {
            // result = lb - rb
            result.value.sub(&lb.value, &rb.value) catch return .void;
        },
        .mul => {
            // result = lb * rb
            result.value.mul(&lb.value, &rb.value) catch return .void;
        },
        .div => {
            // result = lb / rb (floor div)
            result.value.divFloor(&result.value, &lb.value, &rb.value) catch return .void;
        },
        .mod_ => {
            // Use a temp q for the quotient (we only want the remainder).
            var q = ast.BigIntValue.init(allocator) catch return .void;
            bigints_list.append(allocator, q) catch {};
            q.value.divFloor(&result.value, &lb.value, &rb.value) catch return .void;
        },
        else => return .void,
    }
    return .{ .big_int = result };
}
/// Try to coerce a Number (integer/float) into a `*BigIntValue` when the value
/// is integer-exact and fits in i64. Returns null otherwise.
fn vmCoerceNumberToBigInt(allocator: std.mem.Allocator, bigints_list: *std.ArrayList(*ast.BigIntValue), v: Value) !?*ast.BigIntValue {
    switch (v) {
        .integer => |i| {
            const tmp = ast.BigIntValue.fromString(allocator, "0") catch return null;
            bigints_list.append(allocator, tmp) catch {};
            tmp.value.set(i) catch return null;
            return tmp;
        },
        .float => |f| {
            if (std.math.isNan(f)) return null;
            if (f < @as(f64, @floatFromInt(std.math.minInt(i64))) or f > @as(f64, @floatFromInt(std.math.maxInt(i64)))) return null;
            const i: i64 = @intFromFloat(f);
            if (@as(f64, @floatFromInt(i)) != f) return null;
            const tmp = ast.BigIntValue.fromString(allocator, "0") catch return null;
            bigints_list.append(allocator, tmp) catch {};
            tmp.value.set(i) catch return null;
            return tmp;
        },
        else => return null,
    }
}

/// Strict equality (`===`) — same type, same value. NaN never equal.
fn valStrictEq(l: Value, r: Value) bool {
    return switch (l) {
        .integer => |li| switch (r) {
            .integer => |ri| li == ri,
            .float => |rf| @as(f64, @floatFromInt(li)) == rf,
            else => false,
        },
        .float => |lf| switch (r) {
            .float => |rf| lf == rf,
            .integer => |ri| lf == @as(f64, @floatFromInt(ri)),
            else => false,
        },
        .big_int => |lb| switch (r) {
            .big_int => |rb| lb.compare(rb) == .eq,
            else => false,
        },
        .string => |ls| switch (r) {
            .string => |rs| std.mem.eql(u8, ls, rs),
            else => false,
        },
        .boolean => |lb| switch (r) {
            .boolean => |rb| lb == rb,
            else => false,
        },
        .void => r == .void,
        .null => r == .null,
        .hole => r == .void,
        .symbol => |ls| switch (r) {
            .symbol => |rs| ls.id == rs.id,
            else => false,
        },
        .array => |la| switch (r) {
            .array => |ra| la == ra,
            else => false,
        },
        .object => |lo| switch (r) {
            .object => |ro| lo == ro,
            else => false,
        },
        .function => |lf| switch (r) {
            .function => |rf| lf == rf,
            .closure => |rc| lf == rc.func_node,
            else => false,
        },
        .closure => |lc| switch (r) {
            .closure => |rc| lc == rc,
            .function => |rf| lc.func_node == rf,
            else => false,
        },
        .js_object => |lo| switch (r) {
            .js_object => |ro| lo == ro,
            else => false,
        },
        .regexp => |lo| switch (r) {
            .regexp => |ro| lo == ro,
            else => false,
        },
        .iterator => |lo| switch (r) {
            .iterator => |ro| lo == ro,
            else => false,
        },
        .array_iterator => |lo| switch (r) {
            .array_iterator => |ro| lo == ro,
            else => false,
        },
        .generator => |lg| switch (r) {
            .generator => |rg| lg == rg,
            else => false,
        },
    };
}

/// Loose equality (`==`) — ECMAScript 7.2.14 IsLooselyEqual.
fn valEq(allocator: std.mem.Allocator, bigints_list: *std.ArrayList(*ast.BigIntValue), l: Value, r: Value) bool {
    // Step 1: same type → strict comparison.
    if (std.meta.activeTag(l) == std.meta.activeTag(r)) {
        return switch (l) {
            .big_int => |lb| switch (r) {
                .big_int => |rb| lb.compare(rb) == .eq,
                else => unreachable,
            },
            .integer => |li| switch (r) {
                .integer => |ri| li == ri,
                else => unreachable,
            },
            .float => |lf| switch (r) {
                .float => |rf| lf == rf,
                else => unreachable,
            },
            .string => |ls| switch (r) {
                .string => |rs| std.mem.eql(u8, ls, rs),
                else => unreachable,
            },
            .boolean => |lb| switch (r) {
                .boolean => |rb| lb == rb,
                else => unreachable,
            },
            .void, .null, .hole => true,
            else => valStrictEq(l, r),
        };
    }

    // Number <-> Number: integer/float are the same JS Number type.
    if ((l == .integer or l == .float) and (r == .integer or r == .float)) {
        return toNumber(l) == toNumber(r);
    }

    // Step 2/3: null == undefined (and vice-versa).
    if ((l == .null and r == .void) or (l == .void and r == .null)) return true;

    // null/undefined vs anything else → false.
    if (l == .null or l == .void or r == .null or r == .void) return false;

    // Step 4/5: Boolean ↔ anything → coerce boolean to number and recurse.
    // Runs before the BigInt cases: coerceNumberToBigInt rejects booleans,
    // but == coerces them to 0/1 first.
    {
        const bool_side: ?Value = if (l == .boolean) l else if (r == .boolean) r else null;
        if (bool_side != null) {
            const other = if (l == .boolean) r else l;
            const as_num: Value = .{ .integer = if (bool_side.?.boolean) @as(i64, 1) else @as(i64, 0) };
            return valEq(allocator, bigints_list, as_num, other);
        }
    }

    // Step 10: Object <-> primitive -> ToPrimitive(default), then recurse.
    {
        const l_obj = coercion.isObjectLike(l);
        const r_obj = coercion.isObjectLike(r);
        if (l_obj != r_obj) {
            const obj_side = if (l_obj) l else r;
            const other = if (l_obj) r else l;
            if (coercion.toPrimitiveString(allocator, obj_side)) |prim| {
                defer allocator.free(prim);
                return valEq(allocator, bigints_list, .{ .string = prim }, other);
            }
        }
    }

    // Step 6: BigInt ↔ String → StringToBigInt (integer literal syntax only;
    // "1.0", "1e2" or "1n" parse to no value and compare false).
    {
        const big_side: ?Value = if (l == .big_int) l else if (r == .big_int) r else null;
        const str_side: ?Value = if (l == .string) l else if (r == .string) r else null;
        if (big_side != null and str_side != null) {
            const parsed = ast.BigIntValue.fromString(allocator, str_side.?.string) catch return false;
            bigints_list.append(allocator, parsed) catch {};
            return big_side.?.big_int.compare(parsed) == .eq;
        }
    }

    // Step 7: Number (integer/float) ↔ String → coerce string to number.
    {
        const str_side: ?Value = if (l == .string) l else if (r == .string) r else null;
        if (str_side != null) {
            const num_side = if (l == .string) r else l;
            const parsed = coercion.stringToNumber(str_side.?.string);
            return switch (num_side) {
                .integer => |i| parsed == @as(f64, @floatFromInt(i)),
                .float => |f| parsed == f,
                else => false,
            };
        }
    }

    // Step 8: BigInt ↔ Number → coerce number to BigInt if integer-exact.
    {
        const big_side: ?Value = if (l == .big_int) l else if (r == .big_int) r else null;
        if (big_side != null) {
            const num_side = if (l == .big_int) r else l;
            if (num_side != .integer and num_side != .float) return false;
            const coerced = vmCoerceNumberToBigInt(allocator, bigints_list, num_side) catch return false;
            const other = coerced orelse return false;
            return big_side.?.big_int.compare(other) == .eq;
        }
    }

    // Step 11/12: Object ↔ primitive → ToPrimitive not implemented yet.
    return false;
}
/// Like `valToStr`, but BigInt values lose their `n` suffix, as required by
/// ECMAScript `ToString` for string concatenation.
fn valToStrConcat(a: std.mem.Allocator, buf: *std.ArrayList(u8), v: Value) void {
    if (v == .big_int) {
        const digits = v.big_int.toString(a) catch return;
        defer a.free(digits);
        buf.appendSlice(a, digits) catch {};
        return;
    }
    valToStr(a, buf, v);
}

fn valToStr(a: std.mem.Allocator, buf: *std.ArrayList(u8), v: Value) void {
    switch (v) {
        .string => |s| buf.appendSlice(a, s) catch {},
        .integer => |i| {
            var tmp: [32]u8 = undefined;
            const w = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch unreachable;
            buf.appendSlice(a, tmp[0..w.len]) catch {};
        },
        .float => |f| {
            coercion.appendNumber(a, buf, f) catch {};
        },
        .big_int => |b| {
            const digits = b.toString(a) catch return;
            defer a.free(digits);
            buf.appendSlice(a, digits) catch {};
            buf.appendSlice(a, "n") catch {};
        },
        .boolean => |b| buf.appendSlice(a, if (b) "true" else "false") catch {},
        .void => buf.appendSlice(a, "undefined") catch {},
        .null => buf.appendSlice(a, "null") catch {},
        .hole => buf.appendSlice(a, "undefined") catch {},
        .regexp => |re| {
            buf.append(a, '/') catch {};
            buf.appendSlice(a, re.pattern) catch {};
            buf.append(a, '/') catch {};
            const flags = [_]struct { on: bool, ch: u8 }{
                .{ .on = re.has_indices, .ch = 'd' },
                .{ .on = re.global, .ch = 'g' },
                .{ .on = re.ignore_case, .ch = 'i' },
                .{ .on = re.multiline, .ch = 'm' },
                .{ .on = re.dot_all, .ch = 's' },
                .{ .on = re.unicode, .ch = 'u' },
                .{ .on = re.unicode_sets, .ch = 'v' },
                .{ .on = re.sticky, .ch = 'y' },
            };
            for (flags) |flag| {
                if (flag.on) buf.append(a, flag.ch) catch {};
            }
        },
        else => buf.appendSlice(a, "[object]") catch {},
    }
}
fn getFloatValue(node: *ast.Node) ?f64 {
    return switch (node.*) {
        .FloatLiteral => |v| v.value,
        .IntegerLiteral => |v| @floatFromInt(v.value),
        .BigIntLiteral => null,
        else => null,
    };
}

test "VM throws TypeError for Map.size()" {
    const allocator = std.testing.allocator;
    const Lexer = @import("lexer.zig").Lexer;
    const Parser = @import("parser.zig").Parser;

    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    var lexer = Lexer.init("const m = new Map(); m.set(\"a\", 1); m.size();");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const statements = try parser.parseProgram();

    var chunk = Chunk.init(allocator);
    defer chunk.deinit();
    var compiler = Compiler.init(&env_);
    compiler.compile(statements, &chunk);
    if (compiler.compile_error) |err| {
        compiler.deinit();
        std.debug.print("Compile error: {s}\n", .{err});
        return error.CompileError;
    }

    var vm = VM.init(&env_);
    defer vm.deinit();
    vm.compiled_chunks = compiler.compiled_chunks;
    compiler.compiled_chunks = std.StringHashMap(*Chunk).init(allocator);
    compiler.deinit();

    try std.testing.expectError(error.Thrown, vm.interpret(&chunk));
}

test "VM throws TypeError for Set.size()" {
    const allocator = std.testing.allocator;
    const Lexer = @import("lexer.zig").Lexer;
    const Parser = @import("parser.zig").Parser;

    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    var lexer = Lexer.init("const s = new Set(); s.add(1); s.size();");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const statements = try parser.parseProgram();

    var chunk = Chunk.init(allocator);
    defer chunk.deinit();
    var compiler = Compiler.init(&env_);
    compiler.compile(statements, &chunk);
    if (compiler.compile_error) |err| {
        compiler.deinit();
        std.debug.print("Compile error: {s}\n", .{err});
        return error.CompileError;
    }

    var vm = VM.init(&env_);
    defer vm.deinit();
    vm.compiled_chunks = compiler.compiled_chunks;
    compiler.compiled_chunks = std.StringHashMap(*Chunk).init(allocator);
    compiler.deinit();

    try std.testing.expectError(error.Thrown, vm.interpret(&chunk));
}

test "VM throws TypeError for Array.length()" {
    const allocator = std.testing.allocator;
    const Lexer = @import("lexer.zig").Lexer;
    const Parser = @import("parser.zig").Parser;

    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    var lexer = Lexer.init("const arr = [1, 2, 3]; arr.length();");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const statements = try parser.parseProgram();

    var chunk = Chunk.init(allocator);
    defer chunk.deinit();
    var compiler = Compiler.init(&env_);
    compiler.compile(statements, &chunk);
    if (compiler.compile_error) |err| {
        compiler.deinit();
        std.debug.print("Compile error: {s}\n", .{err});
        return error.CompileError;
    }

    var vm = VM.init(&env_);
    defer vm.deinit();
    vm.compiled_chunks = compiler.compiled_chunks;
    compiler.compiled_chunks = std.StringHashMap(*Chunk).init(allocator);
    compiler.deinit();

    try std.testing.expectError(error.Thrown, vm.interpret(&chunk));
}

test "VM throws TypeError for String.length()" {
    const allocator = std.testing.allocator;
    const Lexer = @import("lexer.zig").Lexer;
    const Parser = @import("parser.zig").Parser;

    var env_ = try Environment.init(allocator, null);
    defer env_.deinit();

    var lexer = Lexer.init("const str = \"hi\"; str.length();");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const statements = try parser.parseProgram();

    var chunk = Chunk.init(allocator);
    defer chunk.deinit();
    var compiler = Compiler.init(&env_);
    compiler.compile(statements, &chunk);
    if (compiler.compile_error) |err| {
        compiler.deinit();
        std.debug.print("Compile error: {s}\n", .{err});
        return error.CompileError;
    }

    var vm = VM.init(&env_);
    defer vm.deinit();
    vm.compiled_chunks = compiler.compiled_chunks;
    compiler.compiled_chunks = std.StringHashMap(*Chunk).init(allocator);
    compiler.deinit();

    try std.testing.expectError(error.Thrown, vm.interpret(&chunk));
}

test "toNumber follows ECMAScript ToNumber" {
    try std.testing.expect(std.math.isNan(toNumber(.{ .void = {} })));
    try std.testing.expect(std.math.isNan(toNumber(.{ .hole = {} })));
    try std.testing.expectEqual(@as(f64, 0.0), toNumber(.{ .null = {} }));
    try std.testing.expectEqual(@as(f64, 1.0), toNumber(.{ .boolean = true }));
    try std.testing.expectEqual(@as(f64, 0.0), toNumber(.{ .boolean = false }));
    try std.testing.expectEqual(@as(f64, 42.5), toNumber(.{ .float = 42.5 }));
    try std.testing.expectEqual(@as(f64, 42.0), toNumber(.{ .integer = 42 }));
}

test "stringToNumber parses StringNumericLiteral" {
    try std.testing.expectEqual(@as(f64, 0.0), stringToNumber(""));
    try std.testing.expectEqual(@as(f64, 0.0), stringToNumber("   "));
    try std.testing.expectEqual(@as(f64, 42.0), stringToNumber(" 42 "));
    try std.testing.expectEqual(@as(f64, 16.0), stringToNumber("0x10"));
    try std.testing.expectEqual(@as(f64, 3.0), stringToNumber("0b11"));
    try std.testing.expectEqual(@as(f64, 8.0), stringToNumber("0o10"));
    try std.testing.expect(std.math.isNan(stringToNumber("abc")));
    try std.testing.expect(std.math.isNan(stringToNumber("12px")));
    try std.testing.expect(std.math.isNan(stringToNumber("-0x10")));
    try std.testing.expect(std.math.isInf(stringToNumber("Infinity")));
    try std.testing.expect(std.math.isInf(stringToNumber("-Infinity")));
}
