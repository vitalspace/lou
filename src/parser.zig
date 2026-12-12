const std = @import("std");

const ast = @import("ast.zig");
const Lexer = @import("lexer.zig").Lexer;
const Token = @import("lexer.zig").Token;
const TokenType = @import("lexer.zig").TokenType;

/// `=`, every `op=` and `**` group to the right:
/// `a = b = 1` means `a = (b = 1)`, not `(a = b) = 1`.
fn isRightAssociative(token: TokenType) bool {
    return switch (token) {
        .Assign, .PlusAssign, .MinusAssign, .MultiplyAssign, .DivideAssign, .ModuloAssign, .PowerAssign, .AndAssign, .OrAssign, .NullishAssign, .LeftShiftAssign, .RightShiftAssign, .UnsignedRightShiftAssign, .Exponent => true,
        else => false,
    };
}

fn findTemplateExprEnd(raw: []const u8, start: usize) ?usize {
    var depth: usize = 1;
    var i = start;
    var quote: u8 = 0;
    while (i < raw.len) : (i += 1) {
        const c = raw[i];
        if (quote != 0) {
            if (c == '\\') {
                i += 1;
                continue;
            }
            if (c == quote) quote = 0;
            continue;
        }
        switch (c) {
            '\'', '"', '`' => quote = c,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if (depth == 0) return i;
            },
            else => {},
        }
    }
    return null;
}

pub const Parser = struct {
    lexer: *Lexer,
    current_token: Token,
    peek_token: Token,
    allocator: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    arena_child: std.mem.Allocator,
    dest_tmp_counter: u32 = 0,
    /// Nesting depth of function bodies; `new.target` is only valid inside.
    function_depth: u32 = 0,
    /// >0 while parsing a generator body, where `yield` is an operator.
    generator_depth: u32 = 0,
    /// >0 while parsing an async function body, where `await` is an operator.
    async_depth: u32 = 0,
    /// Set by the async parser so the following function declaration is
    /// marked async while its parameters and body are parsed.
    pending_async: bool = false,
    pending_function_expression: bool = false,
    /// Strict-mode parser validation (used by direct eval).
    strict_mode: bool = false,
    /// Outcome of the most recently parsed function body's directive prologue.
    last_function_body_strict: bool = false,
    /// True when the primary just parsed was a grouped expression.
    last_primary_parenthesized: bool = false,
    /// Line of the most recently consumed token; used to enforce the
    /// no-LineTerminator restriction on postfix ++/--.
    last_token_line: u32 = 0,
    /// End offset of the most recently consumed token; used to close source
    /// spans for function/class nodes.
    last_token_end: usize = 0,
    destructure_depth: usize = 0,

    pub fn init(lexer: *Lexer, allocator: std.mem.Allocator) !Parser {
        const arena = try allocator.create(std.heap.ArenaAllocator);
        arena.* = std.heap.ArenaAllocator.init(allocator);
        var p = Parser{
            .lexer = lexer,
            .current_token = undefined,
            .peek_token = undefined,
            .allocator = arena.allocator(),
            .arena = arena,
            .arena_child = allocator,
        };
        // Decoded identifier escapes belong to the AST arena so parser
        // errors and normal teardown release them with the syntax tree.
        lexer.allocator = p.allocator;
        p.nextToken();
        p.nextToken();
        return p;
    }

    fn isPropertyName(tok_type: TokenType) bool {
        return switch (tok_type) {
            .Identifier => true,
            .Const, .Var, .Let, .Null, .Undefined, .True, .False, .Fn, .Return, .If, .Else, .For, .While, .With, .Debugger, .Do, .In, .Of, .Break, .Continue, .Switch, .Case, .Default, .Match, .Import, .From, .As, .Export, .TypeOf, .Yield, .New, .Delete, .InstanceOf, .Void, .Try, .Catch, .Finally, .Throw, .Using, .Await, .Async, .Class, .Extends, .Super, .Static, .Get, .Set => true,
            else => false,
        };
    }

    pub fn deinit(this: *Parser) void {
        this.arena.deinit();
        this.arena_child.destroy(this.arena);
    }

    pub fn parseExpression(this: *Parser) anyerror!*ast.Node {
        return try this.parsePrecedece(.lowest);
    }

    pub fn parseCommaExpression(this: *Parser) anyerror!*ast.Node {
        const expr = try this.parsePrecedece(.lowest);

        if (this.current_token.type == .Comma) {
            var expressions = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 4);
            defer expressions.deinit(this.allocator);

            try expressions.append(this.allocator, expr);
            while (this.current_token.type == .Comma) {
                this.nextToken(); // consume ','
                const next = try this.parsePrecedece(.lowest);
                try expressions.append(this.allocator, next);
            }

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .CommaExpression = .{ .expressions = try expressions.toOwnedSlice(this.allocator) } };
            return node;
        }

        return expr;
    }

    pub fn parseProgram(this: *Parser) ![]*ast.Node {
        const saved_strict = this.strict_mode;
        defer this.strict_mode = saved_strict;
        var statements = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 16);
        defer statements.deinit(this.allocator);

        var in_prologue = true;
        while (this.current_token.type != .EOF) {
            const stmt = try this.parseStatement();
            if (in_prologue) {
                if (stmt.* == .StringLiteral and !stmt.StringLiteral.from_template and !stmt.StringLiteral.parenthesized and !stmt.StringLiteral.has_escape) {
                    if (std.mem.eql(u8, stmt.StringLiteral.value, "use strict")) {
                        // A prologue string parsed before strict mode was
                        // known must not smuggle a legacy octal escape in.
                        for (statements.items) |prev| {
                            if (prev.* == .StringLiteral and prev.StringLiteral.has_legacy_octal) return error.InvalidOctalEscape;
                        }
                        if (stmt.StringLiteral.has_legacy_octal) return error.InvalidOctalEscape;
                        this.strict_mode = true;
                    }
                } else {
                    in_prologue = false;
                }
            }
            try statements.append(this.allocator, stmt);
            if (this.current_token.type == .Semicolon) {
                this.nextToken();
            }
        }

        return try statements.toOwnedSlice(this.allocator);
    }

    pub fn parseStatement(this: *Parser) anyerror!*ast.Node {
        const result = stmt: {
            switch (this.current_token.type) {
                .Const => {
                    if (this.peek_token.type == .Identifier and std.mem.eql(u8, this.peek_token.literal, "enum")) {
                        this.nextToken(); // consume 'const'
                        break :stmt try this.parseEnumDeclaration();
                    }
                    break :stmt try this.parseConstantDeclaration();
                },
                .Var => break :stmt try this.parseVariableDeclaration(),
                .Let => {
                    // In sloppy code `let` is also usable as an ordinary
                    // identifier (`let = 1`, `let.x`, `let++`). It starts a
                    // lexical declaration only when the next token can
                    // begin a binding; anything else is an expression.
                    if (!this.strict_mode and !this.letStatementStartsDeclaration()) {
                        break :stmt try this.parseCommaExpression();
                    }
                    break :stmt try this.parseLetDeclaration();
                },
                .For => break :stmt try this.parseForLoop(),
                .While => break :stmt try this.parseWhileLoop(),
                .With => break :stmt try this.parseWithStatement(),
                .Debugger => break :stmt try this.parseDebuggerStatement(),
                .Do => break :stmt try this.parseDoWhileLoop(),
                .Switch => break :stmt try this.parseSwitchStatement(),
                .If => break :stmt try this.parseIfStatement(),
                .Return => break :stmt try this.parseReturnStatement(),
                .Break => break :stmt try this.parseBreakStatement(),
                .Continue => break :stmt try this.parseContinueStatement(),
                .Try => break :stmt try this.parseTryStatement(),
                .Throw => break :stmt try this.parseThrowStatement(),
                .Fn => break :stmt try this.parseFunctionDeclaration(),
                .Async => {
                    if (this.isAsyncSyntaxStart()) break :stmt try this.parseAsyncFunctionOrArrow();
                    break :stmt try this.parseCommaExpression();
                },
                .Class => break :stmt try this.parseClass(true),
                .Import => {
                    if (this.peek_token.type == .LParen) {
                        break :stmt try this.parseCommaExpression();
                    }
                    break :stmt try this.parseImportStatement();
                },
                .Export => break :stmt try this.parseExportStatement(),
                .Semicolon => {
                    this.nextToken(); // consume ';'
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .VoidLiteral = .{} };
                    break :stmt node;
                },
                .Identifier => {
                    // TypeScript-only declarations are erased at parse time.
                    if (std.mem.eql(u8, this.current_token.literal, "type") and this.peek_token.type == .Identifier) {
                        this.skipTypeAlias();
                        const empty = try this.allocator.create(ast.Node);
                        empty.* = .{ .VoidLiteral = .{} };
                        break :stmt empty;
                    }
                    if (std.mem.eql(u8, this.current_token.literal, "enum") and this.peek_token.type == .Identifier) {
                        break :stmt try this.parseEnumDeclaration();
                    }
                    if (std.mem.eql(u8, this.current_token.literal, "interface") and this.peek_token.type == .Identifier) {
                        this.skipInterface();
                        const empty = try this.allocator.create(ast.Node);
                        empty.* = .{ .VoidLiteral = .{} };
                        break :stmt empty;
                    }
                    if ((std.mem.eql(u8, this.current_token.literal, "declare") or
                        std.mem.eql(u8, this.current_token.literal, "namespace") or
                        std.mem.eql(u8, this.current_token.literal, "module")) and
                        (this.peek_token.type == .Identifier or this.peek_token.type == .Const or
                            this.peek_token.type == .Fn or this.peek_token.type == .Class))
                    {
                        this.skipAmbientDeclaration();
                        const empty = try this.allocator.create(ast.Node);
                        empty.* = .{ .VoidLiteral = .{} };
                        break :stmt empty;
                    }
                    // Check for labeled statement: `identifier: statement`
                    if (this.peek_token.type == .Colon) {
                        const label = this.current_token.literal;
                        if (this.strict_mode and isStrictReservedName(label)) return error.UnexpectedToken;
                        this.nextToken(); // consume identifier
                        this.nextToken(); // consume ':'
                        const inner_body = try this.parseStatement();
                        const node = try this.allocator.create(ast.Node);
                        if (inner_body.* == .LabeledStatement) {
                            // Merge stacked labels: `a: b: stmt` carries
                            // both labels for break/continue targeting.
                            const inner = inner_body.LabeledStatement;
                            const extras = try this.allocator.alloc([]const u8, inner.extra_labels.len + 1);
                            extras[0] = inner.label;
                            for (inner.extra_labels, 0..) |extra, idx| extras[idx + 1] = extra;
                            node.* = .{ .LabeledStatement = .{ .label = label, .body = inner.body, .extra_labels = extras } };
                        } else {
                            node.* = .{ .LabeledStatement = .{ .label = label, .body = inner_body } };
                        }
                        break :stmt node;
                    } else if (this.peek_token.type == .Assign) {
                        const name = this.current_token.literal;
                        if (this.strict_mode and (std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "arguments") or isStrictReservedName(name))) {
                            return error.InvalidAssignmentTarget;
                        }
                        const assignment_line = this.current_token.line;
                        this.nextToken(); // consume identifier
                        this.nextToken(); // consume =
                        const value = try this.parseExpression();
                        const node = try this.allocator.create(ast.Node);
                        node.* = .{ .Assignment = .{
                            .name = name,
                            .value = value,
                            .line = assignment_line,
                        } };
                        break :stmt node;
                    } else if (this.peek_token.type == .Dot or this.peek_token.type == .LBracket) {
                        const expr = try this.parseCommaExpression();
                        if (this.current_token.type == .Assign) {
                            if (expr.* == .MemberAccess) {
                                const key = expr.MemberAccess.property;
                                const object = expr.MemberAccess.object;
                                this.allocator.destroy(expr);
                                this.nextToken(); // consume '='
                                const value = try this.parseExpression();
                                const node = try this.allocator.create(ast.Node);
                                node.* = .{ .PropertySet = .{ .object = object, .key = key, .value = value } };
                                break :stmt node;
                            }
                            return error.InvalidAssignmentTarget;
                        }
                        break :stmt expr;
                    } else {
                        break :stmt try this.parseCommaExpression();
                    }
                },
                .Using => break :stmt try this.parseUsingDeclaration(false),
                .Await => {
                    if (this.peek_token.type == .Using) {
                        break :stmt try this.parseUsingDeclaration(true);
                    }
                    break :stmt try this.parseCommaExpression();
                },
                .LBrace => break :stmt try this.parseBlockStatement(),
                .LBracket => {
                    // Try array destructuring assignment: [a, b] = expr
                    // Use backtracking: save state, try parsing as destructured assign;
                    // if it doesn't end with '=', backtrack and parse as expression.
                    const saved_lexer = this.lexer.*;
                    const saved_current = this.current_token;
                    const saved_peek = this.peek_token;

                    if (this.parseDestructuredAssign()) |result| {
                        break :stmt result;
                    } else |_| {
                        this.lexer.* = saved_lexer;
                        this.current_token = saved_current;
                        this.peek_token = saved_peek;
                        break :stmt try this.parseCommaExpression();
                    }
                },
                else => break :stmt try this.parseCommaExpression(),
            }
        };

        // Handle comma operator at statement level
        if (this.current_token.type == .Comma) {
            var exprs = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 4);
            defer exprs.deinit(this.allocator);
            try exprs.append(this.allocator, result);
            while (this.current_token.type == .Comma) {
                this.nextToken(); // consume ','
                const next = try this.parseCommaExpression();
                try exprs.append(this.allocator, next);
            }
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .CommaExpression = .{ .expressions = try exprs.toOwnedSlice(this.allocator) } };
            return node;
        }

        return result;
    }

    fn genDestTempName(this: *Parser) ![]const u8 {
        var buf: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&buf, "@@dest{d}", .{this.dest_tmp_counter});
        this.dest_tmp_counter += 1;
        return try this.allocator.dupe(u8, name);
    }

    fn makeIdentNode(this: *Parser, name: []const u8) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .Identifier = .{ .name = name } };
        return n;
    }

    /// Create a binding node: VariableDeclaration when decl_mode is true,
    /// Assignment when decl_mode is false.
    fn makeDefaultNode(this: *Parser, value: *ast.Node, default_value: *ast.Node) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .DestructureDefault = .{ .value = value, .default = default_value } };
        return n;
    }

    fn makeDestTargetAssign(this: *Parser, target: *ast.Node, value: *ast.Node) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .BinaryExpression = .{ .left = target, .operator = .Assign, .right = value } };
        return n;
    }

    fn makeBindNode(this: *Parser, name: []const u8, value: *ast.Node, decl_mode: bool) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        if (decl_mode) {
            n.* = .{ .VariableDeclaration = .{ .name = name, .value = value } };
        } else {
            n.* = .{ .Assignment = .{ .name = name, .value = value } };
        }
        return n;
    }

    /// Parse a destructured declaration: const/let/var [a, b] = expr  or  const/let/var {x, y} = expr.
    /// Returns a BlockStatement containing VarDeclaration nodes for the temp and all bindings.
    fn parseDestructuredDecl(this: *Parser, decl_kind: TokenType) !*ast.Node {
        _ = decl_kind; // ignored — all destructured bindings use VariableDeclaration for correct scoping

        var stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
        defer stmts.deinit(this.allocator);

        const temp_name = try this.genDestTempName();
        const temp_ident = try this.makeIdentNode(temp_name);

        // Parse the pattern recursively, using temp_ident as the source access
        try this.parseDestructuredPattern(temp_ident, &stmts, true);

        // Expect '='
        if (this.current_token.type != .Assign) return error.ExpectedAssign;
        this.nextToken();

        // Parse RHS
        const rhs = try this.parseExpression();

        // Build temp decl: var _dest0 = <rhs>
        const temp_decl = try this.allocator.create(ast.Node);
        temp_decl.* = .{ .VariableDeclaration = .{ .name = temp_name, .value = rhs } };

        // Build BlockStatement: [temp_decl, binding1, binding2, ...]
        var all_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, stmts.items.len + 1);
        defer all_stmts.deinit(this.allocator);
        try all_stmts.append(this.allocator, temp_decl);
        for (stmts.items) |s| try all_stmts.append(this.allocator, s);

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BlockStatement = .{ .statements = try all_stmts.toOwnedSlice(this.allocator) } };
        return node;
    }

    fn makeIntNode(this: *Parser, value: i64) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .IntegerLiteral = .{ .value = value } };
        return n;
    }

    /// Canonical JS property key for a numeric literal name (`1E+9` -> "1000000000").
    fn canonicalNumericKey(this: *Parser, literal: []const u8) ![]const u8 {
        const fmt = @import("builtins/number/format.zig");
        const v = std.fmt.parseFloat(f64, literal) catch return literal;
        var buf = std.ArrayList(u8).empty;
        errdefer buf.deinit(this.allocator);
        fmt.appendFloat(this.allocator, &buf, v);
        return buf.toOwnedSlice(this.allocator);
    }

    fn makeVarDeclNode(this: *Parser, name: []const u8, value: *ast.Node) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .VariableDeclaration = .{ .name = name, .value = value } };
        return n;
    }

    fn makeCallNode(this: *Parser, name: []const u8, args: []*ast.Node) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .FunctionCall = .{ .name = name, .arguments = args, .line = this.current_token.line } };
        return n;
    }

    fn makeIndexNode(this: *Parser, array: *ast.Node, index: *ast.Node) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .ArrayIndex = .{ .array = array, .index = index } };
        return n;
    }

    fn makeIfNode(this: *Parser, condition: *ast.Node, consequence: *ast.Node) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .IfStatement = .{ .condition = condition, .consequence = consequence, .alternative = null } };
        return n;
    }

    fn makeNotNode(this: *Parser, operand: *ast.Node) !*ast.Node {
        const left = try this.allocator.create(ast.Node);
        left.* = .{ .BooleanLiteral = .{ .value = false } };
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .BinaryExpression = .{ .left = left, .operator = .Not, .right = operand } };
        return n;
    }

    fn makeBlockNode(this: *Parser, statements: []*ast.Node) !*ast.Node {
        const n = try this.allocator.create(ast.Node);
        n.* = .{ .BlockStatement = .{ .statements = statements } };
        return n;
    }
    const ArrayStep = struct { done: *ast.Node, value: *ast.Node };

    fn appendArrayStep(this: *Parser, record: *ast.Node, stmts: *std.ArrayList(*ast.Node), index: usize) !ArrayStep {
        const step_name = try this.genDestTempName();
        const step_ident = try this.makeIdentNode(step_name);
        const next_args = try this.allocator.alloc(*ast.Node, 2);
        next_args[0] = record;
        next_args[1] = try this.makeIntNode(@intCast(index));
        const next_call = try this.makeCallNode("@@destructureNext", next_args);
        try stmts.append(this.allocator, try this.makeVarDeclNode(step_name, next_call));
        const zero = try this.makeIntNode(0);
        const one = try this.makeIntNode(1);
        const done_name = try this.genDestTempName();
        const done_ident = try this.makeIdentNode(done_name);
        try stmts.append(this.allocator, try this.makeVarDeclNode(done_name, try this.makeIndexNode(step_ident, zero)));
        const value_name = try this.genDestTempName();
        const value_ident = try this.makeIdentNode(value_name);
        try stmts.append(this.allocator, try this.makeVarDeclNode(value_name, try this.makeIndexNode(step_ident, one)));
        return .{ .done = done_ident, .value = value_ident };
    }

    fn prepareArrayTarget(this: *Parser, target: *ast.Node, stmts: *std.ArrayList(*ast.Node)) !void {
        switch (target.*) {
            .Identifier => {},
            .MemberAccess => {
                const base_name = try this.genDestTempName();
                const base_ident = try this.makeIdentNode(base_name);
                const base_expr = target.MemberAccess.object;
                try stmts.append(this.allocator, try this.makeVarDeclNode(base_name, base_expr));
                target.MemberAccess.object = base_ident;
            },
            .ArrayIndex => {
                const base_name = try this.genDestTempName();
                const base_ident = try this.makeIdentNode(base_name);
                const base_expr = target.ArrayIndex.array;
                try stmts.append(this.allocator, try this.makeVarDeclNode(base_name, base_expr));
                const key_name = try this.genDestTempName();
                const key_ident = try this.makeIdentNode(key_name);
                const key_expr = target.ArrayIndex.index;
                try stmts.append(this.allocator, try this.makeVarDeclNode(key_name, key_expr));
                target.ArrayIndex.array = base_ident;
                target.ArrayIndex.index = key_ident;
            },
            else => {},
        }
    }

    fn parseArrayPatternBody(this: *Parser, source: *ast.Node, stmts: *std.ArrayList(*ast.Node), decl_mode: bool) anyerror!void {
        var body = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
        defer body.deinit(this.allocator);

        const record_name = try this.genDestTempName();
        const record_ident = try this.makeIdentNode(record_name);
        const open_args = try this.allocator.alloc(*ast.Node, 2);
        open_args[0] = source;
        open_args[1] = try this.allocator.create(ast.Node);
        open_args[1].* = .{ .StringLiteral = .{ .value = record_name } };
        try stmts.append(this.allocator, try this.makeVarDeclNode(record_name, try this.makeCallNode("@@destructureOpen", open_args)));
        var step_index: usize = 0;

        while (this.current_token.type != .RBracket) {
            if (this.current_token.type == .Comma) {
                // An elision still advances the iterator once.
                _ = try this.appendArrayStep(record_ident, &body, step_index);
                step_index += 1;
                this.nextToken();
                continue;
            }
            if (this.current_token.type == .DotDotDot) {
                this.nextToken();
                if (this.current_token.type == .LBracket or
                    (this.current_token.type == .LBrace and !this.isEmptyObjectMemberTarget()))
                {
                    const rest_name = try this.genDestTempName();
                    const rest_ident = try this.makeIdentNode(rest_name);
                    const rest_args = try this.allocator.alloc(*ast.Node, 2);
                    rest_args[0] = record_ident;
                    rest_args[1] = try this.makeIntNode(@intCast(step_index));
                    try body.append(this.allocator, try this.makeVarDeclNode(rest_name, try this.makeCallNode("@@destructureRest", rest_args)));
                    try this.parseDestructuredPattern(rest_ident, &body, decl_mode);
                    while (this.current_token.type == .Comma) this.nextToken();
                    break;
                }
                var rest_target: ?*ast.Node = null;
                var rest_bind: []const u8 = "";
                if (decl_mode) {
                    rest_bind = this.current_token.literal;
                    this.nextToken();
                } else {
                    rest_target = try this.parsePrimary();
                    while (this.current_token.type == .Dot) rest_target = try this.parseMemberAccessOrCall(rest_target.?);
                    while (this.current_token.type == .LBracket) rest_target = try this.parseArrayIndex(rest_target.?);
                    try this.prepareArrayTarget(rest_target.?, &body);
                }
                const rest_args = try this.allocator.alloc(*ast.Node, 2);
                rest_args[0] = record_ident;
                rest_args[1] = try this.makeIntNode(@intCast(step_index));
                const rest_call = try this.makeCallNode("@@destructureRest", rest_args);
                if (rest_target) |t| {
                    try body.append(this.allocator, try this.makeDestTargetAssign(t, rest_call));
                } else {
                    try body.append(this.allocator, try this.makeBindNode(rest_bind, rest_call, decl_mode));
                }
                while (this.current_token.type == .Comma) this.nextToken();
                break;
            }

            const empty_object_member = this.isEmptyObjectMemberTarget();
            if ((this.current_token.type == .LBracket or this.current_token.type == .LBrace) and !empty_object_member) {
                var nested = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 4);
                defer nested.deinit(this.allocator);
                const inner_name = try this.genDestTempName();
                const inner_ident = try this.makeIdentNode(inner_name);
                try this.parseDestructuredPattern(inner_ident, &nested, decl_mode);
                var nested_default: ?*ast.Node = null;
                if (this.current_token.type == .Assign) {
                    this.nextToken();
                    nested_default = try this.parseExpression();
                }
                const step = try this.appendArrayStep(record_ident, &body, step_index);
                step_index += 1;
                const inner_value: *ast.Node = if (nested_default) |def| try this.makeDefaultNode(step.value, def) else step.value;
                try body.append(this.allocator, try this.makeVarDeclNode(inner_name, inner_value));
                for (nested.items) |s| try body.append(this.allocator, s);
            } else {
                var target: ?*ast.Node = null;
                var bind_name: []const u8 = "";
                if (decl_mode) {
                    bind_name = this.current_token.literal;
                    this.nextToken();
                } else {
                    target = try this.parsePrimary();
                    while (this.current_token.type == .Dot) target = try this.parseMemberAccessOrCall(target.?);
                    while (this.current_token.type == .LBracket) target = try this.parseArrayIndex(target.?);
                }
                var default_val: ?*ast.Node = null;
                if (this.current_token.type == .Assign) {
                    this.nextToken();
                    default_val = try this.parseExpression();
                }
                if (target) |t| try this.prepareArrayTarget(t, &body);
                const step = try this.appendArrayStep(record_ident, &body, step_index);
                step_index += 1;
                const inferred = if (decl_mode) bind_name else if (target) |t| switch (t.*) {
                    .Identifier => |id| id.name,
                    else => "",
                } else "";
                const value = if (default_val) |dv| blk: {
                    const d = try this.makeDefaultNode(step.value, dv);
                    d.DestructureDefault.name = inferred;
                    break :blk d;
                } else step.value;
                const assignment = if (target) |t| try this.makeDestTargetAssign(t, value) else try this.makeBindNode(bind_name, value, decl_mode);
                try body.append(this.allocator, assignment);
            }

            if (this.current_token.type == .Comma) {
                this.nextToken();
            } else if (this.current_token.type != .RBracket) {
                return error.ExpectedCommaOrRBracket;
            }
        }
        this.nextToken(); // consume ']'

        const close_args = try this.allocator.alloc(*ast.Node, 1);
        close_args[0] = record_ident;
        try body.append(this.allocator, try this.makeCallNode("@@destructureClose", close_args));
        const try_node = try this.allocator.create(ast.Node);
        try_node.* = .{ .TryCatchFinally = .{
            .body = try this.makeBlockNode(try body.toOwnedSlice(this.allocator)),
            .catch_param = null,
            .catch_body = null,
            .finally_body = try this.makeBlockNode(try this.allocator.dupe(*ast.Node, &[_]*ast.Node{try this.makeCallNode("@@destructureClose", close_args)})),
        } };
        try stmts.append(this.allocator, try_node);
    }
    /// Parse a destructuring pattern (array or object) recursively.
    /// `source` is an expression node that evaluates to the value being destructured.
    /// When `decl_mode` is true, appends VariableDeclaration nodes to `stmts`
    /// (for const/let/var declarations). When false, appends Assignment nodes
    /// (for destructuring assignments like [a, b] = expr).
    fn parseDestructuredPattern(this: *Parser, source: *ast.Node, stmts: *std.ArrayList(*ast.Node), decl_mode: bool) anyerror!void {
        const is_array = this.current_token.type == .LBracket;
        this.destructure_depth += 1;
        defer this.destructure_depth -= 1;
        this.nextToken(); // consume '[' or '{'

        if (is_array) {
            try this.parseArrayPatternBody(source, stmts, decl_mode);
            return;
        } else {
            // Object pattern: { x, y: renamed, z = 10, ...rest }
            const object_stmts_start = stmts.items.len;
            var excluded = std.ArrayList([]const u8).initCapacity(this.allocator, 4) catch return error.OutOfMemory;
            defer excluded.deinit(this.allocator);
            var excluded_exprs = std.ArrayList(*ast.Node).initCapacity(this.allocator, 2) catch return error.OutOfMemory;
            defer excluded_exprs.deinit(this.allocator);
            while (this.current_token.type != .RBrace) {
                // Rest element: ...restName
                if (this.current_token.type == .DotDotDot) {
                    this.nextToken(); // consume '...'
                    const bind_name = this.current_token.literal;
                    this.nextToken(); // consume name

                    const rest_node = try this.allocator.create(ast.Node);
                    rest_node.* = .{ .DestructureRest = .{
                        .source = source,
                        .exclude = try excluded.toOwnedSlice(this.allocator),
                        .computed_exclude = try excluded_exprs.toOwnedSlice(this.allocator),
                    } };
                    const decl = try this.makeBindNode(bind_name, rest_node, decl_mode);
                    try stmts.append(this.allocator, decl);

                    if (this.current_token.type == .Comma) this.nextToken();
                    continue;
                }

                // Parse property key
                var computed_key: ?*ast.Node = null;
                var numeric_key: ?*ast.Node = null;
                var prop_name: []const u8 = "";
                if (this.current_token.type == .LBracket) {
                    this.nextToken(); // consume '['
                    computed_key = try this.parseExpression();
                    if (this.current_token.type != .RBracket) return error.ExpectedRBracket;
                    this.nextToken(); // consume ']'
                } else {
                    if (!isPropertyName(this.current_token.type) and
                        this.current_token.type != .String and
                        this.current_token.type != .Integer and
                        this.current_token.type != .Float)
                    {
                        return error.ExpectedPropertyName;
                    }
                    prop_name = this.current_token.literal;
                    if (this.current_token.type == .Integer) {
                        numeric_key = try this.allocator.create(ast.Node);
                        const num = std.fmt.parseInt(i64, prop_name, 10) catch 0;
                        numeric_key.?.* = .{ .IntegerLiteral = .{ .value = num } };
                    } else if (this.current_token.type == .Float) {
                        numeric_key = try this.allocator.create(ast.Node);
                        const num = std.fmt.parseFloat(f64, prop_name) catch 0;
                        numeric_key.?.* = .{ .FloatLiteral = .{ .value = num } };
                    }
                    this.nextToken(); // consume key
                }

                if (this.current_token.type == .Colon) {
                    this.nextToken(); // consume ':'

                    // Nested pattern: { propName : { innerPat } } or { propName : [ innerPat ] }
                    if (this.current_token.type == .LBrace or this.current_token.type == .LBracket) {
                        // Build access: source.prop_name / source[key]
                        const sub_source = try this.allocator.create(ast.Node);
                        if (computed_key) |key_expr| {
                            sub_source.* = .{ .ArrayIndex = .{ .array = source, .index = key_expr } };
                        } else if (numeric_key) |key_expr| {
                            sub_source.* = .{ .ArrayIndex = .{ .array = source, .index = key_expr } };
                        } else {
                            sub_source.* = .{ .MemberAccess = .{ .object = source, .property = prop_name } };
                        }

                        // Create a temp to hold the sub-source so we can apply
                        // a whole-pattern default after the nested pattern is parsed.
                        const inner_temp_name = try this.genDestTempName();
                        const inner_temp_ident = try this.makeIdentNode(inner_temp_name);
                        const saved_stmts_len = stmts.items.len;
                        try this.parseDestructuredPattern(inner_temp_ident, stmts, decl_mode);

                        // Handle nested whole-pattern default: { a: { b, c } = defaultValue }
                        var nested_default: ?*ast.Node = null;
                        if (this.current_token.type == .Assign) {
                            this.nextToken(); // consume '='
                            nested_default = try this.parseExpression();
                        }

                        // Build: var _destN = sub_source ?? defaultValue  (or just sub_source)
                        const inner_value: *ast.Node = if (nested_default) |def| try this.makeDefaultNode(sub_source, def) else sub_source;
                        const inner_decl = try this.allocator.create(ast.Node);
                        inner_decl.* = .{ .VariableDeclaration = .{ .name = inner_temp_name, .value = inner_value } };
                        try stmts.insert(this.allocator, saved_stmts_len, inner_decl);

                        if (computed_key) |key_expr| try excluded_exprs.append(this.allocator, key_expr) else try excluded.append(this.allocator, prop_name);
                        if (this.current_token.type == .Comma) {
                            this.nextToken();
                        } else if (this.current_token.type != .RBrace) {
                            return error.ExpectedCommaOrRBrace;
                        }
                        continue;
                    }

                    // Rename: propName : bindingName | assignmentTarget
                    if (computed_key) |key_expr| try excluded_exprs.append(this.allocator, key_expr) else try excluded.append(this.allocator, prop_name);
                    var target: ?*ast.Node = null;
                    var bind_name: []const u8 = "";
                    if (decl_mode) {
                        bind_name = this.current_token.literal;
                        this.nextToken(); // consume binding name
                    } else {
                        target = try this.parsePrimary();
                        while (this.current_token.type == .Dot) target = try this.parseMemberAccessOrCall(target.?);
                        while (this.current_token.type == .LBracket) target = try this.parseArrayIndex(target.?);
                    }

                    var default_val: ?*ast.Node = null;
                    if (this.current_token.type == .Assign) {
                        this.nextToken();
                        default_val = try this.parseExpression();
                    }

                    // ToPropertyKey for the source key happens before the
                    // target reference and before GetV.
                    var access_key: ?*ast.Node = null;
                    if (computed_key) |key_expr| {
                        const key_name = try this.genDestTempName();
                        const key_ident = try this.makeIdentNode(key_name);
                        const key_args = try this.allocator.alloc(*ast.Node, 1);
                        key_args[0] = key_expr;
                        try stmts.append(this.allocator, try this.makeVarDeclNode(key_name, try this.makeCallNode("@@toPropertyKey", key_args)));
                        access_key = key_ident;
                    }

                    if (target) |t| try this.prepareArrayTarget(t, stmts);

                    const access = try this.allocator.create(ast.Node);
                    if (access_key) |key_expr| {
                        access.* = .{ .ArrayIndex = .{ .array = source, .index = key_expr } };
                    } else if (computed_key) |key_expr| {
                        access.* = .{ .ArrayIndex = .{ .array = source, .index = key_expr } };
                    } else if (numeric_key) |key_expr| {
                        access.* = .{ .ArrayIndex = .{ .array = source, .index = key_expr } };
                    } else {
                        access.* = .{ .MemberAccess = .{ .object = source, .property = prop_name } };
                    }

                    const inferred = if (decl_mode) bind_name else if (target) |t| switch (t.*) {
                        .Identifier => |id| id.name,
                        else => "",
                    } else "";
                    const value = if (default_val) |dv| blk: {
                        const d = try this.makeDefaultNode(access, dv);
                        d.DestructureDefault.name = inferred;
                        break :blk d;
                    } else access;

                    const decl = if (target) |t| try this.makeDestTargetAssign(t, value) else try this.makeBindNode(bind_name, value, decl_mode);
                    try stmts.append(this.allocator, decl);

                    if (this.current_token.type == .Comma) {
                        this.nextToken();
                    } else if (this.current_token.type != .RBrace) {
                        return error.ExpectedCommaOrRBrace;
                    }
                    continue;
                }

                // Shorthand: { propName } — binding name = property name
                try excluded.append(this.allocator, prop_name);
                const bind_name = prop_name;

                var default_val: ?*ast.Node = null;
                if (this.current_token.type == .Assign) {
                    this.nextToken();
                    default_val = try this.parseExpression();
                }

                const access = try this.allocator.create(ast.Node);
                access.* = .{ .MemberAccess = .{ .object = source, .property = prop_name } };

                const value = if (default_val) |dv| blk: {
                    const d = try this.makeDefaultNode(access, dv);
                    d.DestructureDefault.name = bind_name;
                    break :blk d;
                } else access;

                const decl = try this.makeBindNode(bind_name, value, decl_mode);
                try stmts.append(this.allocator, decl);

                if (this.current_token.type == .Comma) {
                    this.nextToken();
                } else if (this.current_token.type != .RBrace) {
                    return error.ExpectedCommaOrRBrace;
                }
            }
            this.nextToken(); // consume '}'
            // `{}` still requires ToObject(value), so emit a rest-check
            // for an otherwise empty object pattern. It also supplies the
            // TypeError for null/undefined sources.
            if (stmts.items.len == object_stmts_start) {
                const check_name = try this.genDestTempName();
                const rest_node = try this.allocator.create(ast.Node);
                rest_node.* = .{ .DestructureRest = .{
                    .source = source,
                    .exclude = &[_][]const u8{},
                    .computed_exclude = &[_]*ast.Node{},
                } };
                const check_decl = try this.allocator.create(ast.Node);
                check_decl.* = .{ .VariableDeclaration = .{ .name = check_name, .value = rest_node } };
                try stmts.append(this.allocator, check_decl);
            }
        }
    }

    /// Parse a destructuring assignment: [a, b] = expr  or  ({x, y} = expr).
    /// The calling context has already determined this is a destructuring assignment
    /// (not a declaration or expression). Returns a BlockStatement containing:
    /// [var _dest0 = rhs, a = _dest0[0], b = _dest0[1], ...].
    fn parseDestructuredAssign(this: *Parser) !*ast.Node {
        var stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
        defer stmts.deinit(this.allocator);

        const temp_name = try this.genDestTempName();
        const temp_ident = try this.makeIdentNode(temp_name);

        // Parse the pattern recursively (decl_mode=false for Assignment nodes)
        try this.parseDestructuredPattern(temp_ident, &stmts, false);

        // Expect '='
        if (this.current_token.type != .Assign) return error.ExpectedAssign;
        this.nextToken();

        // Parse RHS
        const rhs = try this.parseExpression();

        // Build temp decl: var _dest0 = <rhs>
        const temp_decl = try this.allocator.create(ast.Node);
        temp_decl.* = .{ .VariableDeclaration = .{ .name = temp_name, .value = rhs } };

        // Build BlockStatement: [temp_decl, binding1, binding2, ...]
        var all_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, stmts.items.len + 1);
        defer all_stmts.deinit(this.allocator);
        try all_stmts.append(this.allocator, temp_decl);
        for (stmts.items) |s| try all_stmts.append(this.allocator, s);
        // The RHS value (stored in temp) is the return value of the assignment expression.
        try all_stmts.append(this.allocator, temp_ident);

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BlockStatement = .{ .statements = try all_stmts.toOwnedSlice(this.allocator) } };
        return node;
    }

    /// Parse a parenthesized destructuring assignment: ({x, y} = expr) or ([a, b] = expr).
    /// Consumes '(', the pattern, '=', the RHS expression, and the closing ')'.
    fn parseParenthesizedDestructuredAssign(this: *Parser) !*ast.Node {
        this.nextToken(); // consume '('

        var stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
        defer stmts.deinit(this.allocator);

        const temp_name = try this.genDestTempName();
        const temp_ident = try this.makeIdentNode(temp_name);

        // Parse the pattern recursively (decl_mode=false for Assignment nodes)
        try this.parseDestructuredPattern(temp_ident, &stmts, false);

        // Expect '=' (the pattern is directly followed by =, NOT by ')',
        // because in ({a} = expr) the closing ) is at the very end)
        if (this.current_token.type != .Assign) return error.ExpectedAssign;
        this.nextToken();

        // Parse RHS
        const rhs = try this.parseExpression();

        // Expect ')' — the closing paren of the parenthesized expression
        if (this.current_token.type != .RParen) return error.ExpectedRParen;
        this.nextToken(); // consume ')'

        // Build temp decl: var _dest0 = <rhs>
        const temp_decl = try this.allocator.create(ast.Node);
        temp_decl.* = .{ .VariableDeclaration = .{ .name = temp_name, .value = rhs } };

        // Build BlockStatement: [temp_decl, binding1, binding2, ..., temp_ident]
        var all_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, stmts.items.len + 2);
        defer all_stmts.deinit(this.allocator);
        try all_stmts.append(this.allocator, temp_decl);
        for (stmts.items) |s| try all_stmts.append(this.allocator, s);
        // The RHS value (stored in temp) is the return value of the assignment expression.
        try all_stmts.append(this.allocator, temp_ident);

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BlockStatement = .{ .statements = try all_stmts.toOwnedSlice(this.allocator) } };
        return node;
    }

    /// Consume a TypeScript type expression and return its normalized text.
    /// The runtime ignores types; this only advances the lexer. A top-level
    /// `{` starts an object type when it is the first type token, otherwise
    /// it is the body that follows a return annotation.
    fn skipTypeText(this: *Parser) ![]const u8 {
        var text = std.ArrayList(u8).initCapacity(this.allocator, 16) catch return error.OutOfMemory;
        defer text.deinit(this.allocator);
        var depth: i32 = 0;
        var saw_any = false;
        while (true) {
            const tok = this.current_token;
            if (depth == 0) {
                switch (tok.type) {
                    .Assign, .Comma, .RParen, .Semicolon, .Arrow, .RBrace, .EOF => break,
                    .Plus, .Minus, .Multiply, .Divide, .Modulo, .Equal, .NotEqual, .StrictEqual, .StrictNotEqual, .And, .Or, .Nullish, .Question, .Colon, .InstanceOf, .In => break,
                    .LBrace => {
                        if (saw_any) break;
                    },
                    else => {},
                }
            }
            switch (tok.type) {
                .LessThan => depth += 1,
                .GreaterThan => depth -= 1,
                .RightShift => depth -= 2,
                .LParen, .LBracket, .LBrace => depth += 1,
                .RParen, .RBracket, .RBrace => {
                    if (depth > 0) depth -= 1;
                },
                else => {},
            }
            if (saw_any) text.append(this.allocator, ' ') catch return error.OutOfMemory;
            text.appendSlice(this.allocator, tok.literal) catch return error.OutOfMemory;
            saw_any = true;
            this.nextToken();
        }
        return text.toOwnedSlice(this.allocator) catch return error.OutOfMemory;
    }

    fn parseTypeAnnotation(this: *Parser) !?[]const u8 {
        if (this.current_token.type != .Colon) return null;
        this.nextToken(); // consume ':'
        const text = try this.skipTypeText();
        if (text.len == 0) return null;
        return text;
    }

    /// Skip a type-alias body, respecting braces/parens/brackets/generics.
    fn skipToSemicolon(this: *Parser) void {
        var depth: i32 = 0;
        while (true) {
            const tok = this.current_token;
            if (depth == 0 and (tok.type == .Semicolon or tok.type == .EOF or tok.type == .RBrace)) {
                if (tok.type == .Semicolon) this.nextToken();
                return;
            }
            switch (tok.type) {
                .LBrace, .LParen, .LBracket, .LessThan => depth += 1,
                .RBrace, .RParen, .RBracket, .GreaterThan => {
                    if (depth > 0) depth -= 1;
                },
                else => {},
            }
            this.nextToken();
        }
    }

    fn skipAngleBrackets(this: *Parser) void {
        if (this.current_token.type != .LessThan) return;
        var depth: i32 = 0;
        while (this.current_token.type != .EOF) {
            switch (this.current_token.type) {
                .LessThan => depth += 1,
                .GreaterThan => depth -= 1,
                .RightShift => depth -= 2,
                else => {},
            }
            this.nextToken();
            if (depth <= 0) return;
        }
    }

    fn skipBalancedBraces(this: *Parser) void {
        if (this.current_token.type != .LBrace) return;
        var depth: usize = 0;
        while (this.current_token.type != .EOF) {
            if (this.current_token.type == .LBrace) depth += 1;
            if (this.current_token.type == .RBrace) {
                depth -= 1;
                this.nextToken();
                if (depth == 0) return;
                continue;
            }
            this.nextToken();
        }
    }

    fn skipTypeAlias(this: *Parser) void {
        this.nextToken(); // consume 'type'
        while (this.current_token.type != .Assign and this.current_token.type != .EOF) this.nextToken();
        if (this.current_token.type == .Assign) this.nextToken();
        this.skipToSemicolon();
    }

    fn skipInterface(this: *Parser) void {
        this.nextToken(); // consume 'interface'
        while (this.current_token.type != .LBrace and this.current_token.type != .EOF) this.nextToken();
        this.skipBalancedBraces();
        if (this.current_token.type == .Semicolon) this.nextToken();
    }

    fn skipAmbientDeclaration(this: *Parser) void {
        this.nextToken(); // consume 'declare'/'namespace'/'module'
        if (this.current_token.type == .Identifier) this.nextToken();
        while (this.current_token.type == .Dot) {
            this.nextToken();
            if (this.current_token.type == .Identifier) this.nextToken();
        }
        if (this.current_token.type == .LBrace) {
            this.skipBalancedBraces();
        } else {
            this.skipToSemicolon();
        }
    }

    /// TypeScript `enum` / `const enum`. Desugars to a runtime object plus
    /// reverse mappings for numeric members:
    ///   enum Color { Red, Green = 5 }  →
    ///   var Color = { Red: 0, Green: 5 }; Color[0] = "Red"; Color[5] = "Green";
    /// `const enum` uses the same runtime representation (documented P0
    /// deviation). Members whose initializer is not an integer literal keep
    /// their forward value but get no reverse mapping.
    fn parseEnumDeclaration(this: *Parser) anyerror!*ast.Node {
        this.nextToken(); // consume 'enum'
        if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
        const name = this.current_token.literal;
        this.nextToken();
        if (this.current_token.type != .LBrace) return error.ExpectedLBrace;
        this.nextToken();

        var props = try std.ArrayList(ast.Property).initCapacity(this.allocator, 8);
        defer props.deinit(this.allocator);
        var reverse = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
        defer reverse.deinit(this.allocator);

        var next_auto: ?i64 = 0;
        while (this.current_token.type != .RBrace and this.current_token.type != .EOF) {
            const member_name: []const u8 = switch (this.current_token.type) {
                .Identifier, .String => this.current_token.literal,
                else => return error.ExpectedIdentifier,
            };
            this.nextToken();

            var value_node: *ast.Node = undefined;
            if (this.current_token.type == .Assign) {
                this.nextToken();
                value_node = try this.parseExpression();
                next_auto = if (value_node.* == .IntegerLiteral) value_node.IntegerLiteral.value + 1 else null;
            } else {
                const auto = next_auto orelse return error.ExpectedEnumInitializer;
                value_node = try this.allocator.create(ast.Node);
                value_node.* = .{ .IntegerLiteral = .{ .value = auto } };
                next_auto = auto + 1;
            }
            try props.append(this.allocator, .{ .key = member_name, .value = value_node });

            if (value_node.* == .IntegerLiteral) {
                const object = try this.allocator.create(ast.Node);
                object.* = .{ .Identifier = .{ .name = name } };
                const key = try std.fmt.allocPrint(this.allocator, "{d}", .{value_node.IntegerLiteral.value});
                const text = try this.allocator.create(ast.Node);
                text.* = .{ .StringLiteral = .{ .value = member_name } };
                const assignment = try this.allocator.create(ast.Node);
                assignment.* = .{ .PropertySet = .{ .object = object, .key = key, .value = text } };
                try reverse.append(this.allocator, assignment);
            }

            if (this.current_token.type == .Comma) this.nextToken();
        }
        if (this.current_token.type != .RBrace) return error.ExpectedRBrace;
        this.nextToken();
        if (this.current_token.type == .Semicolon) this.nextToken();

        const object_node = try this.allocator.create(ast.Node);
        object_node.* = .{ .ObjectLiteral = .{ .properties = try props.toOwnedSlice(this.allocator) } };
        const declaration = try this.allocator.create(ast.Node);
        declaration.* = .{ .VariableDeclaration = .{ .name = name, .value = object_node } };

        var statements = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 1 + reverse.items.len);
        defer statements.deinit(this.allocator);
        try statements.append(this.allocator, declaration);
        try statements.appendSlice(this.allocator, reverse.items);
        const block = try this.allocator.create(ast.Node);
        block.* = .{ .BlockStatement = .{
            .statements = try statements.toOwnedSlice(this.allocator),
            .is_scope = false,
        } };
        return block;
    }

    fn parseConstantDeclaration(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'const'
        return this.parseDeclarationList(.Const);
    }

    fn parseVariableDeclaration(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'var'
        return this.parseDeclarationList(.Var);
    }

    fn parseUsingDeclaration(this: *Parser, is_async: bool) !*ast.Node {
        if (is_async) this.nextToken(); // consume 'await'
        this.nextToken(); // consume 'using'
        if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
        const name = this.current_token.literal;
        this.nextToken(); // consume identifier
        var type_annotation: ?[]const u8 = null;
        var type_line: usize = 0;
        if (this.current_token.type == .Colon) {
            type_line = this.current_token.line;
            type_annotation = try this.parseTypeAnnotation();
        }
        if (this.current_token.type != .Assign) return error.ExpectedAssign;
        this.nextToken(); // consume '='
        const value = try this.parseExpression();
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .UsingDeclaration = .{
            .name = name,
            .value = value,
            .type_annotation = type_annotation,
            .type_line = type_line,
            .is_async = is_async,
        } };
        return node;
    }

    /// Whether the `let` starting the current statement begins a lexical
    /// declaration (next token can start a binding) rather than being the
    /// identifier `let` in an expression statement.
    fn letStatementStartsDeclaration(this: *Parser) bool {
        return switch (this.peek_token.type) {
            .Identifier, .Let, .LBrace, .LBracket, .Async, .Yield, .Await, .Static, .From, .As, .Get, .Set, .Of, .Match, .Using => true,
            else => false,
        };
    }

    fn parseLetDeclaration(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'let'
        return this.parseDeclarationList(.Let);
    }

    /// Parse one or more declarators. Each declarator may omit its
    /// initializer (`var a, b;`), and all declarators in the list are
    /// returned as a non-scoping block so evaluation order is preserved.
    fn parseDeclarationList(this: *Parser, kind: TokenType) !*ast.Node {
        const first = try this.parseDeclarator(kind);
        if (this.current_token.type != .Comma) return first;

        var stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 4);
        defer stmts.deinit(this.allocator);
        try stmts.append(this.allocator, first);
        while (this.current_token.type == .Comma) {
            this.nextToken(); // consume ','
            try stmts.append(this.allocator, try this.parseDeclarator(kind));
        }
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BlockStatement = .{ .statements = try stmts.toOwnedSlice(this.allocator), .is_scope = false } };
        return node;
    }

    fn parseDeclarator(this: *Parser, kind: TokenType) !*ast.Node {
        if (this.current_token.type == .LBracket or this.current_token.type == .LBrace) {
            return this.parseDestructuredDecl(kind);
        }
        switch (this.current_token.type) {
            .Identifier, .Async, .From, .As, .Get, .Set, .Of, .Static, .Yield, .Await, .Let, .Match, .Using => {},
            else => return error.ExpectedIdentifier,
        }
        const name = this.current_token.literal;
        if (this.strict_mode and (std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "arguments") or isStrictReservedName(name))) {
            return error.InvalidBindingName;
        }
        // `let` as a binding name: lexical declarations may never use it;
        // `var let` is allowed in sloppy code only.
        if (std.mem.eql(u8, name, "let") and (kind != .Var or this.strict_mode)) {
            return error.InvalidBindingName;
        }
        this.nextToken(); // consume identifier
        var type_annotation: ?[]const u8 = null;
        var type_line: usize = 0;
        if (this.current_token.type == .Colon) {
            type_line = this.current_token.line;
            type_annotation = try this.parseTypeAnnotation();
        }
        var value: ?*ast.Node = null;
        if (this.current_token.type == .Assign) {
            this.nextToken(); // consume '='
            value = try this.parseExpression();
        }
        if (kind == .Const and value == null) return error.ExpectedAssign;
        const node = try this.allocator.create(ast.Node);
        node.* = switch (kind) {
            .Var => .{ .VariableDeclaration = .{ .name = name, .value = value, .type_annotation = type_annotation, .type_line = type_line } },
            .Let => .{ .LetDeclaration = .{ .name = name, .value = value, .type_annotation = type_annotation, .type_line = type_line } },
            .Const => .{ .ConstantDeclaration = .{ .name = name, .value = value, .type_annotation = type_annotation, .type_line = type_line } },
            else => unreachable,
        };
        return node;
    }

    fn parseBlockStatement(this: *Parser) !*ast.Node {
        return this.parseBlockBody(false);
    }

    /// Parses `{ ... }`. When `allow_directives` is set (function bodies) the
    /// directive prologue can turn on strict mode for the rest of the block,
    /// and the resulting mode is reported through `last_function_body_strict`.
    fn parseBlockBody(this: *Parser, allow_directives: bool) !*ast.Node {
        const saved_strict = this.strict_mode;
        defer this.strict_mode = saved_strict;
        this.nextToken(); // consume '{'
        var statements = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
        defer statements.deinit(this.allocator);

        var in_prologue = allow_directives;
        while (this.current_token.type != .RBrace and this.current_token.type != .EOF) {
            const stmt = try this.parseStatement();
            if (in_prologue) {
                if (stmt.* == .StringLiteral and !stmt.StringLiteral.from_template and !stmt.StringLiteral.parenthesized and !stmt.StringLiteral.has_escape) {
                    if (std.mem.eql(u8, stmt.StringLiteral.value, "use strict")) {
                        for (statements.items) |prev| {
                            if (prev.* == .StringLiteral and prev.StringLiteral.has_legacy_octal) return error.InvalidOctalEscape;
                        }
                        if (stmt.StringLiteral.has_legacy_octal) return error.InvalidOctalEscape;
                        this.strict_mode = true;
                    }
                } else {
                    in_prologue = false;
                }
            }
            try statements.append(this.allocator, stmt);
            // Consume semicolon if present
            if (this.current_token.type == .Semicolon) {
                this.nextToken();
            }
        }

        this.nextToken(); // consume '}'

        if (allow_directives) this.last_function_body_strict = this.strict_mode;

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BlockStatement = .{
            .statements = try statements.toOwnedSlice(this.allocator),
        } };
        return node;
    }

    fn parsePrecedece(this: *Parser, precedence: ast.Precedence) !*ast.Node {
        var left = try this.parsePrimary();
        var left_parenthesized = this.last_primary_parenthesized;

        while (@backingInt(precedence) < @backingInt(ast.getTokenPrecedence(this.current_token.type))) {
            const op = this.current_token.type;
            this.nextToken();
            var next_precedence = ast.getTokenPrecedence(op);
            // Right-associative operators take their right-hand side one
            // precedence level lower, so the recursion binds to the right.
            if (isRightAssociative(op) and @backingInt(next_precedence) > 0) {
                next_precedence = @fromBackingInt(@intCast(@backingInt(next_precedence) - 1));
            }
            const right = try this.parsePrecedece(next_precedence);

            if (@backingInt(ast.getTokenPrecedence(op)) == @backingInt(ast.Precedence.Assign) and this.isRestrictedStrictName(left)) {
                return error.InvalidAssignmentTarget;
            }

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .BinaryExpression = .{
                .left = left,
                .operator = op,
                .right = right,
                .parenthesized_lhs = left_parenthesized and op == .Assign,
            } };

            left = node;
            left_parenthesized = false;
        }

        // Ternary operator: `condition ? consequent : alternate`.
        // We allow the ternary at `.lowest` and `.Assign` precedence levels.
        // At `.lowest` it acts as the top-level expression (all higher-precedence
        // binary operators have already been folded into `left`). At `.Assign` it
        // lets us parse the RHS of an assignment as a full ternary expression,
        // e.g. `q = (p % 2 == 0) ? q + 1 : q - 1` must parse as
        // `q = ((p % 2 == 0) ? q + 1 : q - 1)` rather than
        // `(q = (p % 2 == 0)) ? q + 1 : q - 1`.
        if (@backingInt(precedence) <= @backingInt(ast.Precedence.Assign) and this.current_token.type == .Question) {
            this.nextToken(); // consume '?'
            const consequent = try this.parsePrecedece(.lowest);
            if (this.current_token.type != .Colon) {
                ast.freeAst(this.allocator, consequent);
                ast.freeAst(this.allocator, left);
                return error.ExpectedColon;
            }
            this.nextToken(); // consume ':'
            const alternate = try this.parsePrecedece(.lowest);

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ConditionalExpression = .{
                .condition = left,
                .consequent = consequent,
                .alternate = alternate,
            } };
            return node;
        }

        return left;
    }

    fn parsePrimary(this: *Parser) !*ast.Node {
        this.last_primary_parenthesized = false;
        var base: *ast.Node = undefined;
        switch (this.current_token.type) {
            .Hash => {
                this.nextToken(); // consume '#'
                if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
                const pname = try std.fmt.allocPrint(this.allocator, "#{s}", .{this.current_token.literal});
                this.nextToken(); // consume name
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .PrivateNameRef = .{ .name = pname } };
                base = node;
            },
            .Integer => base = try this.parseIntegerLiteral(),
            .Float => base = try this.parseFloatLiteral(),
            .BigInt => base = try this.parseBigIntLiteral(),
            .String => base = try this.parseStringLiteral(),
            .TemplateString => base = try this.parseTemplateString(),
            .True => base = try this.parseBooleanLiteral(true),
            .False => base = try this.parseBooleanLiteral(false),
            .Null, .Undefined => {
                const node = try this.allocator.create(ast.Node);
                if (this.current_token.type == .Null) {
                    node.* = .{ .NullLiteral = .{} };
                } else {
                    node.* = .{ .VoidLiteral = .{} };
                }
                this.nextToken();
                base = node;
            },
            .LBracket => {
                // Try array destructuring assignment in expression context: [a, b] = expr
                // Use backtracking: save state, try parsing as destructured assign;
                // if it doesn't end with '=', backtrack and parse as array literal.
                const saved_lexer_expr = this.lexer.*;
                const saved_current_expr = this.current_token;
                const saved_peek_expr = this.peek_token;

                if (this.parseDestructuredAssign()) |result| {
                    return result;
                } else |_| {
                    this.lexer.* = saved_lexer_expr;
                    this.current_token = saved_current_expr;
                    this.peek_token = saved_peek_expr;
                    base = try this.parseArrayLiteral();
                }
            },
            .LBrace => {
                // `{a, b} = obj` is a destructuring assignment; backtrack to
                // an object literal when no trailing `=` follows the pattern.
                const saved_lexer_expr = this.lexer.*;
                const saved_current_expr = this.current_token;
                const saved_peek_expr = this.peek_token;
                if (this.parseDestructuredAssign()) |result| {
                    return result;
                } else |_| {
                    this.lexer.* = saved_lexer_expr;
                    this.current_token = saved_current_expr;
                    this.peek_token = saved_peek_expr;
                    base = try this.parseObjectLiteral();
                }
            },
            .Class => base = try this.parseClass(false),
            .Super => {
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .Identifier = .{ .name = "super" } };
                this.nextToken();
                base = node;
            },
            .Regex => {
                // A regex literal is sugar for the RegExp constructor: the
                // pattern and flags are passed as raw strings so backslashes
                // keep their literal meaning.
                const pattern_token = this.current_token;
                this.nextToken(); // consume the regex literal
                const callee = try this.allocator.create(ast.Node);
                callee.* = .{ .Identifier = .{ .name = "RegExp" } };
                const args = try this.allocator.alloc(*ast.Node, 2);
                args[0] = try this.allocator.create(ast.Node);
                args[0].* = .{ .StringLiteral = .{ .value = pattern_token.literal } };
                args[1] = try this.allocator.create(ast.Node);
                args[1].* = .{ .StringLiteral = .{ .value = pattern_token.regex_flags } };
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .NewExpression = .{ .callee = callee, .arguments = args, .line = pattern_token.line } };
                base = node;
            },
            .Identifier, .Let, .Match, .Using, .Get, .Set, .Static, .From, .As, .Of => {
                // `let` is an identifier only in sloppy code; strict code
                // reserves it, so a reference is an early SyntaxError.
                if (this.current_token.type == .Let and this.strict_mode) return error.UnexpectedToken;
                if (this.strict_mode and isStrictReservedName(this.current_token.literal)) return error.UnexpectedToken;
                const ident_start = this.current_token.start;
                const ident_line = this.current_token.line;
                base = try this.parseIdentifier();
                // Typed single-parameter arrow: `x: number => ...`.
                if (this.current_token.type == .Colon) {
                    const saved_lexer = this.lexer.*;
                    const saved_current = this.current_token;
                    const saved_peek = this.peek_token;
                    const saved_line = this.last_token_line;
                    this.nextToken(); // consume ':'
                    _ = this.skipTypeText() catch "";
                    if (this.current_token.type == .Arrow) {
                        const param_name = base.Identifier.name;
                        this.nextToken(); // consume '=>'
                        const body = if (this.current_token.type == .LBrace) try this.parseBlockStatement() else try this.parseExpression();
                        const node = try this.allocator.create(ast.Node);
                        node.* = .{ .ArrowFunction = .{
                            .parameters = try this.allocator.dupe([]const u8, &.{param_name}),
                            .body = body,
                            .source_start = ident_start,
                            .source = this.lexer.input,
                            .source_end = this.last_token_end,
                        } };
                        return node;
                    }
                    this.lexer.* = saved_lexer;
                    this.current_token = saved_current;
                    this.peek_token = saved_peek;
                    this.last_token_line = saved_line;
                }
                // Detect single-param arrow: identifier followed immediately
                // by `=>` on the same line (no LineTerminator allowed).
                if (this.current_token.type == .Arrow and this.current_token.line == ident_line) {
                    const param_name = base.Identifier.name;
                    if (this.strict_mode and isStrictReservedName(param_name)) return error.InvalidParameterName;
                    this.nextToken(); // consume '=>'
                    const body = if (this.current_token.type == .LBrace) try this.parseBlockStatement() else try this.parseExpression();
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .ArrowFunction = .{
                        .parameters = try this.allocator.dupe([]const u8, &.{param_name}),
                        .body = body,
                        .source_start = ident_start,
                        .source = this.lexer.input,
                        .source_end = this.last_token_end,
                    } };
                    return node;
                }
            },
            .LessThan => {
                // Generic arrow: `<T>(x: T) => ...`.
                const saved_lexer = this.lexer.*;
                const saved_current = this.current_token;
                const saved_peek = this.peek_token;
                this.skipAngleBrackets();
                if (this.current_token.type == .LParen) {
                    return try this.parseArrowFunction();
                }
                this.lexer.* = saved_lexer;
                this.current_token = saved_current;
                this.peek_token = saved_peek;
                return error.UnexpectedToken;
            },
            .Fn => {
                this.pending_function_expression = true;
                base = try this.parseFunctionDeclaration();
            },
            .Yield => {
                if (this.generator_depth == 0) {
                    if (this.strict_mode) return error.UnexpectedToken;
                    base = try this.makeIdentNode("yield");
                    this.nextToken(); // consume identifier-like 'yield'
                } else {
                    base = try this.parseYieldExpression();
                }
            },
            .Await => {
                if (this.function_depth > 0 and this.async_depth == 0) {
                    base = try this.makeIdentNode("await");
                    this.nextToken(); // consume identifier-like 'await'
                } else {
                    this.nextToken(); // consume 'await'
                    const value = try this.parsePrimary();
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .AwaitExpression = .{ .value = value } };
                    base = node;
                }
            },
            .Async => {
                if (this.isAsyncSyntaxStart()) {
                    this.pending_function_expression = true;
                    base = try this.parseAsyncFunctionOrArrow();
                } else {
                    this.nextToken(); // consume contextual keyword as identifier
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .Identifier = .{ .name = "async" } };
                    base = node;
                }
            },
            .New => {
                this.nextToken(); // consume 'new'
                if (this.current_token.type == .Dot) {
                    if (this.function_depth == 0) return error.UnexpectedToken;
                    this.nextToken(); // consume '.'
                    if (this.current_token.type != .Identifier or
                        !std.mem.eql(u8, this.current_token.literal, "target"))
                    {
                        return error.ExpectedIdentifier;
                    }
                    this.nextToken(); // consume 'target'
                    const meta = try this.allocator.create(ast.Node);
                    meta.* = .{ .NewTargetExpression = {} };
                    base = meta;
                } else {
                    // Parse a callee: an identifier with dotted members, or a
                    // primary expression such as `new function () {}`.
                    var callee: *ast.Node = undefined;
                    if (this.current_token.type == .Fn) {
                        this.pending_function_expression = true;
                        callee = try this.parseFunctionDeclaration();
                    } else if (this.current_token.type != .Identifier) {
                        callee = try this.parsePrimary();
                    } else {
                        if (this.current_token.type != .Identifier) {
                            return error.ExpectedIdentifier;
                        }
                        const callee_name = this.current_token.literal;
                        this.nextToken(); // consume identifier
                        callee = try this.allocator.create(ast.Node);
                        callee.* = .{ .Identifier = .{ .name = callee_name } };
                        while (this.current_token.type == .Dot) {
                            this.nextToken(); // consume '.'
                            if (this.current_token.type != .Identifier) {
                                return error.ExpectedIdentifier;
                            }
                            const property = this.current_token.literal;
                            this.nextToken(); // consume property
                            const member = try this.allocator.create(ast.Node);
                            member.* = .{ .MemberAccess = .{ .object = callee, .property = property } };
                            callee = member;
                        }
                    }
                    if (this.current_token.type == .LessThan) {
                        const saved_lexer = this.lexer.*;
                        const saved_current = this.current_token;
                        const saved_peek = this.peek_token;
                        this.skipAngleBrackets();
                        if (this.current_token.type != .LParen) {
                            this.lexer.* = saved_lexer;
                            this.current_token = saved_current;
                            this.peek_token = saved_peek;
                        }
                    }
                    if (this.current_token.type == .TemplateString) {
                        callee = try this.parseTaggedTemplate(callee);
                    }
                    const new_line = this.current_token.line;
                    var arguments: []*ast.Node = &.{};
                    if (this.current_token.type == .LParen) {
                        this.nextToken(); // consume '('
                        var args = try this.parseCallArguments();
                        defer args.deinit(this.allocator);
                        arguments = try args.toOwnedSlice(this.allocator);
                        this.nextToken(); // consume ')'
                    }
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .NewExpression = .{
                        .callee = callee,
                        .arguments = arguments,
                        .line = new_line,
                    } };
                    base = node;
                }
            },
            .LParen => {
                // Try arrow function first; if it fails, try destructuring;
                // if that also fails, parse as grouped expression.
                const saved_lexer = this.lexer.*;
                const saved_current = this.current_token;
                const saved_peek = this.peek_token;

                if (this.parseArrowFunction()) |result| {
                    base = result;
                } else |_| {
                    this.lexer.* = saved_lexer;
                    this.current_token = saved_current;
                    this.peek_token = saved_peek;

                    // Try parenthesized destructuring: ({a, b} = expr) or ([a, b] = expr)
                    if (this.parseParenthesizedDestructuredAssign()) |result| {
                        return result;
                    } else |_| {
                        // Parse as grouped expression
                        this.lexer.* = saved_lexer;
                        this.current_token = saved_current;
                        this.peek_token = saved_peek;
                        this.nextToken(); // consume '('
                        base = try this.parseCommaExpression();
                        // A parenthesized string is not a directive.
                        if (base.* == .StringLiteral) base.StringLiteral.parenthesized = true;
                        if (this.current_token.type != .RParen) {
                            return error.ExpectedRParen;
                        }
                        this.nextToken(); // consume ')'
                        this.last_primary_parenthesized = true;
                    }
                }
            },
            .Increment => {
                // Handle pre-increment operator like ++i, ++obj.x, ++arr[0]
                this.nextToken(); // consume '++'
                const operand = try this.parsePrimary();
                if (!isValidLhs(operand)) return error.InvalidAssignmentTarget;
                if (this.isRestrictedStrictName(operand)) return error.InvalidAssignmentTarget;
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .UpdateExpression = .{
                    .operand = operand,
                    .prefix = true,
                    .operator = .Increment,
                } };
                return node;
            },
            .Plus => {
                // Unary plus: ToNumber(operand). Desugar to `operand - 0`
                // so the existing numeric coercion path handles strings,
                // booleans, null, undefined and BigInt errors.
                this.nextToken();
                const operand = try this.parsePrimary();
                return try this.parseBinaryExpression(operand.*, .Minus, .{ .IntegerLiteral = .{ .value = 0 } });
            },
            .Minus => {
                // Unary minus: -literal, -identifier, -(expr), etc.
                this.nextToken();
                if (this.current_token.type == .Integer) {
                    const node = try this.allocator.create(ast.Node);
                    const value = try std.fmt.parseInt(i64, this.current_token.literal, 10);
                    // `-0` must stay a negative zero float; negating the
                    // integer zero would lose the sign.
                    if (value == 0) {
                        node.* = .{ .FloatLiteral = .{ .value = -0.0 } };
                    } else {
                        node.* = .{ .IntegerLiteral = .{ .value = -value } };
                    }
                    this.nextToken();
                    return node;
                } else if (this.current_token.type == .Float) {
                    const node = try this.allocator.create(ast.Node);
                    const value = try std.fmt.parseFloat(f64, this.current_token.literal);
                    node.* = .{ .FloatLiteral = .{ .value = -value } };
                    this.nextToken();
                    return node;
                } else {
                    // Generic unary minus: build `0 - operand` so the runtime
                    // can rely on the existing BinaryExpression path. The
                    // operand itself is parsed as a primary expression so we
                    // support things like `-n`, `-obj.value`, `-arr[0]`,
                    // `-(a + b)`, etc.
                    const operand = try this.parsePrimary();
                    return try this.parseBinaryExpression(.{ .IntegerLiteral = .{ .value = 0 } }, .Minus, operand.*);
                }
            },
            .Decrement => {
                // Handle pre-decrement operator like --i, --obj.x, --arr[0]
                this.nextToken(); // consume '--'
                const operand = try this.parsePrimary();
                if (!isValidLhs(operand)) return error.InvalidAssignmentTarget;
                if (this.isRestrictedStrictName(operand)) return error.InvalidAssignmentTarget;
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .UpdateExpression = .{
                    .operand = operand,
                    .prefix = true,
                    .operator = .Decrement,
                } };
                return node;
            },
            .Not => {
                // Handle logical NOT operator like !x
                this.nextToken();
                const expr = try this.parsePrimary();
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .BinaryExpression = .{
                    .left = try this.allocator.create(ast.Node),
                    .operator = .Not,
                    .right = expr,
                } };
                node.BinaryExpression.left.* = .{ .BooleanLiteral = .{ .value = false } };
                return node;
            },
            .Import => {
                // import.meta expression
                this.nextToken(); // consume 'import'
                if (this.current_token.type == .Dot and this.peek_token.type == .Identifier and
                    std.mem.eql(u8, this.peek_token.literal, "meta"))
                {
                    this.nextToken(); // consume '.'
                    this.nextToken(); // consume 'meta'
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .ImportMetaExpression = .{} };
                    base = node;
                } else if (this.current_token.type == .LParen) {
                    this.nextToken(); // consume '('
                    var module_path: []const u8 = "";
                    var specifier_expr: ?*ast.Node = null;
                    if (this.current_token.type == .String) {
                        module_path = this.current_token.literal;
                        this.nextToken(); // consume string
                    } else {
                        specifier_expr = try this.parseExpression();
                    }
                    // Optional import options/attributes: import(specifier, options).
                    if (this.current_token.type == .Comma) {
                        this.nextToken(); // consume ','
                        _ = try this.parseExpression();
                    }
                    if (this.current_token.type != .RParen) return error.ExpectedRParen;
                    this.nextToken(); // consume ')'
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .DynamicImportExpression = .{ .module_path = module_path, .specifier_expr = specifier_expr } };
                    base = node;
                } else {
                    return error.UnexpectedToken;
                }
            },
            .TypeOf => {
                // Handle typeof operator: typeof expr
                this.nextToken(); // consume 'typeof'
                const expr = try this.parsePrimary();
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .TypeOfExpression = .{ .operand = expr } };
                return node;
            },
            .Delete => {
                // Handle delete operator: delete obj.prop
                this.nextToken(); // consume 'delete'
                const expr = try this.parsePrimary();
                // `delete x` on an unqualified binding is a strict-mode
                // SyntaxError (ES 13.5.1.1).
                if (this.strict_mode and expr.* == .Identifier) return error.InvalidDeleteOperand;
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .DeleteExpression = .{ .operand = expr } };
                return node;
            },
            .Void => {
                // Handle void operator: void expr
                this.nextToken(); // consume 'void'
                const expr = try this.parsePrimary();
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .VoidExpression = .{ .operand = expr } };
                return node;
            },
            .BitNot => {
                // Handle bitwise NOT operator like ~x
                this.nextToken();
                const expr = try this.parsePrimary();
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .BinaryExpression = .{
                    .left = try this.allocator.create(ast.Node),
                    .operator = .BitNot,
                    .right = expr,
                } };
                node.BinaryExpression.left.* = .{ .IntegerLiteral = .{ .value = 0 } };
                return node;
            },
            else => return error.UnexpectedToken,
        }

        // Postfix chain: .prop, [index], (args), ?.prop, ?.[index], ?.(args)
        while (true) {
            if (this.current_token.type == .QuestionDot) {
                base = try this.parseOptionalChainPostfix(base);
            } else if (this.current_token.type == .LBracket and base.* == .OptionalChain) {
                base = try this.parseChainIndexPostfix(base);
            } else if (this.current_token.type == .Dot and base.* == .OptionalChain) {
                base = try this.parseChainDotPostfix(base);
            } else if (this.current_token.type == .LBracket) {
                base = try this.parseArrayIndex(base);
            } else if (this.current_token.type == .Dot) {
                base = try this.parseMemberAccessOrCall(base);
            } else if (this.current_token.type == .LParen and base.* == .OptionalChain) {
                base = try this.parseChainCallPostfix(base);
            } else if (this.current_token.type == .LParen) {
                base = try this.parseFunctionCallFromBase(base);
            } else if (this.current_token.type == .TemplateString) {
                base = try this.parseTaggedTemplate(base);
            } else if (this.current_token.type == .LessThan) {
                // Generic call type arguments: `identity<number>(1)`.
                const saved_lexer = this.lexer.*;
                const saved_current = this.current_token;
                const saved_peek = this.peek_token;
                this.skipAngleBrackets();
                if (this.current_token.type == .LParen) {
                    base = try this.parseFunctionCallFromBase(base);
                } else {
                    this.lexer.* = saved_lexer;
                    this.current_token = saved_current;
                    this.peek_token = saved_peek;
                    break;
                }
            } else if (this.current_token.type == .Not) {
                // Non-null assertion: `value!`.
                this.nextToken();
            } else if (this.current_token.type == .As or
                (this.current_token.type == .Identifier and std.mem.eql(u8, this.current_token.literal, "satisfies")))
            {
                // Type assertions are erased: `value as Type`, `value satisfies Type`.
                this.nextToken();
                _ = this.skipTypeText() catch "";
            } else {
                break;
            }
        }

        // Post-increment: i++, obj.x++, arr[0]++. A LineTerminator
        // between the operand and ++ makes it a prefix operator on the
        // next statement instead (ASI restriction, ES 12.4).
        if (this.current_token.type == .Increment and isValidLhs(base) and this.current_token.line == this.last_token_line) {
            if (this.isRestrictedStrictName(base)) return error.InvalidAssignmentTarget;
            this.nextToken(); // consume ++
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .UpdateExpression = .{
                .operand = base,
                .prefix = false,
                .operator = .Increment,
            } };
            return node;
        }

        // Post-decrement: i--, obj.x--, arr[0]--
        if (this.current_token.type == .Decrement and isValidLhs(base) and this.current_token.line == this.last_token_line) {
            if (this.isRestrictedStrictName(base)) return error.InvalidAssignmentTarget;
            this.nextToken(); // consume --
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .UpdateExpression = .{
                .operand = base,
                .prefix = false,
                .operator = .Decrement,
            } };
            return node;
        }

        return base;
    }

    /// FutureReservedWords that strict mode forbids as binding names
    /// (in sloppy mode most of them are ordinary identifiers).
    fn isStrictReservedName(name: []const u8) bool {
        return std.mem.eql(u8, name, "implements") or
            std.mem.eql(u8, name, "interface") or
            std.mem.eql(u8, name, "let") or
            std.mem.eql(u8, name, "package") or
            std.mem.eql(u8, name, "private") or
            std.mem.eql(u8, name, "protected") or
            std.mem.eql(u8, name, "public") or
            std.mem.eql(u8, name, "static") or
            std.mem.eql(u8, name, "using") or
            std.mem.eql(u8, name, "yield");
    }

    /// `eval` and `arguments` may not be assigned to, updated, or used as
    /// binding names in strict mode.
    fn isRestrictedStrictName(this: *Parser, node: *ast.Node) bool {
        if (!this.strict_mode or node.* != .Identifier) return false;
        return std.mem.eql(u8, node.Identifier.name, "eval") or
            std.mem.eql(u8, node.Identifier.name, "arguments");
    }

    fn isValidLhs(node: *const ast.Node) bool {
        return switch (node.*) {
            .Identifier, .MemberAccess, .ArrayIndex => true,
            else => false,
        };
    }

    fn parseBinaryExpression(this: *Parser, left: ast.Node, op: TokenType, right: ast.Node) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BinaryExpression = .{
            .left = try this.allocator.create(ast.Node),
            .operator = op,
            .right = try this.allocator.create(ast.Node),
        } };
        node.BinaryExpression.left.* = left;
        node.BinaryExpression.right.* = right;
        return node;
    }

    fn parseIntegerLiteral(this: *Parser) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        const literal = this.current_token.literal;
        // Legacy octal (`010`) and non-octal decimal (`08`) literals are
        // Annex B syntax: allowed in sloppy mode, rejected in strict mode.
        if (literal.len > 1 and literal[0] == '0' and literal[1] >= '0' and literal[1] <= '9') {
            if (this.strict_mode) return error.InvalidNumericLiteral;
            const all_octal = for (literal[1..]) |c| {
                if (c < '0' or c > '7') break false;
            } else true;
            const value = try std.fmt.parseInt(i64, literal, if (all_octal) 8 else 10);
            node.* = .{ .IntegerLiteral = .{ .value = value } };
            this.nextToken();
            return node;
        }
        // Detect base from prefix: 0x=hex, 0o=octal, 0b=binary, otherwise decimal
        const base: u8 = if (literal.len >= 2 and literal[0] == '0') switch (literal[1]) {
            'x', 'X' => 16,
            'o', 'O' => 8,
            'b', 'B' => 2,
            else => 10,
        } else 10;
        const digits = if (base != 10) literal[2..] else literal;
        const value = try std.fmt.parseInt(i64, digits, base);
        node.* = .{ .IntegerLiteral = .{ .value = value } };
        this.nextToken();
        return node;
    }

    fn parseFloatLiteral(this: *Parser) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        const value = try std.fmt.parseFloat(f64, this.current_token.literal);
        node.* = .{ .FloatLiteral = .{ .value = value } };
        this.nextToken();
        return node;
    }

    fn parseBigIntLiteral(this: *Parser) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        // Literal already has the trailing 'n' stripped by the lexer.
        const digits = try this.allocator.dupe(u8, this.current_token.literal);
        node.* = .{ .BigIntLiteral = .{ .value = digits } };
        this.nextToken();
        return node;
    }

    fn isHexDigit(c: u8) bool {
        return switch (c) {
            '0'...'9', 'a'...'f', 'A'...'F' => true,
            else => false,
        };
    }

    fn isHexDigits(slice: []const u8) bool {
        for (slice) |c| if (!isHexDigit(c)) return false;
        return true;
    }

    fn encodeSurrogate(cp: u21) [3]u8 {
        return [_]u8{
            @as(u8, 0xE0) | @as(u8, @intCast((cp >> 12) & 0x0F)),
            @as(u8, 0x80) | @as(u8, @intCast((cp >> 6) & 0x3F)),
            @as(u8, 0x80) | @as(u8, @intCast(cp & 0x3F)),
        };
    }

    /// Whether the raw string source contains a legacy octal escape
    /// (`\0` before a digit, or `\1`..`\7`): valid in sloppy strings,
    /// an early SyntaxError in strict code (templates never allow them).
    fn rawHasLegacyOctalEscape(raw: []const u8) bool {
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] == '\\' and i + 1 < raw.len) {
                const c = raw[i + 1];
                if (c >= '1' and c <= '7') return true;
                if (c == '0' and i + 2 < raw.len and raw[i + 2] >= '0' and raw[i + 2] <= '9') return true;
                i += 2;
                continue;
            }
            i += 1;
        }
        return false;
    }

    fn parseStringLiteral(this: *Parser) !*ast.Node {
        const raw = this.current_token.literal;
        const legacy_octal = rawHasLegacyOctalEscape(raw);
        if (legacy_octal and this.strict_mode) return error.InvalidOctalEscape;
        const node = try this.allocator.create(ast.Node);
        node.* = if (std.mem.indexOfScalar(u8, raw, '\\')) |_|
            .{ .StringLiteral = .{ .value = try this.processStringEscapes(raw), .has_legacy_octal = legacy_octal, .has_escape = true } }
        else
            .{ .StringLiteral = .{ .value = raw, .has_legacy_octal = legacy_octal } };
        this.nextToken();
        return node;
    }

    /// Template literals are desugared into a left-associative `+` chain of
    /// string literals and expressions, so both engines work unchanged.
    fn parseTemplateString(this: *Parser) !*ast.Node {
        const raw = this.current_token.literal;
        if (std.mem.indexOf(u8, raw, "${") == null) {
            const node = try this.allocator.create(ast.Node);
            node.* = if (std.mem.indexOfScalar(u8, raw, '\\')) |_|
                .{ .StringLiteral = .{ .value = try this.templateCooked(raw), .from_template = true } }
            else
                .{ .StringLiteral = .{ .value = raw, .from_template = true } };
            this.nextToken();
            return node;
        }

        var chain: ?*ast.Node = null;
        var lit_start: usize = 0;
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] == '\\') {
                i += if (i + 1 < raw.len) 2 else 1;
                continue;
            }
            if (raw[i] == '$' and i + 1 < raw.len and raw[i + 1] == '{') {
                chain = try this.templateAppendString(chain, raw[lit_start..i]);
                const expr_start = i + 2;
                const close = findTemplateExprEnd(raw, expr_start) orelse return error.UnterminatedTemplate;
                chain = try this.templateAppendExpression(chain, raw[expr_start..close]);
                i = close + 1;
                lit_start = i;
                continue;
            }
            i += 1;
        }
        chain = try this.templateAppendString(chain, raw[lit_start..]);
        this.nextToken();
        return chain.?;
    }

    /// Tagged templates are desugared into a direct call whose first argument
    /// is a template object. This keeps the tree-walk evaluator and the VM
    /// unchanged while enabling `String.raw` and user-defined tags.
    fn parseTaggedTemplate(this: *Parser, tag: *ast.Node) !*ast.Node {
        const raw = this.current_token.literal;
        var segments = std.ArrayList([]const u8).empty;
        defer segments.deinit(this.allocator);
        var expressions = std.ArrayList(*ast.Node).empty;
        defer expressions.deinit(this.allocator);
        var lit_start: usize = 0;
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] == '\\') {
                i += if (i + 1 < raw.len) 2 else 1;
                continue;
            }
            if (raw[i] == '$' and i + 1 < raw.len and raw[i + 1] == '{') {
                try segments.append(this.allocator, raw[lit_start..i]);
                const expr_start = i + 2;
                const close = findTemplateExprEnd(raw, expr_start) orelse return error.UnterminatedTemplate;
                const source = raw[expr_start..close];
                var sub_lexer = Lexer.init(source);
                var sub = Parser{
                    .lexer = &sub_lexer,
                    .current_token = undefined,
                    .peek_token = undefined,
                    .allocator = this.allocator,
                    .arena = this.arena,
                    .arena_child = this.arena_child,
                };
                sub.nextToken();
                sub.nextToken();
                const expr = sub.parseCommaExpression() catch return error.InvalidTemplateExpression;
                if (sub.current_token.type != .EOF) return error.InvalidTemplateExpression;
                try expressions.append(this.allocator, expr);
                i = close + 1;
                lit_start = i;
                continue;
            }
            i += 1;
        }
        try segments.append(this.allocator, raw[lit_start..]);

        var raw_elements = std.ArrayList(*ast.Node).empty;
        defer raw_elements.deinit(this.allocator);
        var props = std.ArrayList(ast.Property).empty;
        defer props.deinit(this.allocator);
        for (segments.items, 0..) |segment, index| {
            const raw_node = try this.allocator.create(ast.Node);
            raw_node.* = .{ .StringLiteral = .{ .value = segment } };
            try raw_elements.append(this.allocator, raw_node);

            const cooked_node = try this.allocator.create(ast.Node);
            if (hasInvalidTemplateEscape(segment)) {
                cooked_node.* = .{ .VoidLiteral = .{} };
            } else if (std.mem.indexOfScalar(u8, segment, '\\')) |_| {
                cooked_node.* = .{ .StringLiteral = .{ .value = try this.processStringEscapes(segment) } };
            } else {
                cooked_node.* = .{ .StringLiteral = .{ .value = segment } };
            }
            const key = try std.fmt.allocPrint(this.allocator, "{d}", .{index});
            try props.append(this.allocator, .{ .key = key, .value = cooked_node });
        }

        const raw_array = try this.allocator.create(ast.Node);
        raw_array.* = .{ .ArrayLiteral = .{ .elements = try raw_elements.toOwnedSlice(this.allocator) } };
        try props.append(this.allocator, .{ .key = "raw", .value = raw_array });
        const length_node = try this.allocator.create(ast.Node);
        length_node.* = .{ .IntegerLiteral = .{ .value = @intCast(segments.items.len) } };
        try props.append(this.allocator, .{ .key = "length", .value = length_node });

        const template_obj = try this.allocator.create(ast.Node);
        template_obj.* = .{ .ObjectLiteral = .{ .properties = try props.toOwnedSlice(this.allocator), .is_template = true } };

        var args = std.ArrayList(*ast.Node).empty;
        defer args.deinit(this.allocator);
        try args.append(this.allocator, template_obj);
        try args.appendSlice(this.allocator, expressions.items);

        const call_args = try args.toOwnedSlice(this.allocator);
        const call = try this.allocator.create(ast.Node);
        if (tag.* == .MemberAccess) {
            // Preserve the receiver for `obj.method` tags.
            call.* = .{ .MethodCall = .{
                .object = tag.MemberAccess.object,
                .method = tag.MemberAccess.property,
                .arguments = call_args,
                .line = this.current_token.line,
            } };
        } else {
            call.* = .{ .DirectCall = .{ .callee = tag, .arguments = call_args, .line = this.current_token.line } };
        }
        this.nextToken();
        return call;
    }

    fn templatePlus(this: *Parser, left: *ast.Node, right: *ast.Node) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BinaryExpression = .{ .left = left, .operator = .Plus, .right = right } };
        return node;
    }

    fn templateAppendString(this: *Parser, chain: ?*ast.Node, text: []const u8) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        node.* = if (std.mem.indexOfScalar(u8, text, '\\')) |_|
            .{ .StringLiteral = .{ .value = try this.templateCooked(text), .from_template = true } }
        else
            .{ .StringLiteral = .{ .value = text, .from_template = true } };
        if (chain) |left| return try this.templatePlus(left, node);
        return node;
    }

    fn templateAppendExpression(this: *Parser, chain: ?*ast.Node, source: []const u8) !*ast.Node {
        var sub_lexer = Lexer.init(source);
        var sub = Parser{
            .lexer = &sub_lexer,
            .current_token = undefined,
            .peek_token = undefined,
            .allocator = this.allocator,
            .arena = this.arena,
            .arena_child = this.arena_child,
        };
        sub.nextToken();
        sub.nextToken();
        const expr = sub.parseCommaExpression() catch return error.InvalidTemplateExpression;
        if (sub.current_token.type != .EOF) return error.InvalidTemplateExpression;
        if (chain) |left| return try this.templatePlus(left, expr);
        const empty = try this.allocator.create(ast.Node);
        empty.* = .{ .StringLiteral = .{ .value = "" } };
        return try this.templatePlus(empty, expr);
    }

    /// Whether a template segment contains a NotEscapeSequence. Tagged
    /// templates keep the raw text and set the cooked element to undefined;
    /// untagged templates are a syntax error.
    fn hasInvalidTemplateEscape(raw: []const u8) bool {
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] != '\\') {
                i += 1;
                continue;
            }
            i += 1;
            if (i >= raw.len) return true;
            switch (raw[i]) {
                'x' => {
                    if (i + 2 >= raw.len or !isHexDigit(raw[i + 1]) or !isHexDigit(raw[i + 2])) return true;
                    i += 3;
                },
                'u' => {
                    if (i + 1 < raw.len and raw[i + 1] == '{') {
                        const close = std.mem.indexOfScalar(u8, raw[i + 2 ..], '}') orelse return true;
                        const digits = raw[i + 2 .. i + 2 + close];
                        if (digits.len == 0 or !isHexDigits(digits)) return true;
                        const cp = std.fmt.parseInt(u32, digits, 16) catch return true;
                        if (cp > 0x10FFFF) return true;
                        i = i + 2 + close + 1;
                    } else {
                        if (i + 4 >= raw.len) return true;
                        var j: usize = 1;
                        while (j <= 4) : (j += 1) {
                            if (!isHexDigit(raw[i + j])) return true;
                        }
                        i += 5;
                    }
                },
                '0' => {
                    if (i + 1 < raw.len and raw[i + 1] >= '0' and raw[i + 1] <= '9') return true;
                    i += 1;
                },
                '1'...'9' => return true,
                '\n' => i += 1,
                '\r' => {
                    i += 1;
                    if (i < raw.len and raw[i] == '\n') i += 1;
                },
                else => i += 1,
            }
        }
        return false;
    }

    fn templateCooked(this: *Parser, text: []const u8) ![]const u8 {
        if (hasInvalidTemplateEscape(text)) return error.InvalidEscapeSequence;
        return this.processStringEscapes(text);
    }
    fn processStringEscapes(this: *Parser, raw: []const u8) ![]const u8 {
        var buf = std.ArrayList(u8).initCapacity(this.allocator, raw.len) catch {
            return raw;
        };
        errdefer buf.deinit(this.allocator);
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] == '\\' and i + 1 < raw.len) {
                switch (raw[i + 1]) {
                    'n' => try buf.append(this.allocator, '\n'),
                    't' => try buf.append(this.allocator, '\t'),
                    'r' => try buf.append(this.allocator, '\r'),
                    '\n' => {
                        i += 2;
                        continue;
                    },
                    '\r' => {
                        i += 2;
                        if (i < raw.len and raw[i] == '\n') i += 1;
                        continue;
                    },
                    '\\' => try buf.append(this.allocator, '\\'),
                    '\'' => try buf.append(this.allocator, '\''),
                    '"' => try buf.append(this.allocator, '"'),
                    '0'...'7' => {
                        // Legacy octal escape: up to 3 digits when the
                        // first is 0-3, up to 2 when it is 4-7. `\0`
                        // before 8/9 is just NUL followed by the digit.
                        const first = raw[i + 1] - '0';
                        if (first == 0 and i + 2 < raw.len and raw[i + 2] >= '0' and raw[i + 2] <= '9' and !(raw[i + 2] >= '0' and raw[i + 2] <= '7')) {
                            try buf.append(this.allocator, 0);
                            i += 2;
                            continue;
                        }
                        var value: u32 = first;
                        var count: usize = 1;
                        const max_total: usize = if (first <= 3) 3 else 2;
                        while (count < max_total and i + 1 + count < raw.len and raw[i + 1 + count] >= '0' and raw[i + 1 + count] <= '7') {
                            value = value * 8 + (raw[i + 1 + count] - '0');
                            count += 1;
                        }
                        if (count > 1 or first != 0) {
                            // `has_legacy_octal` only when more than the
                            // single `\0` form; strict errors are raised
                            // at parse time via rawHasLegacyOctalEscape.
                            try buf.append(this.allocator, @as(u8, @intCast(value)));
                        } else {
                            try buf.append(this.allocator, 0);
                        }
                        i += 1 + count;
                        continue;
                    },
                    'x' => {
                        if (i + 3 < raw.len and isHexDigits(raw[i + 2 .. i + 4])) {
                            const val = std.fmt.parseInt(u8, raw[i + 2 .. i + 4], 16) catch unreachable;
                            try buf.append(this.allocator, val);
                            i += 4;
                            continue;
                        }
                        try buf.append(this.allocator, '\\');
                        try buf.append(this.allocator, 'x');
                        i += 2;
                        continue;
                    },
                    'u' => {
                        // Handle \u{XXXXX} (braced code point)
                        if (i + 2 < raw.len and raw[i + 2] == '{') {
                            const close = std.mem.indexOfScalar(u8, raw[i + 3 ..], '}') orelse {
                                try buf.append(this.allocator, '\\');
                                try buf.append(this.allocator, 'u');
                                try buf.append(this.allocator, '{');
                                i += 3;
                                continue;
                            };
                            if (close > 0 and isHexDigits(raw[i + 3 .. i + 3 + close])) {
                                const cp = std.fmt.parseInt(u32, raw[i + 3 .. i + 3 + close], 16) catch {
                                    try buf.append(this.allocator, '\\');
                                    try buf.append(this.allocator, 'u');
                                    try buf.append(this.allocator, '{');
                                    i += 3;
                                    continue;
                                };
                                if (cp > 0x10FFFF) {
                                    try buf.append(this.allocator, '\\');
                                    try buf.append(this.allocator, 'u');
                                    try buf.append(this.allocator, '{');
                                    i += 3;
                                    continue;
                                }
                                if (cp >= 0xD800 and cp <= 0xDFFF) {
                                    try buf.appendSlice(this.allocator, &encodeSurrogate(@intCast(cp)));
                                } else {
                                    var encoded: [4]u8 = undefined;
                                    const len = std.unicode.utf8Encode(@intCast(cp), &encoded) catch {
                                        try buf.append(this.allocator, '\\');
                                        try buf.append(this.allocator, 'u');
                                        try buf.append(this.allocator, '{');
                                        i += 3;
                                        continue;
                                    };
                                    try buf.appendSlice(this.allocator, encoded[0..len]);
                                }
                                i += 3 + close + 1;
                                continue;
                            }
                            try buf.append(this.allocator, '\\');
                            try buf.append(this.allocator, 'u');
                            try buf.append(this.allocator, '{');
                            i += 3;
                            continue;
                        }
                        if (i + 5 < raw.len and isHexDigits(raw[i + 2 .. i + 6])) {
                            const hi = std.fmt.parseInt(u21, raw[i + 2 .. i + 6], 16) catch unreachable;
                            if (hi >= 0xD800 and hi <= 0xDBFF and i + 11 < raw.len and raw[i + 6] == '\\' and raw[i + 7] == 'u' and isHexDigits(raw[i + 8 .. i + 12])) {
                                const lo = std.fmt.parseInt(u21, raw[i + 8 .. i + 12], 16) catch unreachable;
                                if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                    const cp = 0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00);
                                    var encoded: [4]u8 = undefined;
                                    const len = std.unicode.utf8Encode(cp, &encoded) catch {
                                        try buf.append(this.allocator, '\\');
                                        try buf.append(this.allocator, 'u');
                                        i += 2;
                                        continue;
                                    };
                                    try buf.appendSlice(this.allocator, encoded[0..len]);
                                    i += 12;
                                    continue;
                                }
                            }
                            if (hi >= 0xD800 and hi <= 0xDFFF) {
                                try buf.appendSlice(this.allocator, &encodeSurrogate(hi));
                            } else {
                                var encoded: [4]u8 = undefined;
                                const len = std.unicode.utf8Encode(hi, &encoded) catch {
                                    try buf.append(this.allocator, '\\');
                                    try buf.append(this.allocator, 'u');
                                    i += 2;
                                    continue;
                                };
                                try buf.appendSlice(this.allocator, encoded[0..len]);
                            }
                            i += 6;
                            continue;
                        }
                        try buf.append(this.allocator, '\\');
                        try buf.append(this.allocator, 'u');
                        i += 2;
                        continue;
                    },
                    else => {
                        if (i + 3 < raw.len and raw[i + 1] == 0xE2 and raw[i + 2] == 0x80 and (raw[i + 3] == 0xA8 or raw[i + 3] == 0xA9)) {
                            i += 4;
                            continue;
                        }
                        try buf.append(this.allocator, raw[i + 1]);
                        i += 2;
                        continue;
                    },
                }
                i += 2;
            } else {
                try buf.append(this.allocator, raw[i]);
                i += 1;
            }
        }
        return buf.toOwnedSlice(this.allocator);
    }

    fn parseBooleanLiteral(this: *Parser, value: bool) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BooleanLiteral = .{ .value = value } };
        this.nextToken();
        return node;
    }

    fn parseArrayLiteral(this: *Parser) anyerror!*ast.Node {
        this.nextToken(); // consume '['

        var elements = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
        defer elements.deinit(this.allocator);

        while (this.current_token.type != .RBracket) {
            if (this.current_token.type == .Comma or this.current_token.type == .RBracket) {
                const elision = try this.allocator.create(ast.Node);
                elision.* = .{ .Elision = {} };
                try elements.append(this.allocator, elision);
                if (this.current_token.type == .RBracket) break;
                this.nextToken(); // consume ','
                continue;
            }

            const element = if (this.current_token.type == .DotDotDot) blk: {
                this.nextToken(); // consume '...'
                const expr = try this.parseExpression();
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .SpreadExpression = .{ .value = expr } };
                break :blk node;
            } else try this.parseExpression();

            try elements.append(this.allocator, element);

            if (this.current_token.type == .RBracket) break;

            if (this.current_token.type != .Comma) {
                return error.ExpectedComma;
            }
            this.nextToken(); // consume ','
        }

        this.nextToken(); // consume ']'

        const node = try this.allocator.create(ast.Node);
        node.* = .{
            .ArrayLiteral = .{
                .elements = try elements.toOwnedSlice(this.allocator),
            },
        };
        return node;
    }

    fn parseMethodProperty(this: *Parser, key: []const u8, key_expr: ?*ast.Node, is_async: bool, is_generator: bool) !ast.Property {
        // ES2015 method shorthand: `name(params) { ... }` inside an object
        // literal. The function is a normal (non-arrow) function so `this`
        // binds dynamically when it is called as a method.
        this.nextToken(); // consume '('
        const saved_gen_depth = this.generator_depth;
        if (is_generator) this.generator_depth = saved_gen_depth + 1;
        defer this.generator_depth = saved_gen_depth;
        const params = try this.parseFunctionParameters();
        if (this.current_token.type != .RParen) return error.ExpectedRParen;
        this.nextToken(); // consume ')'
        const body = blk: {
            const saved_async_depth = this.async_depth;
            if (is_async) this.async_depth = saved_async_depth + 1;
            defer this.async_depth = saved_async_depth;
            break :blk try this.parseFunctionBody();
        };
        const final_body = if (params.destructured_preamble) |preamble| blk: {
            if (body.* == .BlockStatement) {
                var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, body.BlockStatement.statements.len + 1);
                defer new_stmts.deinit(this.allocator);
                try new_stmts.append(this.allocator, preamble);
                for (body.BlockStatement.statements) |s| try new_stmts.append(this.allocator, s);
                this.allocator.free(body.BlockStatement.statements);
                const wrapped = try this.allocator.create(ast.Node);
                wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                break :blk wrapped;
            } else {
                var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 2);
                defer new_stmts.deinit(this.allocator);
                try new_stmts.append(this.allocator, preamble);
                const ret = try this.allocator.create(ast.Node);
                ret.* = .{ .ReturnStatement = .{ .value = body } };
                try new_stmts.append(this.allocator, ret);
                const wrapped = try this.allocator.create(ast.Node);
                wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                break :blk wrapped;
            }
        } else body;
        const fn_node = try this.allocator.create(ast.Node);
        if (is_generator) {
            fn_node.* = .{ .GeneratorDeclaration = .{
                .name = "",
                .parameters = params.names,
                .body = final_body,
                .rest_param = params.rest_param,
                .param_defaults = params.defaults,
                .is_async = is_async,
            } };
        } else {
            fn_node.* = .{ .FunctionDeclaration = .{
                .name = "",
                .parameters = params.names,
                .body = final_body,
                .rest_param = params.rest_param,
                .param_defaults = params.defaults,
                .is_async = is_async,
            } };
        }
        return .{ .key = key, .value = fn_node, .key_expr = key_expr };
    }

    fn parseObjectLiteral(this: *Parser) anyerror!*ast.Node {
        this.nextToken(); // consume '{'
        var properties = try std.ArrayList(ast.Property).initCapacity(this.allocator, 8);
        defer properties.deinit(this.allocator);
        // Two `__proto__: value` definitions are an early SyntaxError in
        // both sloppy and strict code.
        var seen_proto_data = false;

        while (this.current_token.type != .RBrace and this.current_token.type != .EOF) {
            // Async method shorthand: `async name() {}`. `async()` remains a
            // method literally named "async", and `async: value` a property.
            var is_async_method = false;
            if (this.current_token.type == .Async and this.peek_token.type != .LParen and this.peek_token.type != .Colon) {
                is_async_method = true;
                this.nextToken();
            }

            // Generator method shorthand: `*name() {}`, `async *[expr]() {}`.
            var is_generator_method = false;
            if (this.current_token.type == .Multiply) {
                is_generator_method = true;
                this.nextToken(); // consume '*'
            }

            // Handle spread property: {...expr}
            if (this.current_token.type == .DotDotDot) {
                this.nextToken(); // consume '...'
                const expr = try this.parseExpression();
                const spread_node = try this.allocator.create(ast.Node);
                spread_node.* = .{ .SpreadExpression = .{ .value = expr } };
                try properties.append(this.allocator, .{ .key = "", .value = spread_node });

                if (this.current_token.type == .Comma) {
                    this.nextToken(); // consume ','
                } else if (this.current_token.type != .RBrace) {
                    return error.ExpectedCommaOrRBrace;
                }
                continue;
            }

            // Handle computed property key: [expr]
            if (this.current_token.type == .LBracket) {
                const computed_start = this.current_token.start;
                this.nextToken(); // consume '['
                const key_expr = try this.parseExpression();
                if (this.current_token.type != .RBracket) return error.ExpectedRBracket;
                this.nextToken(); // consume ']'

                if (this.current_token.type == .LParen) {
                    const prop = try this.parseMethodProperty("", key_expr, is_async_method, is_generator_method);
                    setFunctionSpan(prop.value, computed_start, this.last_token_end, this.lexer.input);
                    try properties.append(this.allocator, prop);
                } else {
                    if (this.current_token.type != .Colon) return error.ExpectedColon;
                    this.nextToken(); // consume ':'
                    const value = try this.parseExpression();
                    try properties.append(this.allocator, .{ .key = "", .value = value, .key_expr = key_expr });
                }

                if (this.current_token.type == .Comma) {
                    this.nextToken(); // consume ','
                } else if (this.current_token.type != .RBrace) {
                    return error.ExpectedCommaOrRBrace;
                }
                continue;
            }

            // ES2015 §13.2.5.4: a property name in an object literal may be
            // an IdentifierName (which includes reserved words like `fn`,
            // `return`, `if`, ...), a string literal, or a numeric literal.
            // `isPropertyName(tok_type)` already covers IdentifierName (we
            // use it for member-access keys too), so we delegate to it for
            // the Identifier-or-keyword branch. The String / Integer / Float
            // cases stay explicit because their semantics are "use the
            // literal as the key" (e.g. `{ "fn": 1 }` vs `{ fn: 1 }`).
            const key_start = this.current_token.start;
            const key = switch (this.current_token.type) {
                .String => this.current_token.literal,
                .Integer, .Float => blk: {
                    break :blk try this.canonicalNumericKey(this.current_token.literal);
                },
                else => blk: {
                    if (!isPropertyName(this.current_token.type)) return error.ExpectedPropertyName;
                    break :blk this.current_token.literal;
                },
            };
            this.nextToken(); // consume key

            // ES2015 accessor properties: `get name() { ... }` /
            // `set name(value) { ... }`. The first key we consumed is the
            // `get`/`set` keyword, so a following colon means it is a normal
            // property literally named "get"/"set".
            if ((std.mem.eql(u8, key, "get") or std.mem.eql(u8, key, "set")) and
                this.current_token.type != .Colon and this.current_token.type != .LParen)
            {
                var accessor_key_expr: ?*ast.Node = null;
                const accessor_key = switch (this.current_token.type) {
                    .String => this.current_token.literal,
                    .Integer, .Float => blk: {
                        break :blk try this.canonicalNumericKey(this.current_token.literal);
                    },
                    .LBracket => blk: {
                        this.nextToken(); // consume '['
                        accessor_key_expr = try this.parseExpression();
                        if (this.current_token.type != .RBracket) return error.ExpectedRBracket;
                        this.nextToken(); // consume ']'
                        break :blk "";
                    },
                    else => blk: {
                        if (!isPropertyName(this.current_token.type)) return error.ExpectedPropertyName;
                        break :blk this.current_token.literal;
                    },
                };
                if (accessor_key_expr == null) this.nextToken(); // consume accessor name

                if (this.current_token.type != .LParen) return error.ExpectedLParen;
                this.nextToken(); // consume '('
                const params = try this.parseFunctionParameters();
                if (this.current_token.type != .RParen) return error.ExpectedRParen;
                this.nextToken(); // consume ')'

                const body = try this.parseFunctionBody();
                const final_body = if (params.destructured_preamble) |preamble| blk: {
                    if (body.* == .BlockStatement) {
                        var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, body.BlockStatement.statements.len + 1);
                        defer new_stmts.deinit(this.allocator);
                        try new_stmts.append(this.allocator, preamble);
                        for (body.BlockStatement.statements) |s| try new_stmts.append(this.allocator, s);
                        this.allocator.free(body.BlockStatement.statements);
                        const wrapped = try this.allocator.create(ast.Node);
                        wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                        break :blk wrapped;
                    } else {
                        var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 2);
                        defer new_stmts.deinit(this.allocator);
                        try new_stmts.append(this.allocator, preamble);
                        const ret = try this.allocator.create(ast.Node);
                        ret.* = .{ .ReturnStatement = .{ .value = body } };
                        try new_stmts.append(this.allocator, ret);
                        const wrapped = try this.allocator.create(ast.Node);
                        wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                        break :blk wrapped;
                    }
                } else body;

                const fn_node = try this.allocator.create(ast.Node);
                fn_node.* = .{ .FunctionDeclaration = .{
                    .name = "",
                    .parameters = params.names,
                    .body = final_body,
                    .rest_param = params.rest_param,
                    .source_start = key_start,
                    .source = this.lexer.input,
                    .source_end = this.last_token_end,
                } };
                try properties.append(this.allocator, .{
                    .key = accessor_key,
                    .value = fn_node,
                    .kind = if (std.mem.eql(u8, key, "get")) .get else .set,
                    .key_expr = accessor_key_expr,
                });

                if (this.current_token.type == .Comma) {
                    this.nextToken(); // consume ','
                } else if (this.current_token.type != .RBrace) {
                    return error.ExpectedCommaOrRBrace;
                }
                continue;
            }

            if (this.current_token.type == .LParen) {
                const prop = try this.parseMethodProperty(key, null, is_async_method, is_generator_method);
                setFunctionSpan(prop.value, key_start, this.last_token_end, this.lexer.input);
                try properties.append(this.allocator, prop);

                if (this.current_token.type == .Comma) {
                    this.nextToken(); // consume ','
                } else if (this.current_token.type != .RBrace) {
                    return error.ExpectedCommaOrRBrace;
                }
                continue;
            }

            // ES2015 shorthand property: `{ x }` is `{ x: x }`.
            if (this.current_token.type == .Comma or this.current_token.type == .RBrace) {
                if (this.strict_mode and isStrictReservedName(key)) return error.UnexpectedToken;
                const ident = try this.allocator.create(ast.Node);
                ident.* = .{ .Identifier = .{ .name = key } };
                try properties.append(this.allocator, .{ .key = key, .value = ident });
                if (this.current_token.type == .Comma) {
                    this.nextToken();
                } else if (this.current_token.type != .RBrace) {
                    return error.ExpectedCommaOrRBrace;
                }
                continue;
            }

            if (this.current_token.type != .Colon) return error.ExpectedColon;
            this.nextToken(); // consume ':'

            if (std.mem.eql(u8, key, "__proto__")) {
                if (seen_proto_data) return error.DuplicateProtoProperty;
                seen_proto_data = true;
            }

            const value = try this.parseExpression();

            try properties.append(this.allocator, .{ .key = key, .value = value });

            if (this.current_token.type == .Comma) {
                this.nextToken(); // consume ','
            } else if (this.current_token.type != .RBrace) {
                return error.ExpectedCommaOrRBrace;
            }
        }

        if (this.current_token.type != .RBrace) return error.ExpectedRBrace;
        this.nextToken(); // consume '}'

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ObjectLiteral = .{
            .properties = try properties.toOwnedSlice(this.allocator),
        } };
        return node;
    }

    fn parseIdentifier(this: *Parser) !*ast.Node {
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .Identifier = .{ .name = this.current_token.literal } };
        this.nextToken();
        return node;
    }

    fn parseForLoop(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'for'
        var is_await = false;
        if (this.current_token.type == .Await) {
            is_await = true;
            this.nextToken(); // consume 'await'
        }
        if (this.current_token.type != .LParen) {
            return error.ExpectedLParen;
        }
        this.nextToken(); // consume '('

        // Check for for...of pattern: for (const/var/let identifier of expr)
        if (this.current_token.type == .Const or this.current_token.type == .Var or this.current_token.type == .Let) {
            // Save lexer state for backtracking
            const saved_lexer = this.lexer.*;
            const saved_current = this.current_token;
            const saved_peek = this.peek_token;

            const decl_kind = this.current_token.type;
            this.nextToken(); // consume const/var/let

            if (this.current_token.type == .Identifier or this.current_token.type == .Let) {
                const variable = this.current_token.literal;
                this.nextToken(); // consume identifier

                if (this.current_token.type == .Of or this.current_token.type == .In) {
                    if (std.mem.eql(u8, variable, "let") and (decl_kind != .Var or this.strict_mode)) {
                        return error.InvalidBindingName;
                    }
                }

                if (this.current_token.type == .Of) {
                    this.nextToken(); // consume 'of'
                    const iterable = try this.parseExpression();

                    if (this.current_token.type != .RParen) {
                        return error.ExpectedRParen;
                    }
                    this.nextToken(); // consume ')'

                    const body = try this.parseStatement();

                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .ForOfLoop = .{
                        .kind = switch (decl_kind) {
                            .Const => .Const,
                            .Var => .Var,
                            .Let => .Let,
                            else => unreachable,
                        },
                        .variable = variable,
                        .iterable = iterable,
                        .body = body,
                        .is_await = is_await,
                    } };
                    return node;
                }

                if (this.current_token.type == .In) {
                    if (is_await) return error.UnexpectedToken;
                    this.nextToken(); // consume 'in'
                    const object = try this.parseExpression();

                    if (this.current_token.type != .RParen) {
                        return error.ExpectedRParen;
                    }
                    this.nextToken(); // consume ')'

                    const body = try this.parseStatement();

                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .ForInLoop = .{
                        .kind = switch (decl_kind) {
                            .Const => .Const,
                            .Var => .Var,
                            .Let => .Let,
                            else => unreachable,
                        },
                        .variable = variable,
                        .object = object,
                        .body = body,
                    } };
                    return node;
                }
            } else if (this.current_token.type == .LBracket or this.current_token.type == .LBrace) {
                // Destructuring pattern in for...of: for (const [a, b] of iter) {}
                // Strategy: desugar to for (const _tmp of iter) { const [a, b] = _tmp; body }
                const dest_saved_lexer = this.lexer.*;
                const dest_saved_current = this.current_token;
                const dest_saved_peek = this.peek_token;

                var destr_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);

                const temp_name = try this.genDestTempName();
                const temp_ident = try this.makeIdentNode(temp_name);

                // Try to parse the destructuring pattern
                const pattern_ok = this.parseDestructuredPattern(temp_ident, &destr_stmts, true);
                if (pattern_ok) {
                    if (this.current_token.type == .Of) {
                        // For-of destructuring: for (const [a, b] of iter) { body }
                        this.nextToken(); // consume 'of'
                        const iterable = try this.parseExpression();

                        if (this.current_token.type != .RParen) {
                            return error.ExpectedRParen;
                        }
                        this.nextToken(); // consume ')'

                        const original_body = try this.parseStatement();

                        // Wrap body: { const [a, b] = _tmp; original_body }
                        var body_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, destr_stmts.items.len + 1);
                        defer body_stmts.deinit(this.allocator);
                        for (destr_stmts.items) |s| try body_stmts.append(this.allocator, s);
                        try body_stmts.append(this.allocator, original_body);

                        const new_body = try this.allocator.create(ast.Node);
                        new_body.* = .{ .BlockStatement = .{ .statements = try body_stmts.toOwnedSlice(this.allocator) } };

                        // Clean up the temp ArrayList (not the elements — they're now in BlockStatement)
                        destr_stmts.deinit(this.allocator);

                        const node = try this.allocator.create(ast.Node);
                        node.* = .{ .ForOfLoop = .{
                            .kind = switch (decl_kind) {
                                .Const => .Const,
                                .Var => .Var,
                                .Let => .Let,
                                else => unreachable,
                            },
                            .variable = temp_name,
                            .iterable = iterable,
                            .body = new_body,
                            .is_await = is_await,
                        } };
                        return node;
                    }

                    if (this.current_token.type == .In) {
                        if (is_await) return error.UnexpectedToken;
                        this.nextToken(); // consume 'in'
                        const object = try this.parseExpression();

                        if (this.current_token.type != .RParen) {
                            return error.ExpectedRParen;
                        }
                        this.nextToken(); // consume ')'

                        const original_body = try this.parseStatement();

                        // Wrap body: { const [a, b] = _tmp; original_body }
                        var body_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, destr_stmts.items.len + 1);
                        defer body_stmts.deinit(this.allocator);
                        for (destr_stmts.items) |s| try body_stmts.append(this.allocator, s);
                        try body_stmts.append(this.allocator, original_body);

                        const new_body = try this.allocator.create(ast.Node);
                        new_body.* = .{ .BlockStatement = .{ .statements = try body_stmts.toOwnedSlice(this.allocator) } };

                        destr_stmts.deinit(this.allocator);

                        const node = try this.allocator.create(ast.Node);
                        node.* = .{ .ForInLoop = .{
                            .kind = switch (decl_kind) {
                                .Const => .Const,
                                .Var => .Var,
                                .Let => .Let,
                                else => unreachable,
                            },
                            .variable = temp_name,
                            .object = object,
                            .body = new_body,
                        } };
                        return node;
                    }
                } else |_| {
                    // Pattern parsing failed, backtrack
                    destr_stmts.deinit(this.allocator);
                    this.lexer.* = dest_saved_lexer;
                    this.current_token = dest_saved_current;
                    this.peek_token = dest_saved_peek;
                }
            }

            // Not a for...of or for...in, restore state and fall through to regular for loop parsing
            this.lexer.* = saved_lexer;
            this.current_token = saved_current;
            this.peek_token = saved_peek;
        }

        // No-declaration for-of/for-in: `for (x of y)`, `for ([a.b] of y)`.
        if (this.current_token.type == .Identifier or this.current_token.type == .LBracket or this.current_token.type == .LBrace) {
            const nd_saved_lexer = this.lexer.*;
            const nd_saved_current = this.current_token;
            const nd_saved_peek = this.peek_token;
            if (this.current_token.type == .Identifier and this.peek_token.type != .Dot and this.peek_token.type != .LBracket) {
                const variable = this.current_token.literal;
                this.nextToken(); // consume identifier
                if (this.current_token.type == .Of) {
                    this.nextToken(); // consume 'of'
                    const iterable = try this.parseExpression();
                    if (this.current_token.type != .RParen) return error.ExpectedRParen;
                    this.nextToken(); // consume ')'
                    const body = try this.parseStatement();
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .ForOfLoop = .{ .kind = .Var, .variable = variable, .iterable = iterable, .body = body, .is_await = is_await } };
                    return node;
                }
                if (this.current_token.type == .In) {
                    if (is_await) return error.UnexpectedToken;
                    this.nextToken(); // consume 'in'
                    const object = try this.parseExpression();
                    if (this.current_token.type != .RParen) return error.ExpectedRParen;
                    this.nextToken(); // consume ')'
                    const body = try this.parseStatement();
                    const node = try this.allocator.create(ast.Node);
                    node.* = .{ .ForInLoop = .{ .kind = .Var, .variable = variable, .object = object, .body = body } };
                    return node;
                }
            } else if (this.current_token.type == .LBracket or this.current_token.type == .LBrace) {
                var nd_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 8);
                const temp_name = try this.genDestTempName();
                const temp_ident = try this.makeIdentNode(temp_name);
                const pat_res = this.parseDestructuredPattern(temp_ident, &nd_stmts, false);
                if (pat_res) |_| {
                  if (this.current_token.type == .Of or this.current_token.type == .In) {
                    const is_of = this.current_token.type == .Of;
                    if (!is_of and is_await) return error.UnexpectedToken;
                    this.nextToken(); // consume 'of'/'in'
                    const iterable = try this.parseExpression();
                    if (this.current_token.type != .RParen) return error.ExpectedRParen;
                    this.nextToken(); // consume ')'
                    const original_body = try this.parseStatement();
                    var body_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, nd_stmts.items.len + 1);
                    defer body_stmts.deinit(this.allocator);
                    for (nd_stmts.items) |s| try body_stmts.append(this.allocator, s);
                    try body_stmts.append(this.allocator, original_body);
                    const new_body = try this.allocator.create(ast.Node);
                    new_body.* = .{ .BlockStatement = .{ .statements = try body_stmts.toOwnedSlice(this.allocator) } };
                    nd_stmts.deinit(this.allocator);
                    const node = try this.allocator.create(ast.Node);
                    if (is_of) {
                        node.* = .{ .ForOfLoop = .{ .kind = .Var, .variable = temp_name, .iterable = iterable, .body = new_body, .is_await = is_await } };
                    } else {
                        node.* = .{ .ForInLoop = .{ .kind = .Var, .variable = temp_name, .object = iterable, .body = new_body } };
                    }
                    return node;
                  }
                } else |_| {}
                nd_stmts.deinit(this.allocator);
            }
            this.lexer.* = nd_saved_lexer;
            this.current_token = nd_saved_current;
            this.peek_token = nd_saved_peek;
        }

        // `for await` only supports the `of` form.
        if (is_await) return error.UnexpectedToken;

        // Parse initialization (optional) — supports comma-separated initializers.
        // For `var` and `let`, each binding may be initialized with `=` OR
        // intentionally left uninitialized (`for (var i; ...)` /
        // `for (let x;;)`). `const` always requires `=` per ES2015.
        var init_stmt: ?*ast.Node = null;
        if (this.current_token.type != .Semicolon) {
            if ((this.current_token.type == .Var or this.current_token.type == .Let or this.current_token.type == .Const) and
                (this.peek_token.type == .LBracket or this.peek_token.type == .LBrace))
            {
                const decl_type = this.current_token.type;
                this.nextToken(); // consume 'var'/'let'/'const'
                var pat_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 2);
                defer pat_stmts.deinit(this.allocator);
                try pat_stmts.append(this.allocator, try this.parseDestructuredDecl(decl_type));
                while (this.current_token.type == .Comma) {
                    this.nextToken(); // consume ','
                    if (this.current_token.type == .LBracket or this.current_token.type == .LBrace) {
                        try pat_stmts.append(this.allocator, try this.parseDestructuredDecl(decl_type));
                    } else {
                        const name2 = this.current_token.literal;
                        this.nextToken(); // consume identifier
                        var opt_value2: ?*ast.Node = null;
                        if (this.current_token.type == .Assign) {
                            this.nextToken(); // consume '='
                            opt_value2 = try this.parseExpression();
                        } else if (decl_type == .Const) {
                            return error.ExpectedAssign;
                        }
                        const n2 = try this.allocator.create(ast.Node);
                        n2.* = switch (decl_type) {
                            .Var => .{ .VariableDeclaration = .{ .name = name2, .value = opt_value2 } },
                            .Let => .{ .LetDeclaration = .{ .name = name2, .value = opt_value2 } },
                            .Const => .{ .ConstantDeclaration = .{ .name = name2, .value = opt_value2.? } },
                            else => unreachable,
                        };
                        try pat_stmts.append(this.allocator, n2);
                    }
                }
                if (pat_stmts.items.len == 1) {
                    init_stmt = pat_stmts.items[0];
                } else {
                    const wrapped = try this.allocator.create(ast.Node);
                    wrapped.* = .{ .BlockStatement = .{ .statements = try pat_stmts.toOwnedSlice(this.allocator), .is_scope = false } };
                    init_stmt = wrapped;
                }
            } else if (this.current_token.type == .Var or this.current_token.type == .Let or this.current_token.type == .Const) {
                const decl_type = this.current_token.type;
                this.nextToken(); // consume 'var'/'let'/'const'

                var init_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 2);
                defer init_stmts.deinit(this.allocator);

                // Helper closure: build one decl node with name + optional value.
                // const still requires `=`; var/let allow either '=' or
                // a `;`/`)`/`/`/`{` boundary (no initializer).
                const build_decl = struct {
                    fn build(p: *Parser, kind: TokenType, name: []const u8) anyerror!*ast.Node {
                        const opt_value: ?*ast.Node = if (p.current_token.type == .Assign) blk: {
                            p.nextToken(); // consume '='
                            break :blk try p.parseExpression();
                        } else if (kind == .Const) {
                            return error.ExpectedAssign;
                        } else null;
                        const n = try p.allocator.create(ast.Node);
                        n.* = switch (kind) {
                            .Var => .{ .VariableDeclaration = .{ .name = name, .value = opt_value } },
                            .Let => .{ .LetDeclaration = .{ .name = name, .value = opt_value } },
                            .Const => .{ .ConstantDeclaration = .{ .name = name, .value = opt_value.? } },
                            else => unreachable,
                        };
                        return n;
                    }
                }.build;

                {
                    const name = this.current_token.literal;
                    this.nextToken(); // consume identifier
                    const n = try build_decl(this, decl_type, name);
                    try init_stmts.append(this.allocator, n);
                }

                while (this.current_token.type == .Comma) {
                    this.nextToken(); // consume ','
                    const name = this.current_token.literal;
                    this.nextToken(); // consume identifier
                    const n = try build_decl(this, decl_type, name);
                    try init_stmts.append(this.allocator, n);
                }

                if (init_stmts.items.len == 1) {
                    init_stmt = init_stmts.items[0];
                } else {
                    const wrapped = try this.allocator.create(ast.Node);
                    wrapped.* = .{ .BlockStatement = .{ .statements = try init_stmts.toOwnedSlice(this.allocator) } };
                    init_stmt = wrapped;
                }
            } else {
                init_stmt = try this.parseCommaExpression();
            }
        }
        // Error paths below leak the partial init/condition/increment
        // trees instead of freeing them: destructuring desugaring shares
        // temp nodes between bindings, so freeAst would double-free.
        if (this.current_token.type != .Semicolon) {
            return error.ExpectedSemicolon;
        }
        this.nextToken(); // consume ';'

        // Parse condition (optional)
        var condition: ?*ast.Node = null;
        if (this.current_token.type != .Semicolon) {
            condition = try this.parseCommaExpression();
        }
        if (this.current_token.type != .Semicolon) {
            return error.ExpectedSemicolon;
        }
        this.nextToken(); // consume ';'

        // Parse increment (optional)
        var increment: ?*ast.Node = null;
        if (this.current_token.type != .RParen) {
            increment = try this.parseCommaExpression();
        }
        if (this.current_token.type != .RParen) {
            return error.ExpectedRParen;
        }
        this.nextToken(); // consume ')'

        const body = try this.parseStatement();

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ForLoop = .{
            .init = init_stmt,
            .condition = condition,
            .increment = increment,
            .body = body,
        } };
        return node;
    }

    fn parseWhileLoop(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'while'
        if (this.current_token.type != .LParen) {
            return error.ExpectedLParen;
        }
        this.nextToken(); // consume '('

        const condition = try this.parseCommaExpression();

        if (this.current_token.type != .RParen) {
            ast.freeAst(this.allocator, condition);
            return error.ExpectedRParen;
        }
        this.nextToken(); // consume ')'

        const body = try this.parseStatement();

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .WhileLoop = .{
            .condition = condition,
            .body = body,
        } };
        return node;
    }

    fn parseDebuggerStatement(this: *Parser) !*ast.Node {
        // `debugger;` is a valid no-op statement. There is no real debugger in
        // this runtime, so it parses to the same empty node as a lone `;`.
        this.nextToken(); // consume 'debugger'
        if (this.current_token.type == .Semicolon) this.nextToken();
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .VoidLiteral = .{} };
        return node;
    }

    fn parseWithStatement(this: *Parser) !*ast.Node {
        if (this.strict_mode) return error.InvalidWithInStrictMode;
        this.nextToken(); // consume 'with'
        if (this.current_token.type != .LParen) return error.ExpectedLParen;
        this.nextToken(); // consume '('
        const object = try this.parseCommaExpression();
        if (this.current_token.type != .RParen) return error.ExpectedRParen;
        this.nextToken(); // consume ')'
        // `with (o) let\n{}`: a lexical declaration cannot be the with
        // body, and the line terminator after `let` makes it the
        // identifier `let` as an expression statement (ASI).
        const body = if (this.current_token.type == .Let and this.peek_token.type == .LBrace and this.peek_token.line != this.current_token.line)
            try this.parseCommaExpression()
        else
            try this.parseStatement();
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .WithStatement = .{ .object = object, .body = body } };
        return node;
    }

    fn parseDoWhileLoop(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'do'

        const body = try this.parseStatement();

        if (this.current_token.type != .While) {
            return error.ExpectedWhile;
        }
        this.nextToken(); // consume 'while'

        if (this.current_token.type != .LParen) {
            return error.ExpectedLParen;
        }
        this.nextToken(); // consume '('

        const condition = try this.parseCommaExpression();

        if (this.current_token.type != .RParen) {
            ast.freeAst(this.allocator, condition);
            ast.freeAst(this.allocator, body);
            return error.ExpectedRParen;
        }
        this.nextToken(); // consume ')'

        if (this.current_token.type == .Semicolon) {
            this.nextToken(); // consume ';'
        }

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .DoWhileLoop = .{
            .body = body,
            .condition = condition,
        } };
        return node;
    }

    fn parseIfStatement(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'if'
        if (this.current_token.type != .LParen) {
            return error.ExpectedLParen;
        }
        this.nextToken(); // consume '('

        const condition = try this.parseCommaExpression();

        if (this.current_token.type != .RParen) {
            ast.freeAst(this.allocator, condition);
            return error.ExpectedRParen;
        }
        this.nextToken(); // consume ')'

        const consequence = try this.parseStatement();

        // The consequence statement may leave a trailing ';' unconsumed
        // (e.g. `return 1;` — the caller loop normally eats it). Absorb
        // it here so a following `else` is still found.
        if (this.current_token.type == .Semicolon) this.nextToken();

        var alternative: ?*ast.Node = null;
        if (this.current_token.type == .Else) {
            this.nextToken(); // consume 'else'
            alternative = try this.parseStatement();
        }

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .IfStatement = .{
            .condition = condition,
            .consequence = consequence,
            .alternative = alternative,
        } };
        return node;
    }

    fn parseSwitchStatement(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'switch'
        if (this.current_token.type != .LParen) {
            return error.ExpectedLParen;
        }
        this.nextToken(); // consume '('

        const discriminant = try this.parseCommaExpression();

        if (this.current_token.type != .RParen) {
            ast.freeAst(this.allocator, discriminant);
            return error.ExpectedRParen;
        }
        this.nextToken(); // consume ')'

        if (this.current_token.type != .LBrace) {
            ast.freeAst(this.allocator, discriminant);
            return error.ExpectedLBrace;
        }
        this.nextToken(); // consume '{'

        var cases = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 4);
        defer cases.deinit(this.allocator);

        while (this.current_token.type != .RBrace and this.current_token.type != .EOF) {
            var test_expr: ?*ast.Node = null;
            if (this.current_token.type == .Case) {
                this.nextToken(); // consume 'case'
                test_expr = try this.parseCommaExpression();
            } else if (this.current_token.type == .Default) {
                this.nextToken(); // consume 'default'
            } else {
                ast.freeAst(this.allocator, discriminant);
                return error.UnexpectedToken;
            }

            if (this.current_token.type != .Colon) {
                if (test_expr) |te| ast.freeAst(this.allocator, te);
                ast.freeAst(this.allocator, discriminant);
                return error.ExpectedColon;
            }
            this.nextToken(); // consume ':'

            var statements = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 4);
            defer statements.deinit(this.allocator);
            while (this.current_token.type != .Case and
                this.current_token.type != .Default and
                this.current_token.type != .RBrace and
                this.current_token.type != .EOF)
            {
                try statements.append(this.allocator, try this.parseStatement());
            }

            const consequent = try this.allocator.create(ast.Node);
            consequent.* = .{ .BlockStatement = .{ .statements = try statements.toOwnedSlice(this.allocator) } };

            const case_node = try this.allocator.create(ast.Node);
            case_node.* = .{ .SwitchCase = .{ .test_expr = test_expr, .consequent = consequent } };
            try cases.append(this.allocator, case_node);
        }

        if (this.current_token.type != .RBrace) {
            ast.freeAst(this.allocator, discriminant);
            return error.ExpectedRBrace;
        }
        this.nextToken(); // consume '}'

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .SwitchStatement = .{
            .discriminant = discriminant,
            .cases = try cases.toOwnedSlice(this.allocator),
        } };
        return node;
    }

    fn parseReturnStatement(this: *Parser) !*ast.Node {
        const return_line = this.current_token.line;
        this.nextToken(); // consume 'return'

        var value: ?*ast.Node = null;

        // A LineTerminator after `return` triggers ASI: the statement is
        // `return;` and the following line starts a new statement.
        if (this.current_token.line == return_line and
            this.current_token.type != .Semicolon and
            this.current_token.type != .RBrace and
            this.current_token.type != .EOF and
            this.current_token.type != .Else)
        {
            value = try this.parseExpression();
        }

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ReturnStatement = .{
            .value = value,
        } };
        return node;
    }

    fn parseBreakStatement(this: *Parser) !*ast.Node {
        const line = this.current_token.line;
        this.nextToken(); // consume 'break'
        var label: ?[]const u8 = null;
        // No LineTerminator is allowed between `break` and its label.
        if (this.current_token.type == .Identifier and this.current_token.line == line) {
            label = this.current_token.literal;
            this.nextToken(); // consume label
        }
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .BreakStatement = .{ .label = label, .line = line } };
        return node;
    }

    fn parseContinueStatement(this: *Parser) !*ast.Node {
        const line = this.current_token.line;
        this.nextToken(); // consume 'continue'
        var label: ?[]const u8 = null;
        // No LineTerminator is allowed between `continue` and its label.
        if (this.current_token.type == .Identifier and this.current_token.line == line) {
            label = this.current_token.literal;
            this.nextToken(); // consume label
        }
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ContinueStatement = .{ .label = label, .line = line } };
        return node;
    }

    fn parseThrowStatement(this: *Parser) !*ast.Node {
        const throw_line = this.current_token.line;
        this.nextToken(); // consume 'throw'
        // `throw` has no ASI: a LineTerminator before the expression is a
        // SyntaxError.
        if (this.current_token.line != throw_line) return error.UnexpectedToken;
        const value = try this.parseExpression();
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ThrowStatement = .{ .value = value, .line = throw_line } };
        return node;
    }

    fn parseTryStatement(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'try'
        const body = try this.parseBlockStatement();

        var catch_param: ?[]const u8 = null;
        var catch_pattern: ?*ast.Node = null;
        var catch_body: ?*ast.Node = null;
        var finally_body: ?*ast.Node = null;

        if (this.current_token.type == .Catch) {
            this.nextToken(); // consume 'catch'
            if (this.current_token.type == .LParen) {
                this.nextToken(); // consume '('
                if (this.current_token.type == .Identifier or this.current_token.type == .Let or this.current_token.type == .Match or this.current_token.type == .Using) {
                    catch_param = this.current_token.literal;
                    this.nextToken(); // consume param name
                } else if (this.current_token.type == .LBracket or this.current_token.type == .LBrace) {
                    catch_pattern = try this.parseExpression();
                }
                if (this.current_token.type == .RParen) {
                    this.nextToken(); // consume ')'
                }
            }
            if (catch_param) |cp| {
                if (this.strict_mode and (std.mem.eql(u8, cp, "eval") or std.mem.eql(u8, cp, "arguments") or isStrictReservedName(cp))) {
                    return error.InvalidCatchParameter;
                }
            }
            catch_body = try this.parseBlockStatement();
        }

        if (this.current_token.type == .Finally) {
            this.nextToken(); // consume 'finally'
            finally_body = try this.parseBlockStatement();
        }

        if (catch_body == null and finally_body == null) {
            return error.ExpectedCatchOrFinally;
        }

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .TryCatchFinally = .{
            .body = body,
            .catch_param = catch_param,
            .catch_body = catch_body,
            .finally_body = finally_body,
            .catch_pattern = catch_pattern,
        } };
        return node;
    }

    // Shared by parseArrowFunction and parseFunctionDeclaration.
    // Block bodies call parseBlockStatement; non-block bodies call
    // parseExpression (NOT parseStatement — which via
    // parseCommaExpression greedily consumes boundary tokens).
    fn parseFunctionBody(this: *Parser) !*ast.Node {
        this.function_depth += 1;
        defer this.function_depth -= 1;
        if (this.current_token.type == .LBrace) return this.parseBlockBody(true);
        this.last_function_body_strict = false;
        return this.parseExpression();
    }

    /// Early errors that only apply to strict functions: restricted binding
    /// names and duplicate parameter names.
    fn validateStrictParameters(this: *Parser, name: []const u8, params: [][]const u8, rest_param: ?[]const u8) !void {
        if (!(this.strict_mode or this.last_function_body_strict)) return;
        if (name.len > 0 and (std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "arguments") or isStrictReservedName(name))) {
            return error.InvalidFunctionName;
        }
        for (params, 0..) |param, i| {
            if (std.mem.eql(u8, param, "eval") or std.mem.eql(u8, param, "arguments") or isStrictReservedName(param)) {
                return error.InvalidParameterName;
            }
            for (params[i + 1 ..]) |other| {
                if (std.mem.eql(u8, param, other)) return error.DuplicateParameterName;
            }
        }
        if (rest_param) |rest| {
            if (std.mem.eql(u8, rest, "eval") or std.mem.eql(u8, rest, "arguments") or isStrictReservedName(rest)) {
                return error.InvalidParameterName;
            }
            for (params) |param| {
                if (std.mem.eql(u8, param, rest)) return error.DuplicateParameterName;
            }
        }
    }

    /// Parse parameter list for functions/arrows/generators.
    /// Returns parameter names, optional rest param, and any destructured
    /// binding statements that should be prepended to the function body.
    fn parseFunctionParameters(this: *Parser) !struct {
        names: [][]const u8,
        rest_param: ?[]const u8,
        destructured_preamble: ?*ast.Node,
        defaults: []?*ast.Node,
        types: []?[]const u8,
    } {
        var parameters = try std.ArrayList([]const u8).initCapacity(this.allocator, 4);
        defer parameters.deinit(this.allocator);
        var defaults = try std.ArrayList(?*ast.Node).initCapacity(this.allocator, 4);
        defer defaults.deinit(this.allocator);
        var types = try std.ArrayList(?[]const u8).initCapacity(this.allocator, 4);
        defer types.deinit(this.allocator);
        var rest_param: ?[]const u8 = null;
        var preamble_stmts = std.ArrayList(*ast.Node).initCapacity(this.allocator, 4) catch {
            return error.OutOfMemory;
        };

        while (this.current_token.type != .RParen) {
            // Rest parameter: ...restName
            if (this.current_token.type == .DotDotDot) {
                this.nextToken(); // consume '...'
                if (this.current_token.type == .Identifier or this.current_token.type == .Fn or this.current_token.type == .Let or this.current_token.type == .Match or this.current_token.type == .Using) {
                    rest_param = this.current_token.literal;
                    this.nextToken(); // consume parameter name
                    if (this.current_token.type == .Question) this.nextToken();
                    if (this.current_token.type == .Colon) _ = try this.parseTypeAnnotation();
                    break; // rest param must be last
                } else if (this.current_token.type == .LBracket or this.current_token.type == .LBrace) {
                    const rest_temp_name = try this.genDestTempName();
                    const rest_temp_ident = try this.makeIdentNode(rest_temp_name);
                    rest_param = rest_temp_name;
                    try this.parseDestructuredPattern(rest_temp_ident, &preamble_stmts, true);
                    while (this.current_token.type == .Comma) this.nextToken();
                    break;
                } else {
                    preamble_stmts.deinit(this.allocator);
                    return error.ExpectedIdentifier;
                }
            }
            // Destructured parameter: { pattern } or [ pattern ]
            else if (this.current_token.type == .LBrace or this.current_token.type == .LBracket) {
                const temp_name = try this.genDestTempName();
                const temp_ident = try this.makeIdentNode(temp_name);
                this.parseDestructuredPattern(temp_ident, &preamble_stmts, true) catch |err| {
                    preamble_stmts.deinit(this.allocator);
                    return err;
                };
                try parameters.append(this.allocator, temp_name);
                if (this.current_token.type == .Question) this.nextToken();
                if (this.current_token.type == .Colon) _ = try this.parseTypeAnnotation();
                // Whole-pattern default: function f({x, y} = defaultValue)
                if (this.current_token.type == .Assign) {
                    this.nextToken(); // consume '='
                    const default_expr = this.parseExpression() catch |err| {
                        preamble_stmts.deinit(this.allocator);
                        return err;
                    };
                    // Create assignment: temp_name = default(temp_name, default_expr)
                    const ident_ref = this.makeIdentNode(temp_name) catch |err| {
                        preamble_stmts.deinit(this.allocator);
                        return err;
                    };
                    const nullish = this.makeDefaultNode(ident_ref, default_expr) catch |err| {
                        preamble_stmts.deinit(this.allocator);
                        return err;
                    };
                    const reassign = this.allocator.create(ast.Node) catch |err| {
                        preamble_stmts.deinit(this.allocator);
                        return err;
                    };
                    reassign.* = .{ .Assignment = .{ .name = temp_name, .value = nullish } };
                    preamble_stmts.insert(this.allocator, 0, reassign) catch |err| {
                        preamble_stmts.deinit(this.allocator);
                        return err;
                    };
                }
                try defaults.append(this.allocator, null);
                try types.append(this.allocator, null);
            }
            // Plain identifier parameter
            else if (this.current_token.type == .Identifier or this.current_token.type == .Fn or
                this.current_token.type == .Yield or this.current_token.type == .Await or
                this.current_token.type == .Async or this.current_token.type == .Let or this.current_token.type == .Match or this.current_token.type == .Using)
            {
                // TypeScript parameter properties: `constructor(public x: T)`.
                if ((std.mem.eql(u8, this.current_token.literal, "public") or
                    std.mem.eql(u8, this.current_token.literal, "private") or
                    std.mem.eql(u8, this.current_token.literal, "protected") or
                    std.mem.eql(u8, this.current_token.literal, "readonly")) and
                    this.peek_token.type == .Identifier)
                {
                    this.nextToken(); // consume modifier
                }
                const param_name = this.current_token.literal;
                this.nextToken(); // consume parameter name
                if (this.current_token.type == .Question) this.nextToken();
                var param_type: ?[]const u8 = null;
                if (this.current_token.type == .Colon) param_type = try this.parseTypeAnnotation();
                try parameters.append(this.allocator, param_name);
                try types.append(this.allocator, param_type);
                if (this.current_token.type == .Assign) {
                    this.nextToken(); // consume '='
                    const default_expr = this.parseExpression() catch |err| {
                        preamble_stmts.deinit(this.allocator);
                        return err;
                    };
                    try defaults.append(this.allocator, default_expr);
                } else {
                    try defaults.append(this.allocator, null);
                }
            } else {
                preamble_stmts.deinit(this.allocator);
                return error.ExpectedIdentifier;
            }

            // After a parameter, expect ',' (more params) or ')' (end)
            if (this.current_token.type == .RParen) break;
            if (this.current_token.type != .Comma) {
                preamble_stmts.deinit(this.allocator);
                return error.ExpectedComma;
            }
            this.nextToken(); // consume ','
        }

        const destructured_preamble: ?*ast.Node = if (preamble_stmts.items.len > 0) blk: {
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .BlockStatement = .{ .statements = try preamble_stmts.toOwnedSlice(this.allocator) } };
            break :blk node;
        } else blk: {
            preamble_stmts.deinit(this.allocator);
            break :blk null;
        };

        return .{
            .names = try parameters.toOwnedSlice(this.allocator),
            .rest_param = rest_param,
            .destructured_preamble = destructured_preamble,
            .defaults = try defaults.toOwnedSlice(this.allocator),
            .types = try types.toOwnedSlice(this.allocator),
        };
    }

    fn parseClass(this: *Parser, declaration: bool) !*ast.Node {
        const span_start = this.current_token.start;
        this.nextToken(); // consume class

        var name: []const u8 = "";
        if (this.current_token.type == .Identifier) {
            name = this.current_token.literal;
            this.nextToken();
        }
        // Generic class parameters: `class Box<T>`.
        if (this.current_token.type == .LessThan) this.skipAngleBrackets();

        var superclass: ?*ast.Node = null;
        if (this.current_token.type == .Extends) {
            this.nextToken();
            superclass = try this.parseExpression();
        }
        if (this.current_token.type == .Identifier and std.mem.eql(u8, this.current_token.literal, "implements")) {
            while (this.current_token.type != .LBrace and this.current_token.type != .EOF) this.nextToken();
        }

        if (this.current_token.type != .LBrace) return error.ExpectedLBrace;
        this.nextToken();

        var methods = try std.ArrayList(ast.ClassMethod).initCapacity(this.allocator, 8);
        defer methods.deinit(this.allocator);
        var fields = try std.ArrayList(ast.ClassField).initCapacity(this.allocator, 4);
        defer fields.deinit(this.allocator);

        while (this.current_token.type != .RBrace and this.current_token.type != .EOF) {
            if (this.current_token.type == .Semicolon) {
                this.nextToken();
                continue;
            }
            const method_start = this.current_token.start;

            var is_static = false;
            // TypeScript member modifiers are erased.
            while (this.current_token.type == .Identifier and
                (std.mem.eql(u8, this.current_token.literal, "public") or
                    std.mem.eql(u8, this.current_token.literal, "private") or
                    std.mem.eql(u8, this.current_token.literal, "protected") or
                    std.mem.eql(u8, this.current_token.literal, "readonly") or
                    std.mem.eql(u8, this.current_token.literal, "abstract") or
                    std.mem.eql(u8, this.current_token.literal, "override")))
            {
                this.nextToken();
            }
            if (this.current_token.type == .Static and this.peek_token.type != .LParen) {
                is_static = true;
                this.nextToken();
            }

            if (is_static and this.current_token.type == .LBrace) {
                const block = try this.parseBlockStatement();
                try fields.append(this.allocator, .{ .name = "@@static_block", .value = block, .is_static = true });
                continue;
            }

            var is_async = false;
            if (this.current_token.type == .Async and this.peek_token.type != .LParen) {
                is_async = true;
                this.nextToken();
            }

            var is_generator = false;
            if (this.current_token.type == .Multiply) {
                is_generator = true;
                this.nextToken(); // consume '*'
            }

            var kind: ast.ClassMethodKind = .method;
            if ((this.current_token.type == .Get or this.current_token.type == .Set) and this.peek_token.type != .LParen) {
                kind = if (this.current_token.type == .Get) .get else .set;
                this.nextToken();
            }

            var method_name: []const u8 = undefined;
            var method_key_expr: ?*ast.Node = null;
            if (this.current_token.type == .LBracket) {
                this.nextToken(); // consume '['
                method_key_expr = try this.parseExpression();
                if (this.current_token.type != .RBracket) return error.ExpectedRBracket;
                this.nextToken(); // consume ']'
                method_name = "";
            } else if (this.current_token.type == .Hash) {
                this.nextToken();
                if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
                method_name = try std.fmt.allocPrint(this.allocator, "#{s}", .{this.current_token.literal});
                this.nextToken();
            } else if (this.current_token.type == .Identifier or this.current_token.type == .String or isPropertyName(this.current_token.type)) {
                method_name = this.current_token.literal;
                this.nextToken();
            } else if (this.current_token.type == .Integer or this.current_token.type == .Float) {
                method_name = try this.canonicalNumericKey(this.current_token.literal);
                this.nextToken();
            } else {
                return error.ExpectedIdentifier;
            }
            if (this.current_token.type == .LessThan) this.skipAngleBrackets();

            if (this.current_token.type == .Question or this.current_token.type == .Not) this.nextToken();
            if (this.current_token.type == .Colon) _ = try this.parseTypeAnnotation();
            if (this.current_token.type == .Assign) {
                this.nextToken();
                var value: ?*ast.Node = null;
                if (this.current_token.type != .Semicolon and this.current_token.type != .RBrace) {
                    value = try this.parseExpression();
                }
                if (this.current_token.type == .Semicolon) this.nextToken();
                try fields.append(this.allocator, .{ .name = method_name, .value = value, .is_static = is_static, .key_expr = method_key_expr });
                continue;
            }
            // A field without an initializer: `x: number;`.
            // Class fields terminate by ASI too: `#x\nfoo = 1;` ends the
            // field when the next token starts another member.
            if (this.current_token.type == .Semicolon or this.current_token.type == .RBrace or
                this.current_token.type == .Identifier or this.current_token.type == .Static or
                this.current_token.type == .Hash or this.current_token.type == .LBracket or
                this.current_token.type == .Multiply or this.current_token.type == .Async or
                this.current_token.type == .Get or this.current_token.type == .Set)
            {
                if (this.current_token.type == .Semicolon) this.nextToken();
                try fields.append(this.allocator, .{ .name = method_name, .value = null, .is_static = is_static, .key_expr = method_key_expr });
                continue;
            }

            if (this.current_token.type != .LParen) return error.ExpectedLParen;
            this.nextToken();
            const saved_gen_depth = this.generator_depth;
            if (is_generator) this.generator_depth = saved_gen_depth + 1;
            defer this.generator_depth = saved_gen_depth;
            const params = try this.parseFunctionParameters();
            this.nextToken(); // consume )
            if (this.current_token.type == .Colon) _ = try this.parseTypeAnnotation();
            const body = blk: {
                const saved_async_depth = this.async_depth;
                if (is_async) this.async_depth = saved_async_depth + 1;
                defer this.async_depth = saved_async_depth;
                break :blk try this.parseFunctionBody();
            };
            const final_body = if (params.destructured_preamble) |preamble| blk: {
                if (body.* == .BlockStatement) {
                    var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, body.BlockStatement.statements.len + 1);
                    defer new_stmts.deinit(this.allocator);
                    try new_stmts.append(this.allocator, preamble);
                    for (body.BlockStatement.statements) |s| try new_stmts.append(this.allocator, s);
                    this.allocator.free(body.BlockStatement.statements);
                    const wrapped = try this.allocator.create(ast.Node);
                    wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                    break :blk wrapped;
                }
                break :blk body;
            } else body;

            if (!is_static and std.mem.eql(u8, method_name, "constructor")) kind = .constructor;
            const func_node = try this.allocator.create(ast.Node);
            if (is_generator) {
                func_node.* = .{ .GeneratorDeclaration = .{
                    .name = method_name,
                    .parameters = params.names,
                    .body = final_body,
                    .rest_param = params.rest_param,
                    .param_defaults = params.defaults,
                    .is_async = is_async,
                    .source_start = method_start,
                    .source = this.lexer.input,
                    .source_end = this.last_token_end,
                } };
            } else {
                func_node.* = .{ .FunctionDeclaration = .{
                    .name = method_name,
                    .parameters = params.names,
                    .body = final_body,
                    .rest_param = params.rest_param,
                    .param_defaults = params.defaults,
                    .is_async = is_async,
                    .source_start = method_start,
                    .source = this.lexer.input,
                    .source_end = this.last_token_end,
                } };
            }
            try methods.append(this.allocator, .{ .name = method_name, .function = func_node, .is_static = is_static, .kind = kind, .key_expr = method_key_expr });
        }

        if (this.current_token.type != .RBrace) return error.ExpectedRBrace;
        this.nextToken();
        if (this.current_token.type == .Semicolon) this.nextToken();

        const node = try this.allocator.create(ast.Node);
        if (declaration) {
            node.* = .{ .ClassDeclaration = .{
                .name = name,
                .superclass = superclass,
                .methods = try methods.toOwnedSlice(this.allocator),
                .fields = try fields.toOwnedSlice(this.allocator),
                .source_start = span_start,
                .source = this.lexer.input,
                .source_end = this.last_token_end,
            } };
        } else {
            node.* = .{ .ClassExpression = .{
                .name = name,
                .superclass = superclass,
                .methods = try methods.toOwnedSlice(this.allocator),
                .fields = try fields.toOwnedSlice(this.allocator),
                .source_start = span_start,
                .source = this.lexer.input,
                .source_end = this.last_token_end,
            } };
        }
        return node;
    }

    fn isAsyncSyntaxStart(this: *Parser) bool {
        return switch (this.peek_token.type) {
            .Fn, .Identifier => true,
            .LParen => this.tokenAfterBalancedParens() == .Arrow,
            else => false,
        };
    }

    /// Starting just after the peek token `(`, scan to its matching `)` and
    /// return the token that follows. Used to distinguish `async (x) => ...`
    /// from a call to a variable named `async`.
    fn tokenAfterBalancedParens(this: *Parser) TokenType {
        var lex_copy = this.lexer.*;
        var depth: usize = 1;
        while (true) {
            const tok = lex_copy.nextToken();
            switch (tok.type) {
                .LParen => depth += 1,
                .RParen => {
                    depth -= 1;
                    if (depth == 0) break;
                },
                .EOF => return .EOF,
                else => {},
            }
        }
        return lex_copy.nextToken().type;
    }
    fn parseAsyncFunctionOrArrow(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'async'

        if (this.current_token.type == .Fn) {
            this.pending_async = true;
            defer this.pending_async = false;
            const node = try this.parseFunctionDeclaration();
            switch (node.*) {
                .FunctionDeclaration => node.FunctionDeclaration.is_async = true,
                .GeneratorDeclaration => node.GeneratorDeclaration.is_async = true,
                else => return error.UnexpectedToken,
            }
            return node;
        }

        if (this.current_token.type == .LParen) {
            const saved_async_depth = this.async_depth;
            this.async_depth = saved_async_depth + 1;
            defer this.async_depth = saved_async_depth;
            const node = try this.parseArrowFunction();
            node.ArrowFunction.is_async = true;
            return node;
        }

        // Single-parameter async arrow: async x => ...
        if (this.current_token.type == .Identifier or this.current_token.type == .Let) {
            if (this.current_token.type == .Let and this.strict_mode) return error.UnexpectedToken;
            const param_name = this.current_token.literal;
            const param_line = this.current_token.line;
            this.nextToken();
            if (this.current_token.type != .Arrow or this.current_token.line != param_line) return error.ExpectedArrow;
            this.nextToken(); // consume '=>'
            const body = try this.parseFunctionBody();
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ArrowFunction = .{
                .parameters = try this.allocator.dupe([]const u8, &.{param_name}),
                .body = body,
                .is_async = true,
            } };
            return node;
        }

        return error.ExpectedLParen;
    }
    fn parseFunctionDeclaration(this: *Parser) !*ast.Node {
        const is_expression = this.pending_function_expression;
        this.pending_function_expression = false;
        const declaration_line = this.current_token.line;
        const span_start = this.current_token.start;
        this.nextToken(); // consume 'fn'

        // Check if this is a generator function (function* or fn*)
        var is_generator = false;
        if (this.current_token.type == .Multiply) {
            is_generator = true;
            this.nextToken(); // consume '*'
        }

        var name: []const u8 = "";
        if (this.current_token.type == .Identifier or this.current_token.type == .Async or this.current_token.type == .Await or this.current_token.type == .Let or this.current_token.type == .Match or this.current_token.type == .Using) {
            name = this.current_token.literal;
            if (this.strict_mode and (std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "arguments") or isStrictReservedName(name))) {
                return error.InvalidFunctionName;
            }
            this.nextToken(); // consume identifier
        }
        // Generic function parameters: `function map<T>(...)`.
        if (this.current_token.type == .LessThan) this.skipAngleBrackets();

        // Parameters are part of the function's syntactic context: `await`
        // and `yield` are ordinary identifiers in non-async/non-generator
        // parameter defaults.
        const saved_function_depth = this.function_depth;
        const saved_generator_depth = this.generator_depth;
        const saved_async_depth = this.async_depth;
        const is_async_fn = this.pending_async;
        this.pending_async = false;
        this.function_depth += 1;
        this.generator_depth = if (is_generator) saved_generator_depth + 1 else 0;
        this.async_depth = if (is_async_fn) saved_async_depth + 1 else 0;
        defer {
            this.function_depth = saved_function_depth;
            this.generator_depth = saved_generator_depth;
            this.async_depth = saved_async_depth;
        }

        if (this.current_token.type != .LParen) {
            return error.ExpectedLParen;
        }
        this.nextToken(); // consume '('

        const params = try this.parseFunctionParameters();
        this.nextToken(); // consume ')'
        const return_type: ?[]const u8 = if (this.current_token.type == .Colon) try this.parseTypeAnnotation() else null;

        const body = try this.parseFunctionBody();
        const final_body = if (params.destructured_preamble) |preamble| blk: {
            // Prepend destructured bindings to the function body
            if (body.* == .BlockStatement) {
                var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, body.BlockStatement.statements.len + 1);
                defer new_stmts.deinit(this.allocator);
                try new_stmts.append(this.allocator, preamble);
                for (body.BlockStatement.statements) |s| try new_stmts.append(this.allocator, s);
                this.allocator.free(body.BlockStatement.statements);
                const wrapped = try this.allocator.create(ast.Node);
                wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                break :blk wrapped;
            } else {
                // Expression body: wrap in BlockStatement with preamble
                var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 2);
                defer new_stmts.deinit(this.allocator);
                try new_stmts.append(this.allocator, preamble);
                const ret = try this.allocator.create(ast.Node);
                ret.* = .{ .ReturnStatement = .{ .value = body } };
                try new_stmts.append(this.allocator, ret);
                const wrapped = try this.allocator.create(ast.Node);
                wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                break :blk wrapped;
            }
        } else body;
        try this.validateStrictParameters(name, params.names, params.rest_param);

        if (is_generator) {
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .GeneratorDeclaration = .{
                .name = name,
                .parameters = params.names,
                .body = final_body,
                .rest_param = params.rest_param,
                .param_defaults = params.defaults,
                .is_expression = is_expression,
                .param_types = params.types,
                .return_type = return_type,
                .line = declaration_line,
                .source_start = span_start,
                .source = this.lexer.input,
                .source_end = this.last_token_end,
            } };
            return node;
        }

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .FunctionDeclaration = .{
            .name = name,
            .parameters = params.names,
            .body = final_body,
            .rest_param = params.rest_param,
            .param_defaults = params.defaults,
            .is_expression = is_expression,
            .param_types = params.types,
            .return_type = return_type,
            .line = declaration_line,
            .source_start = span_start,
            .source = this.lexer.input,
            .source_end = this.last_token_end,
        } };
        return node;
    }

    fn parseArrowFunction(this: *Parser) !*ast.Node {
        const declaration_line = this.current_token.line;
        const span_start = this.current_token.start;
        this.nextToken(); // consume '('

        const params = try this.parseFunctionParameters();
        const params_end_line = this.current_token.line;
        this.nextToken(); // consume ')'
        const return_type: ?[]const u8 = if (this.current_token.type == .Colon) try this.parseTypeAnnotation() else null;

        // No LineTerminator is allowed between the parameters and `=>`.
        if (this.current_token.type != .Arrow or (return_type == null and this.current_token.line != params_end_line)) {
            return error.ExpectedArrow;
        }
        this.nextToken(); // consume '=>'

        const body = try this.parseFunctionBody();
        try this.validateStrictParameters("", params.names, params.rest_param);
        const final_body = if (params.destructured_preamble) |preamble| blk: {
            // Prepend destructured bindings to the function body
            if (body.* == .BlockStatement) {
                var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, body.BlockStatement.statements.len + 1);
                defer new_stmts.deinit(this.allocator);
                try new_stmts.append(this.allocator, preamble);
                for (body.BlockStatement.statements) |s| try new_stmts.append(this.allocator, s);
                this.allocator.free(body.BlockStatement.statements);
                const wrapped = try this.allocator.create(ast.Node);
                wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                break :blk wrapped;
            } else {
                // Expression body: wrap in BlockStatement with preamble
                var new_stmts = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 2);
                defer new_stmts.deinit(this.allocator);
                try new_stmts.append(this.allocator, preamble);
                const ret = try this.allocator.create(ast.Node);
                ret.* = .{ .ReturnStatement = .{ .value = body } };
                try new_stmts.append(this.allocator, ret);
                const wrapped = try this.allocator.create(ast.Node);
                wrapped.* = .{ .BlockStatement = .{ .statements = try new_stmts.toOwnedSlice(this.allocator) } };
                break :blk wrapped;
            }
        } else body;

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ArrowFunction = .{
            .parameters = params.names,
            .body = final_body,
            .rest_param = params.rest_param,
            .param_defaults = params.defaults,
            .param_types = params.types,
            .return_type = return_type,
            .line = declaration_line,
            .source_start = span_start,
            .source = this.lexer.input,
            .source_end = this.last_token_end,
        } };
        return node;
    }

    fn appendOptionalLink(this: *Parser, base: *ast.Node, link: ast.OptionalLink) anyerror!*ast.Node {
        if (base.* == .OptionalChain) {
            var oc = &base.OptionalChain;
            var list = try std.ArrayList(ast.OptionalLink).initCapacity(this.allocator, oc.links.len + 1);
            defer list.deinit(this.allocator);
            try list.appendSlice(this.allocator, oc.links);
            try list.append(this.allocator, link);
            const new_links = try list.toOwnedSlice(this.allocator);
            this.allocator.free(oc.links);
            oc.links = new_links;
            return base;
        }
        const links = try this.allocator.alloc(ast.OptionalLink, 1);
        links[0] = link;
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .OptionalChain = .{ .base = base, .links = links } };
        return node;
    }

    fn parseCallLink(this: *Parser, optional: bool) anyerror!ast.OptionalLink {
        this.nextToken(); // consume '('
        var args = try this.parseCallArguments();
        defer args.deinit(this.allocator);
        if (this.current_token.type != .RParen) return error.ExpectedRParen;
        this.nextToken(); // consume ')'
        return .{ .kind = .call, .optional = optional, .arguments = try args.toOwnedSlice(this.allocator) };
    }

    fn parseOptionalChainPostfix(this: *Parser, base: *ast.Node) anyerror!*ast.Node {
        this.nextToken(); // consume '?.'
        var node = base;
        if (this.current_token.type == .LBracket) {
            this.nextToken(); // consume '['
            const index = try this.parseExpression();
            if (this.current_token.type != .RBracket) {
                ast.freeAst(this.allocator, index);
                return error.ExpectedRBracket;
            }
            this.nextToken(); // consume ']'
            return this.appendOptionalLink(node, .{ .kind = .index, .optional = true, .expr = index });
        }
        if (this.current_token.type == .LParen) {
            const link = try this.parseCallLink(true);
            return this.appendOptionalLink(node, link);
        }
        if (!isPropertyName(this.current_token.type)) return error.ExpectedIdentifier;
        const name = this.current_token.literal;
        this.nextToken();
        node = try this.appendOptionalLink(node, .{ .kind = .property, .optional = true, .name = name });
        if (this.current_token.type == .LParen) {
            const link = try this.parseCallLink(false);
            node = try this.appendOptionalLink(node, link);
        }
        return node;
    }

    fn parseChainDotPostfix(this: *Parser, base: *ast.Node) anyerror!*ast.Node {
        this.nextToken(); // consume '.'
        if (!isPropertyName(this.current_token.type)) return error.ExpectedIdentifier;
        const name = this.current_token.literal;
        this.nextToken();
        var node = try this.appendOptionalLink(base, .{ .kind = .property, .optional = false, .name = name });
        if (this.current_token.type == .LParen) {
            const link = try this.parseCallLink(false);
            node = try this.appendOptionalLink(node, link);
        }
        return node;
    }

    fn parseChainIndexPostfix(this: *Parser, base: *ast.Node) anyerror!*ast.Node {
        this.nextToken(); // consume '['
        const index = try this.parseExpression();
        if (this.current_token.type != .RBracket) {
            ast.freeAst(this.allocator, index);
            return error.ExpectedRBracket;
        }
        this.nextToken(); // consume ']'
        return this.appendOptionalLink(base, .{ .kind = .index, .optional = false, .expr = index });
    }

    fn parseChainCallPostfix(this: *Parser, base: *ast.Node) anyerror!*ast.Node {
        const link = try this.parseCallLink(false);
        return this.appendOptionalLink(base, link);
    }
    fn parseMemberAccessOrCall(this: *Parser, object: *ast.Node) anyerror!*ast.Node {
        // Si esta función falla, debemos liberar el object
        errdefer ast.freeAst(this.allocator, object);

        this.nextToken(); // consume '.'

        var property: []const u8 = undefined;
        if (this.current_token.type == .Hash) {
            this.nextToken();
            if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
            property = try std.fmt.allocPrint(this.allocator, "#{s}", .{this.current_token.literal});
        } else if (isPropertyName(this.current_token.type)) {
            property = this.current_token.literal;
        } else {
            return error.ExpectedIdentifier;
        }
        const call_line = this.current_token.line;
        this.nextToken(); // consume property name

        // Si hay paréntesis, es una llamada a método
        if (this.current_token.type == .LParen) {
            this.nextToken(); // consume '('

            var arguments = try this.parseCallArguments();
            defer arguments.deinit(this.allocator);
            this.nextToken(); // consume ')'

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .MethodCall = .{
                .object = object,
                .method = property,
                .arguments = try arguments.toOwnedSlice(this.allocator),
                .line = call_line,
            } };
            return node;
        }

        // Si no hay paréntesis, es solo acceso a propiedad
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .MemberAccess = .{
            .object = object,
            .property = property,
        } };
        return node;
    }

    fn parseArrayIndex(this: *Parser, array: *ast.Node) anyerror!*ast.Node {
        this.nextToken(); // consume '['

        const index = try this.parseExpression();
        errdefer ast.freeAst(this.allocator, index);

        if (this.current_token.type != .RBracket) {
            ast.freeAst(this.allocator, index);
            ast.freeAst(this.allocator, array);
            return error.ExpectedRBracket;
        }
        this.nextToken(); // consume ']'

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ArrayIndex = .{
            .array = array,
            .index = index,
        } };
        return node;
    }

    fn parseYieldExpression(this: *Parser) !*ast.Node {
        const yield_line = this.current_token.line;
        this.nextToken(); // consume 'yield'

        // No LineTerminator is allowed after `yield` (or before its `*`):
        // `yield\n42` is `yield; 42;`, like `return`.
        const same_line = this.current_token.line == yield_line;
        var is_star = false;
        if (same_line and this.current_token.type == .Multiply) {
            is_star = true;
            this.nextToken(); // consume '*'
        }

        var value: ?*ast.Node = null;
        // Check if there's an expression after yield
        if (same_line and this.current_token.type != .Semicolon and
            this.current_token.type != .RBrace and
            this.current_token.type != .EOF and
            this.current_token.type != .RParen and
            this.current_token.type != .RBracket and
            this.current_token.type != .Comma)
        {
            value = try this.parseExpression();
        }

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .YieldExpression = .{
            .value = value,
            .is_star = is_star,
            .in_pattern = this.destructure_depth > 0,
        } };
        return node;
    }

    fn parseCallArguments(this: *Parser) !std.ArrayList(*ast.Node) {
        var arguments = try std.ArrayList(*ast.Node).initCapacity(this.allocator, 4);
        errdefer {
            for (arguments.items) |arg| {
                ast.freeAst(this.allocator, arg);
            }
            arguments.deinit(this.allocator);
        }

        while (this.current_token.type != .RParen) {
            const arg = if (this.current_token.type == .DotDotDot) blk: {
                this.nextToken(); // consume '...'
                const expr = try this.parseExpression();
                const node = try this.allocator.create(ast.Node);
                node.* = .{ .SpreadExpression = .{ .value = expr } };
                break :blk node;
            } else try this.parseExpression();

            errdefer ast.freeAst(this.allocator, arg);

            try arguments.append(this.allocator, arg);

            if (this.current_token.type == .RParen) break;

            if (this.current_token.type != .Comma) {
                return error.ExpectedComma;
            }
            this.nextToken(); // consume ','
        }

        return arguments;
    }

    fn parseFunctionCall(this: *Parser) anyerror!*ast.Node {
        const call_line = this.current_token.line;
        const name = this.current_token.literal;
        this.nextToken(); // consume identifier
        this.nextToken(); // consume '('

        var arguments = try this.parseCallArguments();
        defer arguments.deinit(this.allocator);
        this.nextToken(); // consume ')'

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .FunctionCall = .{
            .name = name,
            .arguments = try arguments.toOwnedSlice(this.allocator),
            .line = call_line,
        } };
        return node;
    }

    fn parseFunctionCallFromBase(this: *Parser, base: *ast.Node) anyerror!*ast.Node {
        const call_line = this.current_token.line;
        if (base.* == .Identifier) {
            const name = base.Identifier.name;
            ast.freeAst(this.allocator, base);
            this.nextToken(); // consume '('

            var arguments = try this.parseCallArguments();
            defer arguments.deinit(this.allocator);
            this.nextToken(); // consume ')'

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .FunctionCall = .{
                .name = name,
                .arguments = try arguments.toOwnedSlice(this.allocator),
                .line = call_line,
            } };
            return node;
        }

        // Non-identifier base (e.g. (function*() { ... })()) — create DirectCall node
        this.nextToken(); // consume '('

        var arguments = try this.parseCallArguments();
        defer arguments.deinit(this.allocator);
        this.nextToken(); // consume ')'

        const node = try this.allocator.create(ast.Node);
        node.* = .{ .DirectCall = .{
            .callee = base,
            .arguments = try arguments.toOwnedSlice(this.allocator),
            .line = call_line,
        } };
        return node;
    }

    fn parseImportStatement(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'import'

        // Type-only import: no runtime module is needed.
        if (this.current_token.type == .Identifier and std.mem.eql(u8, this.current_token.literal, "type") and
            (this.peek_token.type == .LBrace or this.peek_token.type == .Multiply or this.peek_token.type == .Identifier))
        {
            this.skipToSemicolon();
            const empty = try this.allocator.create(ast.Node);
            empty.* = .{ .EmptyStatement = {} };
            return empty;
        }

        // import "module-name" (side-effect only)
        if (this.current_token.type == .String) {
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ImportStatement = .{
                .module_path = this.current_token.literal,
                .default_binding = null,
                .namespace = null,
                .named_bindings = null,
                .side_effect_only = true,
            } };
            this.nextToken();
            return this.finishImport(node);
        }

        // import * as name from "..."
        if (this.current_token.type == .Multiply) {
            this.nextToken(); // consume '*'
            if (this.current_token.type != .As) return error.ExpectedAs;
            this.nextToken(); // consume 'as'
            if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
            const namespace = this.current_token.literal;
            this.nextToken(); // consume name
            if (this.current_token.type != .From) return error.ExpectedFrom;
            this.nextToken(); // consume 'from'
            if (this.current_token.type != .String) return error.ExpectedString;
            const module_path = this.current_token.literal;
            this.nextToken(); // consume string

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ImportStatement = .{
                .module_path = module_path,
                .default_binding = null,
                .namespace = namespace,
                .named_bindings = null,
                .side_effect_only = false,
            } };
            return this.finishImport(node);
        }

        // import { ... } from "..."
        if (this.current_token.type == .LBrace) {
            var bindings = try std.ArrayList(ast.NamedImport).initCapacity(this.allocator, 4);
            defer bindings.deinit(this.allocator);

            this.nextToken(); // consume '{'
            while (this.current_token.type != .RBrace) {
                if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
                var name = this.current_token.literal;
                this.nextToken(); // consume name
                // Inline type-only specifier: `import { type Foo, Bar }`.
                if (std.mem.eql(u8, name, "type") and this.current_token.type == .Identifier) {
                    name = this.current_token.literal;
                    this.nextToken();
                    if (this.current_token.type == .As) {
                        this.nextToken();
                        if (this.current_token.type == .Identifier) this.nextToken();
                    }
                    if (this.current_token.type == .RBrace) break;
                    if (this.current_token.type == .Comma) this.nextToken();
                    continue;
                }

                var alias: ?[]const u8 = null;
                if (this.current_token.type == .As) {
                    this.nextToken(); // consume 'as'
                    if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
                    alias = this.current_token.literal;
                    this.nextToken(); // consume alias
                }

                try bindings.append(this.allocator, .{ .name = name, .alias = alias });

                if (this.current_token.type == .RBrace) break;
                if (this.current_token.type != .Comma) return error.ExpectedComma;
                this.nextToken(); // consume ','
            }
            this.nextToken(); // consume '}'

            if (this.current_token.type != .From) return error.ExpectedFrom;
            this.nextToken(); // consume 'from'
            if (this.current_token.type != .String) return error.ExpectedString;
            const module_path = this.current_token.literal;
            this.nextToken(); // consume string

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ImportStatement = .{
                .module_path = module_path,
                .default_binding = null,
                .namespace = null,
                .named_bindings = try bindings.toOwnedSlice(this.allocator),
                .side_effect_only = false,
            } };
            return this.finishImport(node);
        }

        // import defaultExport from "..." or import defaultExport, { ... } from "..." or import defaultExport, * as name from "..."
        if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
        const default_binding = this.current_token.literal;
        this.nextToken(); // consume default name

        // import defaultExport from "..."
        if (this.current_token.type == .From) {
            this.nextToken(); // consume 'from'
            if (this.current_token.type != .String) return error.ExpectedString;
            const module_path = this.current_token.literal;
            this.nextToken(); // consume string

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ImportStatement = .{
                .module_path = module_path,
                .default_binding = default_binding,
                .namespace = null,
                .named_bindings = null,
                .side_effect_only = false,
            } };
            return this.finishImport(node);
        }

        // import defaultExport, ... from "..."
        if (this.current_token.type != .Comma) return error.UnexpectedToken;
        this.nextToken(); // consume ','

        // import defaultExport, * as name from "..."
        if (this.current_token.type == .Multiply) {
            this.nextToken(); // consume '*'
            if (this.current_token.type != .As) return error.ExpectedAs;
            this.nextToken(); // consume 'as'
            if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
            const namespace = this.current_token.literal;
            this.nextToken(); // consume name
            if (this.current_token.type != .From) return error.ExpectedFrom;
            this.nextToken(); // consume 'from'
            if (this.current_token.type != .String) return error.ExpectedString;
            const module_path = this.current_token.literal;
            this.nextToken(); // consume string

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ImportStatement = .{
                .module_path = module_path,
                .default_binding = default_binding,
                .namespace = namespace,
                .named_bindings = null,
                .side_effect_only = false,
            } };
            return this.finishImport(node);
        }

        // import defaultExport, { ... } from "..."
        if (this.current_token.type == .LBrace) {
            var bindings = try std.ArrayList(ast.NamedImport).initCapacity(this.allocator, 4);
            defer bindings.deinit(this.allocator);

            this.nextToken(); // consume '{'
            while (this.current_token.type != .RBrace) {
                if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
                const name = this.current_token.literal;
                this.nextToken(); // consume name

                var alias: ?[]const u8 = null;
                if (this.current_token.type == .As) {
                    this.nextToken(); // consume 'as'
                    if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
                    alias = this.current_token.literal;
                    this.nextToken(); // consume alias
                }

                try bindings.append(this.allocator, .{ .name = name, .alias = alias });

                if (this.current_token.type == .RBrace) break;
                if (this.current_token.type != .Comma) return error.ExpectedComma;
                this.nextToken(); // consume ','
            }
            this.nextToken(); // consume '}'

            if (this.current_token.type != .From) return error.ExpectedFrom;
            this.nextToken(); // consume 'from'
            if (this.current_token.type != .String) return error.ExpectedString;
            const module_path = this.current_token.literal;
            this.nextToken(); // consume string

            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ImportStatement = .{
                .module_path = module_path,
                .default_binding = default_binding,
                .namespace = null,
                .named_bindings = try bindings.toOwnedSlice(this.allocator),
                .side_effect_only = false,
            } };
            return this.finishImport(node);
        }

        return error.UnexpectedToken;
    }

    fn parseNamedExports(this: *Parser) ![]ast.NamedExport {
        var names = try std.ArrayList(ast.NamedExport).initCapacity(this.allocator, 4);
        defer names.deinit(this.allocator);
        this.nextToken(); // consume '{'
        while (this.current_token.type != .RBrace) {
            if (this.current_token.type != .Identifier and this.current_token.type != .Default) {
                return error.ExpectedIdentifier;
            }
            const local = this.current_token.literal;
            this.nextToken();
            var exported = local;
            if (this.current_token.type == .As) {
                this.nextToken();
                if (this.current_token.type != .Identifier and this.current_token.type != .Default) {
                    return error.ExpectedIdentifier;
                }
                exported = this.current_token.literal;
                this.nextToken();
            }
            try names.append(this.allocator, .{ .local = local, .exported = exported });
            if (this.current_token.type == .RBrace) break;
            if (this.current_token.type != .Comma) return error.ExpectedComma;
            this.nextToken();
        }
        this.nextToken(); // consume '}'
        return try names.toOwnedSlice(this.allocator);
    }

    /// Consume optional import attributes (`with { type: "json" }` or the
    /// legacy `assert { ... }`) and a trailing semicolon.
    fn finishImport(this: *Parser, node: *ast.Node) *ast.Node {
        const attributes_keyword = this.current_token.type == .With or
            (this.current_token.type == .Identifier and
                (std.mem.eql(u8, this.current_token.literal, "with") or
                    std.mem.eql(u8, this.current_token.literal, "assert")));
        if (attributes_keyword and this.peek_token.type == .LBrace) {
            this.nextToken(); // consume 'with'/'assert'
            this.skipBalancedBraces();
        }
        if (this.current_token.type == .Semicolon) this.nextToken();
        return node;
    }

    fn parseExportStatement(this: *Parser) !*ast.Node {
        this.nextToken(); // consume 'export'

        // export default ...
        if (this.current_token.type == .Default) {
            this.nextToken(); // consume 'default'
            const declaration = try this.parseStatement();
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ExportStatement = .{
                .declaration = declaration,
                .is_default = true,
            } };
            return node;
        }

        // export { a, b as c } [from "./mod"]
        if (this.current_token.type == .LBrace) {
            const names = try this.parseNamedExports();
            var from_module: ?[]const u8 = null;
            if (this.current_token.type == .From) {
                this.nextToken();
                if (this.current_token.type != .String) return error.ExpectedString;
                from_module = this.current_token.literal;
                this.nextToken();
            }
            const empty = try this.allocator.create(ast.Node);
            empty.* = .{ .EmptyStatement = {} };
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ExportStatement = .{
                .declaration = empty,
                .is_default = false,
                .named_exports = names,
                .from_module = from_module,
            } };
            return node;
        }

        // export * [as ns] from "./mod"
        if (this.current_token.type == .Multiply) {
            this.nextToken(); // consume '*'
            var namespace_export: ?[]const u8 = null;
            if (this.current_token.type == .As) {
                this.nextToken();
                if (this.current_token.type != .Identifier) return error.ExpectedIdentifier;
                namespace_export = this.current_token.literal;
                this.nextToken();
            }
            if (this.current_token.type != .From) return error.ExpectedFrom;
            this.nextToken();
            if (this.current_token.type != .String) return error.ExpectedString;
            const from_module = this.current_token.literal;
            this.nextToken();
            const empty = try this.allocator.create(ast.Node);
            empty.* = .{ .EmptyStatement = {} };
            const node = try this.allocator.create(ast.Node);
            node.* = .{ .ExportStatement = .{
                .declaration = empty,
                .is_default = false,
                .from_module = from_module,
                .export_all = namespace_export == null,
                .namespace_export = namespace_export,
            } };
            return node;
        }

        // export const/var/let/fn ...
        const declaration = try this.parseStatement();
        const node = try this.allocator.create(ast.Node);
        node.* = .{ .ExportStatement = .{
            .declaration = declaration,
            .is_default = false,
        } };
        return node;
    }

    fn nextToken(this: *Parser) void {
        this.last_token_line = this.current_token.line;
        this.last_token_end = this.current_token.end;
        this.current_token = this.peek_token;
        this.peek_token = this.lexer.nextToken();
    }

    fn peekAfterPeek(this: *Parser) Token {
        var copy = this.lexer.*;
        return copy.nextToken();
    }

    /// `{}[key]` and `{}.key` are member targets, not an empty object
    /// destructuring pattern followed by invalid syntax.
    fn isEmptyObjectMemberTarget(this: *Parser) bool {
        if (this.current_token.type != .LBrace or this.peek_token.type != .RBrace) return false;
        const after = this.peekAfterPeek();
        return after.type == .LBracket or after.type == .Dot;
    }
};

// ============================================================================
// Tests
// ============================================================================

test "parse modulo operator" {
    const allocator = std.testing.allocator;
    const input = "5 % 2";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .Modulo);
}

/// Record a source span on a function-like node (no-op for other nodes).
fn setFunctionSpan(value: *ast.Node, start: usize, end: usize, source: []const u8) void {
    switch (value.*) {
        .FunctionDeclaration => |*f| {
            f.source_start = start;
            f.source_end = end;
            f.source = source;
        },
        .GeneratorDeclaration => |*g| {
            g.source_start = start;
            g.source_end = end;
            g.source = source;
        },
        .ArrowFunction => |*a| {
            a.source_start = start;
            a.source_end = end;
            a.source = source;
        },
        else => {},
    }
}

test "function nodes carry their source span" {
    const allocator = std.testing.allocator;
    const input = "function f(a) { return a; }";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .FunctionDeclaration);
    try std.testing.expectEqual(@as(usize, 0), node.FunctionDeclaration.source_start);
    try std.testing.expectEqual(input.len, node.FunctionDeclaration.source_end);
}

test "parse bitwise operators" {
    const allocator = std.testing.allocator;
    const input = "5 & 3";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .BitAnd);
}

test "parse logical operators" {
    const allocator = std.testing.allocator;
    const input = "true && false";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .And);
}

test "parse nullish coalescing" {
    const allocator = std.testing.allocator;
    const input = "x ?? y";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .Nullish);
}

test "parse pipeline operator" {
    const allocator = std.testing.allocator;
    const input = "x |> double";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .Pipe);
}

test "parse compound assignment operators" {
    const allocator = std.testing.allocator;
    const input = "x += 5";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .PlusAssign);
}

test "parse single quoted string" {
    const allocator = std.testing.allocator;
    const input = "'hello'";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .StringLiteral);
    try std.testing.expectEqualStrings("hello", node.StringLiteral.value);
}

test "parse ternary - simple" {
    const allocator = std.testing.allocator;
    const input = "cond ? 1 : 2";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ConditionalExpression);
    try std.testing.expect(node.ConditionalExpression.condition.* == .Identifier);
    try std.testing.expectEqualStrings("cond", node.ConditionalExpression.condition.Identifier.name);
    try std.testing.expect(node.ConditionalExpression.consequent.* == .IntegerLiteral);
    try std.testing.expectEqual(@as(i64, 1), node.ConditionalExpression.consequent.IntegerLiteral.value);
    try std.testing.expect(node.ConditionalExpression.alternate.* == .IntegerLiteral);
    try std.testing.expectEqual(@as(i64, 2), node.ConditionalExpression.alternate.IntegerLiteral.value);
}

test "parse ternary - condition has higher precedence operator" {
    // `a > b ? 1 : 2` must parse as `(a > b) ? 1 : 2`, i.e. the comparison
    // operator is folded into the condition before the `?` is recognised.
    const allocator = std.testing.allocator;
    const input = "a > b ? 1 : 2";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ConditionalExpression);
    try std.testing.expect(node.ConditionalExpression.condition.* == .BinaryExpression);
    try std.testing.expect(node.ConditionalExpression.condition.BinaryExpression.operator == .GreaterThan);
}

test "parse ternary - right associative" {
    // `a ? b : c ? d : e` must parse as `a ? b : (c ? d : e)`.
    const allocator = std.testing.allocator;
    const input = "a ? b : c ? d : e";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ConditionalExpression);
    try std.testing.expect(node.ConditionalExpression.condition.* == .Identifier);
    try std.testing.expectEqualStrings("a", node.ConditionalExpression.condition.Identifier.name);
    try std.testing.expect(node.ConditionalExpression.consequent.* == .Identifier);
    try std.testing.expectEqualStrings("b", node.ConditionalExpression.consequent.Identifier.name);
    try std.testing.expect(node.ConditionalExpression.alternate.* == .ConditionalExpression);
    const inner = &node.ConditionalExpression.alternate.ConditionalExpression;
    try std.testing.expect(inner.condition.* == .Identifier);
    try std.testing.expectEqualStrings("c", inner.condition.Identifier.name);
    try std.testing.expect(inner.consequent.* == .Identifier);
    try std.testing.expectEqualStrings("d", inner.consequent.Identifier.name);
    try std.testing.expect(inner.alternate.* == .Identifier);
    try std.testing.expectEqualStrings("e", inner.alternate.Identifier.name);
}

test "parse ternary - missing colon is an error" {
    const allocator = std.testing.allocator;
    const input = "a ? b";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();

    try std.testing.expectError(error.ExpectedColon, parser.parseExpression());
}

test "parse ternary inside assignment" {
    // `q = cond ? a : b` must parse as `q = (cond ? a : b)`, not
    // `(q = cond) ? a : b`.
    const allocator = std.testing.allocator;
    const input = "q = cond ? a : b";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();

    // Top-level should be an Assignment
    try std.testing.expect(node.* == .Assignment);
    try std.testing.expectEqualStrings("q", node.Assignment.name);

    // The value of the assignment should be a ConditionalExpression
    const val = node.Assignment.value;
    try std.testing.expect(val.* == .ConditionalExpression);
    try std.testing.expect(val.ConditionalExpression.condition.* == .Identifier);
    try std.testing.expectEqualStrings("cond", val.ConditionalExpression.condition.Identifier.name);
    try std.testing.expect(val.ConditionalExpression.consequent.* == .Identifier);
    try std.testing.expectEqualStrings("a", val.ConditionalExpression.consequent.Identifier.name);
    try std.testing.expect(val.ConditionalExpression.alternate.* == .Identifier);
    try std.testing.expectEqualStrings("b", val.ConditionalExpression.alternate.Identifier.name);
}

test "parse ternary inside assignment - grouped condition" {
    // `q = (p % 2 == 0) ? q + 1 : q - 1` must parse as
    // `q = ((p % 2 == 0) ? q + 1 : q - 1)`.
    const allocator = std.testing.allocator;
    const input = "q = (p % 2 == 0) ? q + 1 : q - 1";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();

    try std.testing.expect(node.* == .Assignment);
    try std.testing.expectEqualStrings("q", node.Assignment.name);

    const val = node.Assignment.value;
    try std.testing.expect(val.* == .ConditionalExpression);

    // Condition: (p % 2 == 0) is a BinaryExpression
    try std.testing.expect(val.ConditionalExpression.condition.* == .BinaryExpression);
    try std.testing.expect(val.ConditionalExpression.condition.BinaryExpression.operator == .Equal);

    // Consequent: q + 1
    try std.testing.expect(val.ConditionalExpression.consequent.* == .BinaryExpression);
    try std.testing.expect(val.ConditionalExpression.consequent.BinaryExpression.operator == .Plus);

    // Alternate: q - 1
    try std.testing.expect(val.ConditionalExpression.alternate.* == .BinaryExpression);
    try std.testing.expect(val.ConditionalExpression.alternate.BinaryExpression.operator == .Minus);
}

test "parse ternary inside compound assignment" {
    // `x += cond ? a : b` must parse as `x += (cond ? a : b)`.
    const allocator = std.testing.allocator;
    const input = "x += cond ? a : b";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    // Top-level should be a BinaryExpression with += operator
    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .PlusAssign);
    try std.testing.expect(node.BinaryExpression.left.* == .Identifier);
    try std.testing.expectEqualStrings("x", node.BinaryExpression.left.Identifier.name);

    // Right side should be a ConditionalExpression
    const right = node.BinaryExpression.right;
    try std.testing.expect(right.* == .ConditionalExpression);
    try std.testing.expect(right.ConditionalExpression.condition.* == .Identifier);
    try std.testing.expectEqualStrings("cond", right.ConditionalExpression.condition.Identifier.name);
}

test "parse ternary inside comma expression with assignment" {
    // `(p = p + 1, q = cond ? a : b)` — the comma expression splits into two
    // statements, and the second one has a ternary inside its assignment.
    const allocator = std.testing.allocator;
    const input = "p = p + 1, q = cond ? a : b";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();

    // Top-level should be a CommaExpression
    try std.testing.expect(node.* == .CommaExpression);
    try std.testing.expectEqual(@as(usize, 2), node.CommaExpression.expressions.len);

    // First expression: p = p + 1 (Assignment)
    const first = node.CommaExpression.expressions[0];
    try std.testing.expect(first.* == .Assignment);
    try std.testing.expectEqualStrings("p", first.Assignment.name);

    // Second expression: q = cond ? a : b — parsed as BinaryExpression(q, =, ConditionalExpression)
    // because inside a comma expression the = is treated as a binary operator, not a statement-level Assignment.
    const second = node.CommaExpression.expressions[1];
    try std.testing.expect(second.* == .BinaryExpression);
    try std.testing.expect(second.BinaryExpression.operator == .Assign);
    try std.testing.expect(second.BinaryExpression.left.* == .Identifier);
    try std.testing.expectEqualStrings("q", second.BinaryExpression.left.Identifier.name);
    const ternary = second.BinaryExpression.right;
    try std.testing.expect(ternary.* == .ConditionalExpression);
    try std.testing.expect(ternary.ConditionalExpression.condition.* == .Identifier);
    try std.testing.expectEqualStrings("cond", ternary.ConditionalExpression.condition.Identifier.name);
}

test "parse object literal with reserved-keyword key - fn" {
    // ES2015 §13.2.5.4 allows IdentifierName (which includes reserved
    // words like `fn`, `return`, `if`) as object-literal property keys.
    const allocator = std.testing.allocator;
    const input = "({ fn: 1 })";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ObjectLiteral);
    try std.testing.expectEqual(@as(usize, 1), node.ObjectLiteral.properties.len);
    try std.testing.expectEqualStrings("fn", node.ObjectLiteral.properties[0].key);
    try std.testing.expect(node.ObjectLiteral.properties[0].value.* == .IntegerLiteral);
    try std.testing.expectEqual(@as(i64, 1), node.ObjectLiteral.properties[0].value.IntegerLiteral.value);
}

test "parse object literal with reserved-keyword key - return" {
    const allocator = std.testing.allocator;
    const input = "({ return: 1 })";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ObjectLiteral);
    try std.testing.expectEqual(@as(usize, 1), node.ObjectLiteral.properties.len);
    try std.testing.expectEqualStrings("return", node.ObjectLiteral.properties[0].key);
    try std.testing.expect(node.ObjectLiteral.properties[0].value.* == .IntegerLiteral);
    try std.testing.expectEqual(@as(i64, 1), node.ObjectLiteral.properties[0].value.IntegerLiteral.value);
}

test "parse object literal with multiple reserved-keyword keys" {
    // `{ if: 2, else: 3 }` — verifies the comma-delimited path also
    // accepts reserved-keyword keys (and that follow-up keys are not
    // accidentally consumed by a body-parser greediness).
    const allocator = std.testing.allocator;
    const input = "({ if: 2, else: 3 })";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ObjectLiteral);
    try std.testing.expectEqual(@as(usize, 2), node.ObjectLiteral.properties.len);
    try std.testing.expectEqualStrings("if", node.ObjectLiteral.properties[0].key);
    try std.testing.expectEqual(@as(i64, 2), node.ObjectLiteral.properties[0].value.IntegerLiteral.value);
    try std.testing.expectEqualStrings("else", node.ObjectLiteral.properties[1].key);
    try std.testing.expectEqual(@as(i64, 3), node.ObjectLiteral.properties[1].value.IntegerLiteral.value);
}

test "parse object literal regression - plain identifier keys still work" {
    // Sanity guard: the key-switch refactor must not break the
    // pre-existing Identifier/String/Integer/Float paths.
    const allocator = std.testing.allocator;
    const input = "({ a: 1, \"b\": 2, 3: 'three' })";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ObjectLiteral);
    try std.testing.expectEqual(@as(usize, 3), node.ObjectLiteral.properties.len);
    try std.testing.expectEqualStrings("a", node.ObjectLiteral.properties[0].key);
    try std.testing.expectEqualStrings("b", node.ObjectLiteral.properties[1].key);
    try std.testing.expectEqualStrings("3", node.ObjectLiteral.properties[2].key);
}

test "parse object literal - true/false/null/undefined as keys" {
    // Locks the contract that the lexer populates `tok.literal` with
    // the source word for these keyword token types. Without that,
    // `o.true` would resolve to an empty key and break all subsequent
    // reads on the resulting object.
    const allocator = std.testing.allocator;
    const input = "({ true: 1, false: 2, null: 3, undefined: 4 })";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ObjectLiteral);
    try std.testing.expectEqual(@as(usize, 4), node.ObjectLiteral.properties.len);
    try std.testing.expectEqualStrings("true", node.ObjectLiteral.properties[0].key);
    try std.testing.expectEqualStrings("false", node.ObjectLiteral.properties[1].key);
    try std.testing.expectEqualStrings("null", node.ObjectLiteral.properties[2].key);
    try std.testing.expectEqualStrings("undefined", node.ObjectLiteral.properties[3].key);
}

test "parse object literal - non-keyword token still errors" {
    // Bounds guard: widening the key switch via isPropertyName MUST
    // NOT accidentally accept tokens that are neither literals nor
    // keywords. A bare `;` is neither, so it must still error.
    const allocator = std.testing.allocator;
    const input = "{ ;: 1 }";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();

    try std.testing.expectError(error.ExpectedPropertyName, parser.parseExpression());
}

test "parse for loop - var without initializer" {
    // `for (var i; i < 10; i++)` is valid ES — `var` allows no initializer.
    const allocator = std.testing.allocator;
    const input = "for (var i; i < 3; i++) {}";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();

    try std.testing.expect(node.* == .ForLoop);
    try std.testing.expect(node.ForLoop.init != null);
    try std.testing.expect(node.ForLoop.init.?.* == .VariableDeclaration);
    try std.testing.expectEqualStrings("i", node.ForLoop.init.?.VariableDeclaration.name);
    try std.testing.expect(node.ForLoop.init.?.VariableDeclaration.value == null);
}

test "parse for loop - let without initializer" {
    // `for (let x;;) { break; }` is valid ES — `let` allows no initializer
    // (and `let` with no condition is also valid).
    const allocator = std.testing.allocator;
    const input = "for (let x;;) { break; }";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();

    try std.testing.expect(node.* == .ForLoop);
    try std.testing.expect(node.ForLoop.init.?.* == .LetDeclaration);
    try std.testing.expectEqualStrings("x", node.ForLoop.init.?.LetDeclaration.name);
    try std.testing.expect(node.ForLoop.init.?.LetDeclaration.value == null);
}

test "parse for loop - mixed init/no-init with var and comma" {
    // `for (var i = 0, j; i < 3; i++)` — var with mixed init across the
    // comma-list produces a BlockStatement-of-decls.
    const allocator = std.testing.allocator;
    const input = "for (var i = 0, j; i < 3; i++) {}";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();

    try std.testing.expect(node.* == .ForLoop);
    try std.testing.expect(node.ForLoop.init.?.* == .BlockStatement);
    const stmts = node.ForLoop.init.?.BlockStatement.statements;
    try std.testing.expectEqual(@as(usize, 2), stmts.len);

    // First: i = 0 (value present)
    try std.testing.expect(stmts[0].* == .VariableDeclaration);
    try std.testing.expectEqualStrings("i", stmts[0].VariableDeclaration.name);
    try std.testing.expect(stmts[0].VariableDeclaration.value != null);

    // Second: j; (no value)
    try std.testing.expect(stmts[1].* == .VariableDeclaration);
    try std.testing.expectEqualStrings("j", stmts[1].VariableDeclaration.name);
    try std.testing.expect(stmts[1].VariableDeclaration.value == null);
}

test "parse for loop - const without initializer is SyntaxError" {
    // ECMAScript §14.7.4.5: const bindings in for-init MUST have an initializer.
    const allocator = std.testing.allocator;
    const input = "for (const c;;) {}";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();

    try std.testing.expectError(error.ExpectedAssign, parser.parseStatement());
}

test "parse for loop - var with initializer still works (regression)" {
    // Sanity guard: existing `for (var i = 0; ...)` shape must remain a
    // VariableDeclaration with non-null value.
    const allocator = std.testing.allocator;
    const input = "for (var i = 0; i < 3; i++) {}";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();

    try std.testing.expect(node.* == .ForLoop);
    try std.testing.expect(node.ForLoop.init.?.* == .VariableDeclaration);
    try std.testing.expectEqualStrings("i", node.ForLoop.init.?.VariableDeclaration.name);
    try std.testing.expect(node.ForLoop.init.?.VariableDeclaration.value != null);
    try std.testing.expect(node.ForLoop.init.?.VariableDeclaration.value.?.* == .IntegerLiteral);
    try std.testing.expectEqual(@as(i64, 0), node.ForLoop.init.?.VariableDeclaration.value.?.IntegerLiteral.value);
}

test "parse object literal - non-block function expression as value" {
    // C-1 of the closed object-method-call edge cases. The compat file
    // `tests/compat/object-method-call-edge-cases.lou` cannot exercise
    // this — `function() 1` is invalid ES (function bodies must be
    // BlockStatements per ECMAScript). This unit test is therefore the
    // only future-detection surface for parseFunctionDeclaration's
    // non-block body consolidation (parseExpression instead of
    // parseStatement, via the shared `parseFunctionBody` helper).
    //
    // Pre-fix, parseStatement called parseCommaExpression which greedily
    // consumed the comma after `1`, collapsing `1, g: 2` into a single
    // property whose value was a CommaExpression — silently dropping
    // the second property. Two phases assert the closed contract:

    const allocator = std.testing.allocator;

    // Phase A — structural: the full input parses to a 2-property
    // ObjectLiteral whose first value is a FunctionDeclaration with a
    // non-block IntegerLiteral body.
    {
        const input = "{ f: function() 1, g: 2 }";
        var lexer = Lexer.init(input);
        var parser = try Parser.init(&lexer, allocator);
        defer parser.deinit();
        const node = try parser.parseExpression();

        try std.testing.expect(node.* == .ObjectLiteral);
        try std.testing.expectEqual(@as(usize, 2), node.ObjectLiteral.properties.len);

        // First property: f → function() 1
        try std.testing.expectEqualStrings("f", node.ObjectLiteral.properties[0].key);
        try std.testing.expect(node.ObjectLiteral.properties[0].value.* == .FunctionDeclaration);
        const body = node.ObjectLiteral.properties[0].value.FunctionDeclaration.body;
        try std.testing.expect(body.* == .IntegerLiteral);
        try std.testing.expectEqual(@as(i64, 1), body.IntegerLiteral.value);

        // Second property: g → 2. Its presence proves the comma after `1`
        // was left intact — parseExpression does not fold boundary commas
        // the way parseStatement → parseCommaExpression would.
        try std.testing.expectEqualStrings("g", node.ObjectLiteral.properties[1].key);
        try std.testing.expect(node.ObjectLiteral.properties[1].value.* == .IntegerLiteral);
        try std.testing.expectEqual(@as(i64, 2), node.ObjectLiteral.properties[1].value.IntegerLiteral.value);

        // After parseObjectLiteral's final nextToken() consumes '}',
        // the lexer returns .EOF (no comma greediness seized g).
        try std.testing.expect(parser.current_token.type == .EOF);
    }

    // Phase B — comma-position contract: when parseFunctionDeclaration
    // returns with a non-block body in expression context, the trailing
    // `,` MUST remain for the caller (current_token.type == .Comma) —
    // i.e. parseExpression stops at the boundary token instead of
    // folding it via parseCommaExpression. This is the explicit
    // "current_token lands on the comma after the body" assertion.
    {
        const input = "function() 1, g: 2";
        var lexer = Lexer.init(input);
        var parser = try Parser.init(&lexer, allocator);
        defer parser.deinit();
        const node = try parser.parseExpression();

        try std.testing.expect(node.* == .FunctionDeclaration);
        try std.testing.expect(node.FunctionDeclaration.body.* == .IntegerLiteral);
        try std.testing.expect(parser.current_token.type == .Comma);
    }
}
test "parse object literal - function expression block followed by arrow property" {
    // Regression guard for the closed function-and-arrow edge case:
    // a block-bodied function expression and a parenthesized arrow must
    // coexist as separate properties without either parser consuming the
    // comma between them or the next property key.
    const allocator = std.testing.allocator;
    const input = "{ fn: function(a, b) { return a + b; }, arrow: (a, b) => a + b }";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .ObjectLiteral);
    try std.testing.expectEqual(@as(usize, 2), node.ObjectLiteral.properties.len);

    try std.testing.expectEqualStrings("fn", node.ObjectLiteral.properties[0].key);
    try std.testing.expect(node.ObjectLiteral.properties[0].value.* == .FunctionDeclaration);
    try std.testing.expect(node.ObjectLiteral.properties[0].value.FunctionDeclaration.body.* == .BlockStatement);
    try std.testing.expectEqual(@as(usize, 2), node.ObjectLiteral.properties[0].value.FunctionDeclaration.parameters.len);

    try std.testing.expectEqualStrings("arrow", node.ObjectLiteral.properties[1].key);
    try std.testing.expect(node.ObjectLiteral.properties[1].value.* == .ArrowFunction);
    try std.testing.expect(node.ObjectLiteral.properties[1].value.ArrowFunction.body.* == .BinaryExpression);
    try std.testing.expectEqual(@as(usize, 2), node.ObjectLiteral.properties[1].value.ArrowFunction.parameters.len);

    try std.testing.expect(parser.current_token.type == .EOF);
}
test "new.target parses inside a function" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("function f() { return new.target; }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();
    try std.testing.expect(node.* == .FunctionDeclaration);
    try std.testing.expect(node.FunctionDeclaration.body.* == .BlockStatement);
    try std.testing.expect(node.FunctionDeclaration.body.BlockStatement.statements[0].* == .ReturnStatement);
    try std.testing.expect(node.FunctionDeclaration.body.BlockStatement.statements[0].ReturnStatement.value.?.* == .NewTargetExpression);
}

test "new.target is rejected outside a function" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("new.target");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.UnexpectedToken, parser.parseExpression());
}

test "regex literal parses to a RegExp constructor call" {
    const allocator = std.testing.allocator;
    const input = "/ab+c/gi";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();

    try std.testing.expect(node.* == .NewExpression);
    try std.testing.expect(node.NewExpression.callee.* == .Identifier);
    try std.testing.expectEqualStrings("RegExp", node.NewExpression.callee.Identifier.name);
    try std.testing.expectEqual(@as(usize, 2), node.NewExpression.arguments.len);
    try std.testing.expect(node.NewExpression.arguments[0].* == .StringLiteral);
    try std.testing.expectEqualStrings("ab+c", node.NewExpression.arguments[0].StringLiteral.value);
    try std.testing.expect(node.NewExpression.arguments[1].* == .StringLiteral);
    try std.testing.expectEqualStrings("gi", node.NewExpression.arguments[1].StringLiteral.value);
}

test "division after a number is not a regex literal" {
    const allocator = std.testing.allocator;
    const input = "6 / 3";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();
    try std.testing.expect(node.* == .BinaryExpression);
    try std.testing.expect(node.BinaryExpression.operator == .Divide);
}

test "parse class declaration with fields, accessors and static members" {
    const allocator = std.testing.allocator;
    const input =
        \\class A extends B {
        \\  x = 1;
        \\  static y = 2;
        \\  constructor(a) { this.a = a; }
        \\  m() { return 1; }
        \\  static s() { return 2; }
        \\  get v() { return 3; }
        \\  set v(next) { this.a = next; }
        \\}
    ;
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();
    try std.testing.expectEqual(@as(usize, 1), program.len);
    try std.testing.expect(program[0].* == .ClassDeclaration);
    const cls = program[0].ClassDeclaration;
    try std.testing.expectEqualStrings("A", cls.name);
    try std.testing.expect(cls.superclass != null);
    try std.testing.expectEqualStrings("B", cls.superclass.?.Identifier.name);
    try std.testing.expectEqual(@as(usize, 2), cls.fields.len);
    try std.testing.expectEqualStrings("x", cls.fields[0].name);
    try std.testing.expect(!cls.fields[0].is_static);
    try std.testing.expectEqualStrings("y", cls.fields[1].name);
    try std.testing.expect(cls.fields[1].is_static);
    try std.testing.expectEqual(@as(usize, 5), cls.methods.len);
    try std.testing.expect(cls.methods[0].kind == .constructor);
    try std.testing.expect(cls.methods[1].kind == .method);
    try std.testing.expect(cls.methods[2].is_static);
    try std.testing.expect(cls.methods[3].kind == .get);
    try std.testing.expect(cls.methods[4].kind == .set);
}

test "parse class expression with private field" {
    const allocator = std.testing.allocator;
    const input = "const C = class { #value = 1; get value() { return this.#value; } };";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();
    try std.testing.expectEqual(@as(usize, 1), program.len);
    try std.testing.expect(program[0].* == .ConstantDeclaration);
    const init = program[0].ConstantDeclaration.value.?;
    try std.testing.expect(init.* == .ClassExpression);
    try std.testing.expectEqualStrings("#value", init.ClassExpression.fields[0].name);
    try std.testing.expectEqual(@as(usize, 1), init.ClassExpression.methods.len);
    try std.testing.expect(init.ClassExpression.methods[0].kind == .get);
}

test "parse async function with await" {
    const allocator = std.testing.allocator;
    const input = "async function f() { return await p; }";
    var lexer = Lexer.init(input);
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();
    try std.testing.expect(node.* == .FunctionDeclaration);
    try std.testing.expect(node.FunctionDeclaration.is_async);
    const body = node.FunctionDeclaration.body;
    try std.testing.expect(body.* == .BlockStatement);
    try std.testing.expectEqual(@as(usize, 1), body.BlockStatement.statements.len);
    const ret = body.BlockStatement.statements[0];
    try std.testing.expect(ret.* == .ReturnStatement);
    try std.testing.expect(ret.ReturnStatement.value.?.* == .AwaitExpression);
}

test "parse async arrow forms" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("async (x) => await x");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();
    try std.testing.expect(node.* == .ArrowFunction);
    try std.testing.expect(node.ArrowFunction.is_async);
    try std.testing.expectEqual(@as(usize, 1), node.ArrowFunction.parameters.len);
}

test "async remains a valid identifier" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("const async = 2;");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();
    try std.testing.expect(node.* == .ConstantDeclaration);
    try std.testing.expectEqualStrings("async", node.ConstantDeclaration.name);
}

test "declarations may omit initializers and list declarators" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("var a, b = 1, c;");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();
    try std.testing.expect(node.* == .BlockStatement);
    const statements = node.BlockStatement.statements;
    try std.testing.expectEqual(@as(usize, 3), statements.len);
    try std.testing.expect(statements[0].* == .VariableDeclaration);
    try std.testing.expect(statements[0].VariableDeclaration.value == null);
    try std.testing.expectEqualStrings("b", statements[1].VariableDeclaration.name);
    try std.testing.expect(statements[1].VariableDeclaration.value != null);
    try std.testing.expect(statements[2].* == .VariableDeclaration);
    try std.testing.expect(statements[2].VariableDeclaration.value == null);
}

test "let declaration requires a binding identifier" {
    // In sloppy code `let =` starts an assignment to the identifier
    // `let`, so the failure is the missing right-hand side instead.
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("let =");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.UnexpectedToken, parser.parseStatement());
}

test "async generator declarations are marked async" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("async function* count() { yield 1; }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();
    try std.testing.expect(node.* == .GeneratorDeclaration);
    try std.testing.expect(node.GeneratorDeclaration.is_async);
    try std.testing.expectEqualStrings("count", node.GeneratorDeclaration.name);
}

test "for await loops are marked await" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("for await (const value of values) { console.log(value); }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();
    try std.testing.expect(node.* == .ForOfLoop);
    try std.testing.expect(node.ForOfLoop.is_await);
}

test "for await rejects the in form" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("for await (const value in values) {}");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.UnexpectedToken, parser.parseStatement());
}

test "for await rejects the c-style form" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("for await (;;) {}");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.UnexpectedToken, parser.parseStatement());
}

test "tagged template desugars with receiver and template object" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("obj.tag`a${1}b`");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseExpression();
    try std.testing.expect(node.* == .MethodCall);
    try std.testing.expectEqualStrings("tag", node.MethodCall.method);
    try std.testing.expect(node.MethodCall.object.* == .Identifier);
    try std.testing.expectEqualStrings("obj", node.MethodCall.object.Identifier.name);
    try std.testing.expectEqual(@as(usize, 2), node.MethodCall.arguments.len);
    const template = node.MethodCall.arguments[0];
    try std.testing.expect(template.* == .ObjectLiteral);
    var found_raw = false;
    for (template.ObjectLiteral.properties) |property| {
        if (std.mem.eql(u8, property.key, "raw")) {
            found_raw = true;
            try std.testing.expect(property.value.* == .ArrayLiteral);
            try std.testing.expectEqual(@as(usize, 2), property.value.ArrayLiteral.elements.len);
        }
    }
    try std.testing.expect(found_raw);
}

test "untagged template rejects invalid escapes" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("`\\u{10FFFFF}`");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.InvalidEscapeSequence, parser.parseExpression());
}

test "plain for-of loops are not marked await" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("for (const value of values) { console.log(value); }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const node = try parser.parseStatement();
    try std.testing.expect(node.* == .ForOfLoop);
    try std.testing.expect(!node.ForOfLoop.is_await);
}

test "debugger statement parses as a no-op" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("debugger; 1;");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();
    try std.testing.expectEqual(@as(usize, 2), program.len);
    try std.testing.expect(program[0].* == .VoidLiteral);
    try std.testing.expect(program[1].* == .IntegerLiteral);
}

test "with is rejected in strict mode" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("\"use strict\"; with ({}) {}");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.InvalidWithInStrictMode, parser.parseProgram());
}

test "with is accepted in sloppy mode" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("with ({ x: 1 }) { x; }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();
    try std.testing.expectEqual(@as(usize, 1), program.len);
    try std.testing.expect(program[0].* == .WithStatement);
}

test "duplicate parameters are rejected in strict functions" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("function f(a, a) { \"use strict\"; }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.DuplicateParameterName, parser.parseProgram());
}

test "duplicate parameters are allowed in sloppy functions" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("function f(a, a) { return a; }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();
    try std.testing.expectEqual(@as(usize, 1), program.len);
}

test "delete of an identifier is rejected in strict mode" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("\"use strict\"; delete x;");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.InvalidDeleteOperand, parser.parseProgram());
}

test "legacy octal literals are rejected in strict mode" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("\"use strict\"; 010;");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    try std.testing.expectError(error.InvalidNumericLiteral, parser.parseProgram());
}

test "legacy octal literals parse as octal in sloppy mode" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("010; 08;");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();
    try std.testing.expectEqual(@as(i64, 8), program[0].IntegerLiteral.value);
    try std.testing.expectEqual(@as(i64, 8), program[1].IntegerLiteral.value);
}

test "break does not consume a label after a line terminator" {
    const allocator = std.testing.allocator;
    var lexer = Lexer.init("while (true) { break\nlabel; }");
    var parser = try Parser.init(&lexer, allocator);
    defer parser.deinit();
    const program = try parser.parseProgram();
    const loop = program[0].WhileLoop;
    try std.testing.expect(loop.body.* == .BlockStatement);
    const brk = loop.body.BlockStatement.statements[0];
    try std.testing.expect(brk.* == .BreakStatement);
    try std.testing.expect(brk.BreakStatement.label == null);
}
