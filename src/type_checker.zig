const std = @import("std");
const ast = @import("ast.zig");

/// Lightweight TypeScript checker. The runtime erases types at parse time;
/// this pass only validates explicitly annotated declarations, assignments,
/// and return statements whose value has a statically obvious literal type.
/// Named/structural/generic types are accepted without deep resolution.
pub const TypeChecker = struct {
    allocator: std.mem.Allocator,
    has_errors: bool,
    file_path: []const u8,
    annotations: std.StringHashMap([]const u8),
    current_return_type: ?[]const u8 = null,
    current_return_line: usize = 0,

    pub const TypeError = struct {
        line: usize,
        column: usize,
        message: []const u8,
    };

    pub fn init(allocator: std.mem.Allocator, file_path: []const u8) TypeChecker {
        return TypeChecker{
            .allocator = allocator,
            .has_errors = false,
            .file_path = file_path,
            .annotations = std.StringHashMap([]const u8).init(allocator),
        };
    }

    pub fn deinit(self: *TypeChecker) void {
        self.annotations.deinit();
    }

    pub fn check(self: *TypeChecker, program: []const *ast.Node) void {
        for (program) |node| self.checkNode(node);
    }

    const Kind = enum { any, number, string, boolean, nullish, undefined, object, array, function };

    fn kindName(kind: Kind) []const u8 {
        return switch (kind) {
            .any => "any",
            .number => "number",
            .string => "string",
            .boolean => "boolean",
            .nullish => "null",
            .undefined => "undefined",
            .object => "object",
            .array => "array",
            .function => "function",
        };
    }

    fn report(self: *TypeChecker, line: usize, message: []const u8) void {
        self.has_errors = true;
        std.debug.print("{s}:{d}:1: error: {s}\n", .{ self.file_path, line, message });
    }

    fn reportMismatch(self: *TypeChecker, line: usize, annotation: []const u8, actual: Kind) void {
        var buf: [256]u8 = undefined;
        const message = std.fmt.bufPrint(&buf, "Type '{s}' is not assignable to type '{s}'.", .{ kindName(actual), annotation }) catch "Type mismatch.";
        self.report(line, message);
    }

    fn infer(self: *TypeChecker, node: *ast.Node) Kind {
        return switch (node.*) {
            .IntegerLiteral, .FloatLiteral, .BigIntLiteral => .number,
            .StringLiteral => .string,
            .BooleanLiteral => .boolean,
            .NullLiteral => .nullish,
            .VoidLiteral => .undefined,
            .ArrayLiteral => .array,
            .ObjectLiteral => .object,
            .ArrowFunction, .FunctionDeclaration, .GeneratorDeclaration => .function,
            .Identifier => |id| self.annotationKind(id.name),
            else => .any,
        };
    }

    fn annotationKind(self: *TypeChecker, name: []const u8) Kind {
        const annotation = self.annotations.get(name) orelse return .any;
        var it = std.mem.splitScalar(u8, annotation, '|');
        var only: ?Kind = null;
        while (it.next()) |part| {
            const trimmed = std.mem.trim(u8, part, " \t\r\n");
            const kind = primitiveKind(trimmed);
            if (kind == .any) return .any;
            if (only) |prev| {
                if (prev != kind) return .any;
            } else only = kind;
        }
        return only orelse .any;
    }

    fn primitiveKind(text: []const u8) Kind {
        if (text.len == 0) return .any;
        if (std.mem.eql(u8, text, "number")) return .number;
        if (std.mem.eql(u8, text, "string")) return .string;
        if (std.mem.eql(u8, text, "boolean")) return .boolean;
        if (std.mem.eql(u8, text, "null")) return .nullish;
        if (std.mem.eql(u8, text, "undefined") or std.mem.eql(u8, text, "void")) return .undefined;
        if (std.mem.eql(u8, text, "object")) return .object;
        if (std.mem.startsWith(u8, text, "Array<") or std.mem.endsWith(u8, text, "[]")) return .array;
        if (text[0] == '{') return .object;
        if (std.mem.indexOf(u8, text, "=>") != null) return .function;
        return .any;
    }

    fn compatible(annotation: []const u8, actual: Kind) bool {
        if (actual == .any) return true;
        var already = false;
        var it = std.mem.splitScalar(u8, annotation, '|');
        while (it.next()) |part| {
            const trimmed = std.mem.trim(u8, part, " \t\r\n");
            const expected = primitiveKind(trimmed);
            if (expected == .any) continue;
            already = true;
            const ok = switch (expected) {
                .number => actual == .number,
                .string => actual == .string,
                .boolean => actual == .boolean,
                .nullish => actual == .nullish,
                .undefined => actual == .undefined,
                .object => actual == .object,
                .array => actual == .array,
                .function => actual == .function,
                .any => true,
            };
            if (ok) return true;
        }
        // Unknown named type: cannot resolve here, so accept it.
        return !already;
    }

    fn checkDeclaration(self: *TypeChecker, name: []const u8, value: ?*ast.Node, annotation: ?[]const u8, line: usize) void {
        if (annotation) |ann| {
            self.annotations.put(name, ann) catch {};
            if (value) |v| {
                self.checkExpr(v);
                const actual = self.infer(v);
                if (!compatible(ann, actual)) self.reportMismatch(line, ann, actual);
            }
        } else if (value) |v| {
            self.checkExpr(v);
        }
    }

    fn checkFunction(self: *TypeChecker, params: [][]const u8, param_types: []?[]const u8, return_type: ?[]const u8, body: *ast.Node, line: usize) void {
        for (params, 0..) |param, i| {
            if (i < param_types.len) {
                if (param_types[i]) |ann| self.annotations.put(param, ann) catch {};
            }
        }
        const saved_return = self.current_return_type;
        const saved_line = self.current_return_line;
        self.current_return_type = return_type;
        self.current_return_line = line;
        defer {
            self.current_return_type = saved_return;
            self.current_return_line = saved_line;
        }
        self.checkNode(body);
    }

    fn checkExpr(self: *TypeChecker, node: *ast.Node) void {
        switch (node.*) {
            .ArrowFunction => |f| self.checkFunction(f.parameters, f.param_types, f.return_type, f.body, f.line),
            .FunctionDeclaration => |f| self.checkFunction(f.parameters, f.param_types, f.return_type, f.body, f.line),
            .ConditionalExpression => |c| {
                self.checkExpr(c.consequent);
                self.checkExpr(c.alternate);
            },
            .BinaryExpression => |b| {
                self.checkExpr(b.left);
                self.checkExpr(b.right);
            },
            .Assignment => |a| self.checkExpr(a.value),
            else => {},
        }
    }

    fn checkNode(self: *TypeChecker, node: *ast.Node) void {
        switch (node.*) {
            .ConstantDeclaration => |d| self.checkDeclaration(d.name, d.value, d.type_annotation, d.type_line),
            .VariableDeclaration => |d| self.checkDeclaration(d.name, d.value, d.type_annotation, d.type_line),
            .LetDeclaration => |d| self.checkDeclaration(d.name, d.value, d.type_annotation, d.type_line),
            .UsingDeclaration => |d| self.checkDeclaration(d.name, d.value, d.type_annotation, d.type_line),
            .BlockStatement => |b| for (b.statements) |stmt| self.checkNode(stmt),
            .ExportStatement => |e| self.checkNode(e.declaration),
            .IfStatement => |s| {
                self.checkExpr(s.condition);
                self.checkNode(s.consequence);
                if (s.alternative) |alt| self.checkNode(alt);
            },
            .WhileLoop => |s| {
                self.checkExpr(s.condition);
                self.checkNode(s.body);
            },
            .DoWhileLoop => |s| {
                self.checkNode(s.body);
                self.checkExpr(s.condition);
            },
            .ForLoop => |s| {
                if (s.init) |init_node| self.checkNode(init_node);
                if (s.condition) |cond| self.checkExpr(cond);
                if (s.increment) |inc| self.checkExpr(inc);
                self.checkNode(s.body);
            },
            .ForOfLoop => |s| {
                self.checkExpr(s.iterable);
                self.checkNode(s.body);
            },
            .ForInLoop => |s| {
                self.checkExpr(s.object);
                self.checkNode(s.body);
            },
            .WithStatement => |s| {
                self.checkExpr(s.object);
                self.checkNode(s.body);
            },
            .LabeledStatement => |s| self.checkNode(s.body),
            .SwitchStatement => |s| {
                self.checkExpr(s.discriminant);
                for (s.cases) |case_node| self.checkNode(case_node);
            },
            .SwitchCase => |c| {
                if (c.test_expr) |t| self.checkExpr(t);
                self.checkNode(c.consequent);
            },
            .TryCatchFinally => |t| {
                self.checkNode(t.body);
                if (t.catch_pattern) |cp| self.checkExpr(cp);
                if (t.catch_body) |cb| self.checkNode(cb);
                if (t.finally_body) |fb| self.checkNode(fb);
            },
            .FunctionDeclaration => |f| self.checkFunction(f.parameters, f.param_types, f.return_type, f.body, f.line),
            .GeneratorDeclaration => |f| self.checkFunction(f.parameters, f.param_types, f.return_type, f.body, f.line),
            .ClassDeclaration => |c| {
                if (c.superclass) |s| self.checkExpr(s);
                for (c.methods) |m| {
                    self.checkNode(m.function);
                    if (m.key_expr) |ke| self.checkExpr(ke);
                }
                for (c.fields) |field| {
                    if (field.value) |v| self.checkExpr(v);
                    if (field.key_expr) |ke| self.checkExpr(ke);
                }
            },
            .ClassExpression => |c| {
                if (c.superclass) |s| self.checkExpr(s);
                for (c.methods) |m| {
                    self.checkNode(m.function);
                    if (m.key_expr) |ke| self.checkExpr(ke);
                }
                for (c.fields) |field| {
                    if (field.value) |v| self.checkExpr(v);
                    if (field.key_expr) |ke| self.checkExpr(ke);
                }
            },
            .ReturnStatement => |r| {
                if (r.value) |v| {
                    self.checkExpr(v);
                    if (self.current_return_type) |ann| {
                        const actual = self.infer(v);
                        if (!compatible(ann, actual)) self.reportMismatch(self.current_return_line, ann, actual);
                    }
                }
            },
            .Assignment => |a| {
                self.checkExpr(a.value);
                if (self.annotations.get(a.name)) |ann| {
                    const actual = self.infer(a.value);
                    if (!compatible(ann, actual)) self.reportMismatch(a.line, ann, actual);
                }
            },
            else => {},
        }
    }
};
