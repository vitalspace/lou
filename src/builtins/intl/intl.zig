const std = @import("std");
const Types = @import("../../types/types.zig");
const icu = @import("icu.zig");
const supported = @import("supported_values.zig");
const throwError = @import("../error.zig").throwError;

/// `Intl()` constructor — creates a namespace js_object with `@@type="Intl"`.
/// The object itself has no data; it serves as the carrier for the
/// `NumberFormat` and `DateTimeFormat` methods registered on INTL_OBJECT.
pub fn IntlConstructor(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    _ = args;
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    obj.properties.put("@@type", .{ .string = "Intl" }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

/// Helper: detect if args[0] is the Intl namespace object (method call) vs a real arg (new).
fn isMethodCall(args: []Types.Value) bool {
    if (args.len == 0) return false;
    if (args[0] != .js_object) return false;
    const type_val = args[0].js_object.properties.get("@@type") orelse return false;
    return type_val == .string and std.mem.eql(u8, type_val.string, "Intl");
}

/// Helper: coerce argument at `idx` to a string, defaulting to `"en-US"`.
fn localeFrom(args: []Types.Value, idx: usize) []const u8 {
    if (idx < args.len and args[idx] == .string) return args[idx].string;
    return "en-US";
}

/// Helper: coerce a Value to f64.
fn toF64(v: Types.Value) f64 {
    return switch (v) {
        .integer => |i| @as(f64, @floatFromInt(i)),
        .float => |f| f,
        else => std.math.nan(f64),
    };
}

/// Locale separators table.
const LocaleSeparators = struct {
    thousands: []const u8,
    decimal: u8,
};

fn separatorsFor(locale: []const u8) LocaleSeparators {
    if (std.mem.eql(u8, locale, "de-DE") or std.mem.startsWith(u8, locale, "de")) {
        return .{ .thousands = ".", .decimal = ',' };
    }
    if (std.mem.startsWith(u8, locale, "fr")) {
        // French groups with a narrow no-break space.
        return .{ .thousands = "\u{202F}", .decimal = ',' };
    }
    // en-US, es-MX, ja-JP, and all others default to en-US style
    return .{ .thousands = ",", .decimal = '.' };
}

/// Helper: format a number with locale-aware thousands/decimal separators.
pub fn formatNumberLocale(allocator: std.mem.Allocator, n: f64, locale: []const u8) ![]const u8 {
    const is_neg = n < 0;
    const abs_n = @abs(n);
    const whole: i64 = @intFromFloat(@floor(abs_n));
    const frac = abs_n - @floor(abs_n);
    const sep = separatorsFor(locale);

    // Whole part string
    const whole_str = try std.fmt.allocPrint(allocator, "{d}", .{whole});
    defer allocator.free(whole_str);

    // Build separated whole part into a fixed buffer
    var buf: [256]u8 = undefined;
    var buf_idx: usize = 0;

    const len = whole_str.len;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (i > 0 and (len - i) % 3 == 0) {
            @memcpy(buf[buf_idx..][0..sep.thousands.len], sep.thousands);
            buf_idx += sep.thousands.len;
        }
        buf[buf_idx] = whole_str[i];
        buf_idx += 1;
    }

    // Fractional part (up to 2 decimals, trailing zeros trimmed).
    var frac_val: u32 = @intFromFloat(@round(frac * 100));
    if (frac_val == 0) {
        if (is_neg) {
            return try std.fmt.allocPrint(allocator, "-{s}", .{buf[0..buf_idx]});
        } else {
            return try allocator.dupe(u8, buf[0..buf_idx]);
        }
    }
    const one_digit = frac_val % 10 == 0;
    if (one_digit) frac_val /= 10;
    if (is_neg) {
        if (one_digit) return try std.fmt.allocPrint(allocator, "-{s}{c}{d}", .{ buf[0..buf_idx], sep.decimal, frac_val });
        return try std.fmt.allocPrint(allocator, "-{s}{c}{d:0>2}", .{ buf[0..buf_idx], sep.decimal, frac_val });
    }
    if (one_digit) return try std.fmt.allocPrint(allocator, "{s}{c}{d}", .{ buf[0..buf_idx], sep.decimal, frac_val });
    return try std.fmt.allocPrint(allocator, "{s}{c}{d:0>2}", .{ buf[0..buf_idx], sep.decimal, frac_val });
}

fn intOptionProp(opts: Types.Value, key: []const u8) ?f64 {
    if (opts != .js_object) return null;
    const v = opts.js_object.properties.get(key) orelse return null;
    return toF64(v);
}

/// Validate an integer-valued option in [min, max]; truncates via
/// ToIntegerOrInfinity semantics of the stored number. Returns null
/// (after setting a RangeError) when out of range.
fn checkedIntOption(env: *Types.Environment, opts: Types.Value, key: []const u8, min: i64, max: i64) ?i64 {
    const raw = intOptionProp(opts, key) orelse return null;
    if (std.math.isNan(raw)) return null;
    const n: i64 = if (std.math.isInf(raw)) (if (raw > 0) max + 1 else min - 1) else @intFromFloat(@trunc(raw));
    if (n < min or n > max) {
        _ = failWith(env, "RangeError", "NumberFormat option out of range");
        return -1;
    }
    return n;
}

/// `Intl.prototype.NumberFormat(locale, options)` — called as method
/// on Intl object, or via `new`. Returns a `NumberFormat` js_object
/// tagged with `@@type="NumberFormat"` carrying its resolved options.
pub fn IntlNumberFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const method = isMethodCall(args);
    const loc_idx: usize = if (method) 1 else 0;
    const opts_idx: usize = if (method) 2 else 1;
    var locale: []const u8 = "en-US";
    if (loc_idx < args.len and args[loc_idx] != .void) {
        locale = resolveLocale(env, args[loc_idx]) orelse return failWith(env, "RangeError", "Invalid language tag");
    }
    const obj = localeObject(env, "NumberFormat", locale) orelse return .{ .value = .{ .void = {} } };
    const opts: Types.Value = if (opts_idx < args.len) args[opts_idx] else .{ .void = {} };
    const has_opts = opts != .void;

    var style: []const u8 = "decimal";
    if (has_opts) {
        style = enumOpt(opts, "style", &.{ "decimal", "currency", "percent", "unit" }, "decimal") orelse return failWith(env, "RangeError", "Invalid style option");
    }
    putOwnedString(env, obj, "style", style);

    var currency_digits: i64 = 2;
    if (has_opts and std.mem.eql(u8, style, "currency")) {
        const cur = optionsString(opts, "currency") orelse return failWith(env, "TypeError", "currency option is required for currency style");
        if (!(cur.len == 3 and allAlpha(cur))) return failWith(env, "RangeError", "Invalid currency code");
        var up_buf: [3]u8 = undefined;
        for (cur, 0..) |c, i| up_buf[i] = std.ascii.toUpper(c);
        const owned = env.allocator.dupe(u8, up_buf[0..3]) catch return .{ .value = .{ .void = {} } };
        env.owned_strings.append(env.allocator, owned) catch {};
        obj.properties.put("currency", .{ .string = owned }) catch {};
        currency_digits = icu.currencyFractionDigits(env.allocator, owned);
        const cdisplay = enumOpt(opts, "currencyDisplay", &.{ "symbol", "narrowSymbol", "code", "name" }, "symbol") orelse return failWith(env, "RangeError", "Invalid currencyDisplay option");
        putOwnedString(env, obj, "currencyDisplay", cdisplay);
        const csign = enumOpt(opts, "currencySign", &.{ "standard", "accounting" }, "standard") orelse return failWith(env, "RangeError", "Invalid currencySign option");
        putOwnedString(env, obj, "currencySign", csign);
    }
    if (has_opts and std.mem.eql(u8, style, "unit")) {
        const unit = optionsString(opts, "unit") orelse return failWith(env, "TypeError", "unit option is required for unit style");
        if (!isOneOf(&supported.UNIT_VALUES, unit)) return failWith(env, "RangeError", "Invalid unit");
        putOwnedString(env, obj, "unit", unit);
        const udisplay = enumOpt(opts, "unitDisplay", &.{ "short", "narrow", "long" }, "short") orelse return failWith(env, "RangeError", "Invalid unitDisplay option");
        putOwnedString(env, obj, "unitDisplay", udisplay);
    }

    var notation: []const u8 = "standard";
    if (has_opts) {
        notation = enumOpt(opts, "notation", &.{ "standard", "scientific", "engineering", "compact" }, "standard") orelse return failWith(env, "RangeError", "Invalid notation option");
        if (std.mem.eql(u8, notation, "compact")) {
            const cdisp = enumOpt(opts, "compactDisplay", &.{ "short", "long" }, "short") orelse return failWith(env, "RangeError", "Invalid compactDisplay option");
            putOwnedString(env, obj, "compactDisplay", cdisp);
        }
        if (optionsString(opts, "numberingSystem")) |ns| {
            if (!isOneOf(&supported.NUMBERING_SYSTEM_VALUES, ns)) return failWith(env, "RangeError", "Invalid numbering system");
            putOwnedString(env, obj, "numberingSystem", ns);
        }
    }
    if (propString(obj, "numberingSystem") == null) {
        obj.properties.put("numberingSystem", .{ .string = "latn" }) catch {};
    }

    // Fraction/integer digits with ECMA defaults per style.
    const opt_min_int = if (has_opts) checkedIntOption(env, opts, "minimumIntegerDigits", 1, 21) else null;
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    const opt_min_frac = if (has_opts) checkedIntOption(env, opts, "minimumFractionDigits", 0, 20) else null;
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    const opt_max_frac = if (has_opts) checkedIntOption(env, opts, "maximumFractionDigits", 0, 20) else null;
    if (env.throw_hit) return .{ .value = .{ .void = {} } };
    // Compact notation without fraction options uses significant-digit
    // defaults (ECMA-402): mnfd/mxfd resolve to 0 and the ICU compact
    // pattern decides the rendering.
    const compact_default_frac = std.mem.eql(u8, notation, "compact") and opt_min_frac == null and opt_max_frac == null;
    const default_min_frac: i64 = if (std.mem.eql(u8, style, "currency")) currency_digits else 0;
    const mnfd: i64 = if (compact_default_frac) 0 else opt_min_frac orelse default_min_frac;
    var mxfd: i64 = undefined;
    if (compact_default_frac) {
        mxfd = 0;
    } else if (opt_max_frac) |m| {
        mxfd = m;
    } else if (std.mem.eql(u8, style, "currency")) {
        mxfd = @max(mnfd, currency_digits);
    } else if (std.mem.eql(u8, style, "percent")) {
        mxfd = mnfd;
    } else {
        mxfd = @max(mnfd, 3);
    }
    if (mxfd < mnfd) mxfd = mnfd;
    obj.properties.put("minimumIntegerDigits", .{ .integer = opt_min_int orelse 1 }) catch {};
    obj.properties.put("minimumFractionDigits", .{ .integer = mnfd }) catch {};
    obj.properties.put("maximumFractionDigits", .{ .integer = mxfd }) catch {};
    if (compact_default_frac) {
        obj.properties.put("@@compactDefaultFrac", .{ .boolean = true }) catch {};
        obj.properties.put("minimumSignificantDigits", .{ .integer = 1 }) catch {};
        obj.properties.put("maximumSignificantDigits", .{ .integer = 2 }) catch {};
    }
    if (has_opts) {
        if (checkedIntOption(env, opts, "minimumSignificantDigits", 1, 21)) |v| {
            if (env.throw_hit) return .{ .value = .{ .void = {} } };
            obj.properties.put("minimumSignificantDigits", .{ .integer = v }) catch {};
        }
        if (checkedIntOption(env, opts, "maximumSignificantDigits", 1, 21)) |v| {
            if (env.throw_hit) return .{ .value = .{ .void = {} } };
            obj.properties.put("maximumSignificantDigits", .{ .integer = v }) catch {};
        }
        const mn_sig = numberPropInt(obj, "minimumSignificantDigits", 0);
        const mx_sig = numberPropInt(obj, "maximumSignificantDigits", 0);
        if (mn_sig > 0 and mx_sig > 0 and mx_sig < mn_sig) {
            obj.properties.put("maximumSignificantDigits", .{ .integer = mn_sig }) catch {};
        }
    }

    // useGrouping: false stays boolean in resolvedOptions (Node), true -> "always".
    var grouping: []const u8 = "auto";
    var grouping_bool_false = false;
    var grouping_present = false;
    if (has_opts and opts == .js_object) {
        if (opts.js_object.properties.get("useGrouping")) |ug| {
            grouping_present = true;
            switch (ug) {
                .boolean => |b| {
                    if (b) {
                        grouping = "always";
                    } else {
                        grouping_bool_false = true;
                    }
                },
                .string => |s| {
                    if (!isOneOf(&.{ "always", "auto", "min2", "thousands" }, s)) return failWith(env, "RangeError", "Invalid useGrouping option");
                    grouping = s;
                },
                else => {},
            }
        }
    }
    if (!grouping_present and std.mem.eql(u8, notation, "compact")) grouping = "min2";
    if (grouping_bool_false) {
        obj.properties.put("useGrouping", .{ .boolean = false }) catch {};
    } else {
        putOwnedString(env, obj, "useGrouping", grouping);
    }

    putOwnedString(env, obj, "notation", notation);
    var sign_display: []const u8 = "auto";
    var rounding_mode: []const u8 = "halfExpand";
    var rounding_priority: []const u8 = "auto";
    var trailing: []const u8 = "auto";
    var rounding_increment: i64 = 1;
    if (has_opts) {
        sign_display = enumOpt(opts, "signDisplay", &.{ "auto", "never", "always", "exceptZero", "accounting", "accountingExceptZero" }, "auto") orelse return failWith(env, "RangeError", "Invalid signDisplay option");
        rounding_mode = enumOpt(opts, "roundingMode", &.{ "ceil", "floor", "expand", "trunc", "halfCeil", "halfFloor", "halfExpand", "halfTrunc", "halfEven" }, "halfExpand") orelse return failWith(env, "RangeError", "Invalid roundingMode option");
        rounding_priority = enumOpt(opts, "roundingPriority", &.{ "auto", "morePrecision", "lessPrecision" }, "auto") orelse return failWith(env, "RangeError", "Invalid roundingPriority option");
        trailing = enumOpt(opts, "trailingZeroDisplay", &.{ "auto", "stripIfInteger" }, "auto") orelse return failWith(env, "RangeError", "Invalid trailingZeroDisplay option");
        if (checkedIntOption(env, opts, "roundingIncrement", 1, 500)) |ri| {
            if (env.throw_hit) return .{ .value = .{ .void = {} } };
            rounding_increment = ri;
            const pow10: f64 = std.math.pow(f64, 10.0, @floatFromInt(mxfd));
            if (@mod(pow10, @as(f64, @floatFromInt(ri))) != 0) return failWith(env, "RangeError", "roundingIncrement must divide 10^maximumFractionDigits");
        }
        if (env.throw_hit) return .{ .value = .{ .void = {} } };
    }
    putOwnedString(env, obj, "signDisplay", sign_display);
    obj.properties.put("roundingIncrement", .{ .integer = rounding_increment }) catch {};
    putOwnedString(env, obj, "roundingMode", rounding_mode);
    if (std.mem.eql(u8, notation, "compact") and !(has_opts and optionsString(opts, "roundingPriority") != null)) {
        rounding_priority = "morePrecision";
    }
    putOwnedString(env, obj, "roundingPriority", rounding_priority);
    putOwnedString(env, obj, "trailingZeroDisplay", trailing);
    return .{ .value = .{ .js_object = obj } };
}

fn numberPropInt(this: *Types.ObjectValue, key: []const u8, default: i64) i64 {
    const v = this.properties.get(key) orelse return default;
    return switch (v) {
        .integer => |i| i,
        else => default,
    };
}

fn buildNumberSkeleton(env: *Types.Environment, this: *Types.ObjectValue) ![]u8 {
    var sk = std.ArrayList(u8).initCapacity(env.allocator, 64) catch return error.OutOfMemory;
    errdefer sk.deinit(env.allocator);
    const appendTok = struct {
        fn f(list: *std.ArrayList(u8), allocator: std.mem.Allocator, tok: []const u8) !void {
            if (list.items.len > 0) try list.append(allocator, ' ');
            try list.appendSlice(allocator, tok);
        }
    }.f;
    const style = propString(this, "style") orelse "decimal";
    const notation = propString(this, "notation") orelse "standard";
    if (std.mem.eql(u8, notation, "scientific")) {
        try appendTok(&sk, env.allocator, "scientific");
    } else if (std.mem.eql(u8, notation, "engineering")) {
        try appendTok(&sk, env.allocator, "engineering");
    } else if (std.mem.eql(u8, notation, "compact")) {
        const cdisp = propString(this, "compactDisplay") orelse "short";
        try appendTok(&sk, env.allocator, if (std.mem.eql(u8, cdisp, "long")) "compact-long" else "compact-short");
    }
    if (std.mem.eql(u8, style, "currency")) {
        const cur = propString(this, "currency") orelse "USD";
        const tok = try std.fmt.allocPrint(env.allocator, "currency/{s}", .{cur});
        defer env.allocator.free(tok);
        try appendTok(&sk, env.allocator, tok);
        const csign = propString(this, "currencySign") orelse "standard";
        if (std.mem.eql(u8, csign, "accounting")) try appendTok(&sk, env.allocator, "sign-accounting");
    } else if (std.mem.eql(u8, style, "percent")) {
        try appendTok(&sk, env.allocator, "percent");
    } else if (std.mem.eql(u8, style, "unit")) {
        const unit = propString(this, "unit") orelse "meter";
        const tok = try std.fmt.allocPrint(env.allocator, "unit/{s}", .{unit});
        defer env.allocator.free(tok);
        try appendTok(&sk, env.allocator, tok);
        const udisp = propString(this, "unitDisplay") orelse "short";
        if (std.mem.eql(u8, udisp, "narrow")) {
            try appendTok(&sk, env.allocator, "unit-width-narrow");
        } else if (std.mem.eql(u8, udisp, "short")) {
            try appendTok(&sk, env.allocator, "unit-width-short");
        }
    }
    const min_int = numberPropInt(this, "minimumIntegerDigits", 1);
    if (min_int > 1) {
        const zeros = try env.allocator.alloc(u8, @intCast(min_int));
        defer env.allocator.free(zeros);
        @memset(zeros, '0');
        try appendTok(&sk, env.allocator, zeros);
    }
    const mnfd = numberPropInt(this, "minimumFractionDigits", 0);
    const mxfd = numberPropInt(this, "maximumFractionDigits", 3);
    const compact_default = blk: {
        const v = this.properties.get("@@compactDefaultFrac") orelse break :blk false;
        break :blk v == .boolean and v.boolean;
    };
    if (compact_default) {
        // ICU compact patterns decide the fraction rendering.
    } else if (mxfd == 0) {
        try appendTok(&sk, env.allocator, ".");
    } else {
        try sk.append(env.allocator, ' ');
        try sk.append(env.allocator, '.');
        for (0..@intCast(mnfd)) |_| try sk.append(env.allocator, '0');
        for (0..@intCast(mxfd - mnfd)) |_| try sk.append(env.allocator, '#');
    }
    // Grouping.
    if (this.properties.get("useGrouping")) |ug| {
        if (ug == .boolean and !ug.boolean) {
            try appendTok(&sk, env.allocator, "group-off");
        } else if (ug == .string) {
            if (std.mem.eql(u8, ug.string, "always") or std.mem.eql(u8, ug.string, "thousands")) {
                try appendTok(&sk, env.allocator, "group-thousands");
            } else if (std.mem.eql(u8, ug.string, "min2")) {
                try appendTok(&sk, env.allocator, "group-min2");
            } else if (std.mem.eql(u8, ug.string, "auto")) {
                try appendTok(&sk, env.allocator, "group-auto");
            }
        }
    }
    const sign_display = propString(this, "signDisplay") orelse "auto";
    const sign_tok: ?[]const u8 = blk: {
        if (std.mem.eql(u8, sign_display, "never")) break :blk "sign-never";
        if (std.mem.eql(u8, sign_display, "always")) break :blk "sign-always";
        if (std.mem.eql(u8, sign_display, "exceptZero")) break :blk "sign-except-zero";
        if (std.mem.eql(u8, sign_display, "accounting")) break :blk "sign-accounting";
        if (std.mem.eql(u8, sign_display, "accountingExceptZero")) break :blk "sign-accounting-except-zero";
        break :blk null;
    };
    if (sign_tok) |tok| try appendTok(&sk, env.allocator, tok);
    const rmode = propString(this, "roundingMode") orelse "halfExpand";
    const rmode_tok: []const u8 = blk: {
        if (std.mem.eql(u8, rmode, "ceil")) break :blk "rounding-mode-ceiling";
        if (std.mem.eql(u8, rmode, "floor")) break :blk "rounding-mode-floor";
        if (std.mem.eql(u8, rmode, "expand")) break :blk "rounding-mode-up";
        if (std.mem.eql(u8, rmode, "trunc")) break :blk "rounding-mode-down";
        if (std.mem.eql(u8, rmode, "halfCeil")) break :blk "rounding-mode-half-ceiling";
        if (std.mem.eql(u8, rmode, "halfFloor")) break :blk "rounding-mode-half-floor";
        if (std.mem.eql(u8, rmode, "halfTrunc")) break :blk "rounding-mode-half-down";
        if (std.mem.eql(u8, rmode, "halfEven")) break :blk "rounding-mode-half-even";
        break :blk "rounding-mode-half-up"; // halfExpand (ICU default is half-even)
    };
    try appendTok(&sk, env.allocator, rmode_tok);
    const ns = propString(this, "numberingSystem") orelse "latn";
    if (!std.mem.eql(u8, ns, "latn")) {
        const tok = try std.fmt.allocPrint(env.allocator, "numbering-system/{s}", .{ns});
        defer env.allocator.free(tok);
        try appendTok(&sk, env.allocator, tok);
    }
    return sk.toOwnedSlice(env.allocator);
}

fn numberPartType(field: i32, value: []const u8) []const u8 {
    return switch (field) {
        0 => "integer",
        1 => "fraction",
        2 => "decimal",
        3 => "exponentSeparator",
        4 => if (std.mem.startsWith(u8, value, "-")) "exponentMinusSign" else "plusSign",
        5 => "exponentInteger",
        6 => "group",
        7 => "currency",
        8 => "percentSign",
        10 => if (std.mem.startsWith(u8, value, "+")) "plusSign" else "minusSign",
        11 => "unit",
        12 => "compact",
        else => blk: {
            if (std.mem.eql(u8, value, "∞") or std.mem.startsWith(u8, value, "Infinity")) break :blk "infinity";
            if (std.mem.startsWith(u8, value, "NaN")) break :blk "nan";
            break :blk "literal";
        },
    };
}

const NumberSeg = struct { type_name: []const u8, value: []const u8 };

/// Format with ICU and return the part segments (literals synthesized
/// from span gaps). Currency display code/name substitution applied.
fn buildNumberParts(env: *Types.Environment, this: *Types.ObjectValue, value_in: f64) !std.ArrayList(NumberSeg) {
    const locale = propString(this, "locale") orelse "en-US";
    const style = propString(this, "style") orelse "decimal";
    var value = value_in;
    if (std.mem.eql(u8, style, "percent")) value *= 100;
    const skeleton = try buildNumberSkeleton(env, this);
    defer env.allocator.free(skeleton);
    var res = try icu.formatNumberOnce(env.allocator, locale, skeleton, value);
    defer res.deinit(env.allocator);

    var segs = std.ArrayList(NumberSeg).empty;
    errdefer segs.deinit(env.allocator);
    // ICU yields field spans out of order and overlapping (a whole
    // integer span plus group-separator sub-spans inside it). Partition
    // the text at every span boundary (UTF-16 units) and type each
    // elementary interval by its smallest covering span; uncovered
    // intervals are literals.
    var text16_len: i32 = 0;
    {
        var i: usize = 0;
        while (i < res.text.len) {
            const seq = std.unicode.utf8ByteSequenceLength(res.text[i]) catch 1;
            text16_len += if (seq == 4) 2 else 1;
            i += @min(seq, res.text.len - i);
        }
    }
    var bounds = std.ArrayList(i32).empty;
    defer bounds.deinit(env.allocator);
    try bounds.append(env.allocator, 0);
    try bounds.append(env.allocator, text16_len);
    for (0..res.types.len) |i| {
        try bounds.append(env.allocator, @max(0, @min(res.starts[i], text16_len)));
        try bounds.append(env.allocator, @max(0, @min(res.ends[i], text16_len)));
    }
    std.mem.sort(i32, bounds.items, {}, std.sort.asc(i32));
    var prev_bound: i32 = -1;
    for (bounds.items) |b| {
        if (b == prev_bound) continue;
        if (prev_bound >= 0 and b > prev_bound) {
            const b0 = prev_bound;
            const b1 = b;
            var best: ?usize = null;
            var best_len: i32 = std.math.maxInt(i32);
            for (0..res.types.len) |i| {
                if (res.starts[i] <= b0 and res.ends[i] >= b1) {
                    const span_len = res.ends[i] - res.starts[i];
                    if (span_len < best_len) {
                        best_len = span_len;
                        best = i;
                    }
                }
            }
            const s8 = utf16ToUtf8Offset(res.text, @intCast(b0));
            const e8 = utf16ToUtf8Offset(res.text, @intCast(b1));
            const raw = res.text[s8..e8];
            const type_name: []const u8 = if (best) |bi| numberPartType(res.types[bi], raw) else "literal";
            try segs.append(env.allocator, .{ .type_name = type_name, .value = raw });
        }
        prev_bound = b;
    }

    // Merge adjacent same-type segments.
    var merged = std.ArrayList(NumberSeg).empty;
    errdefer merged.deinit(env.allocator);
    for (segs.items) |seg| {
        if (merged.items.len > 0) {
            const last = &merged.items[merged.items.len - 1];
            if (std.mem.eql(u8, last.type_name, seg.type_name)) {
                const joined = try std.fmt.allocPrint(env.allocator, "{s}{s}", .{ last.value, seg.value });
                env.owned_strings.append(env.allocator, joined) catch {};
                last.value = joined;
                continue;
            }
        }
        try merged.append(env.allocator, seg);
    }
    segs.deinit(env.allocator);

    // currencyDisplay code/name: substitute the currency part.
    if (std.mem.eql(u8, style, "currency")) {
        const cdisplay = propString(this, "currencyDisplay") orelse "symbol";
        if (std.mem.eql(u8, cdisplay, "code") or std.mem.eql(u8, cdisplay, "name")) {
            const code = propString(this, "currency") orelse "USD";
            var replacement: []const u8 = code;
            var owned_replacement: ?[]u8 = null;
            if (std.mem.eql(u8, cdisplay, "name")) {
                const plural = pluralCategory(locale, value_in);
                if (icu.currencyPluralName(env.allocator, code, locale, plural)) |nm| {
                    owned_replacement = nm;
                    replacement = nm;
                } else |_| {}
            }
            if (owned_replacement) |r| env.owned_strings.append(env.allocator, r) catch {};
            var out = std.ArrayList(NumberSeg).empty;
            errdefer out.deinit(env.allocator);
            var moved_name = false;
            for (merged.items) |seg| {
                if (std.mem.eql(u8, seg.type_name, "currency")) {
                    if (std.mem.eql(u8, cdisplay, "name")) {
                        // Name goes last: drop here, append after the loop.
                        moved_name = true;
                        continue;
                    }
                    try out.append(env.allocator, .{ .type_name = "currency", .value = replacement });
                    continue;
                }
                // Drop the separator literal that followed a prefix symbol.
                if (moved_name and std.mem.eql(u8, seg.type_name, "literal") and out.items.len == 0) continue;
                try out.append(env.allocator, seg);
            }
            if (moved_name) {
                if (out.items.len > 0) try out.append(env.allocator, .{ .type_name = "literal", .value = " " });
                try out.append(env.allocator, .{ .type_name = "currency", .value = replacement });
            } else {
                // Code prefix needs a separating space before the number.
                if (out.items.len >= 2 and std.mem.eql(u8, out.items[0].type_name, "currency")) {
                    const second = out.items[1];
                    const needs_space = !std.mem.eql(u8, second.type_name, "literal") or
                        (second.value.len == 0 or (second.value[0] != ' ' and second.value[0] != '\u{00A0}' and second.value[0] != '\u{202F}'));
                    if (needs_space) {
                        const tmp = try env.allocator.alloc(NumberSeg, out.items.len + 1);
                        tmp[0] = out.items[0];
                        tmp[1] = .{ .type_name = "literal", .value = "\u{00A0}" };
                        @memcpy(tmp[2..], out.items[1..]);
                        out.deinit(env.allocator);
                        var fixed = std.ArrayList(NumberSeg).empty;
                        try fixed.appendSlice(env.allocator, tmp);
                        env.allocator.free(tmp);
                        out = fixed;
                    }
                }
            }
            merged.deinit(env.allocator);
            merged = out;
        }
    }
    // Segments may point into the ICU result text (freed above via
    // defer on return path of the caller-visible copy): re-own every
    // value into owned_strings so callers can read them safely.
    for (merged.items) |*seg| {
        const owned = env.allocator.dupe(u8, seg.value) catch continue;
        env.owned_strings.append(env.allocator, owned) catch {};
        seg.value = owned;
    }
    return merged;
}

fn isNumberFormatInstance(obj: *Types.ObjectValue) bool {
    const tag = propString(obj, "@@type") orelse return false;
    return std.mem.eql(u8, tag, "NumberFormat");
}

fn numberFormatValue(arg: Types.Value) f64 {
    return switch (arg) {
        .big_int => |b| blk: {
            const digits = b.toString(std.heap.c_allocator) catch break :blk std.math.nan(f64);
            defer std.heap.c_allocator.free(digits);
            break :blk std.fmt.parseFloat(f64, digits) catch std.math.nan(f64);
        },
        else => toF64(arg),
    };
}

/// `NumberFormat.prototype.format(number)` — ICU formatting by default,
/// falling back to the simple locale separator formatter.
pub fn NumberFormatFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return failWith(env, "TypeError", "NumberFormat format called on incompatible receiver");
    const this = args[0].js_object;
    if (!isNumberFormatInstance(this)) return failWith(env, "TypeError", "NumberFormat format called on incompatible receiver");
    const value = if (args.len >= 2) numberFormatValue(args[1]) else std.math.nan(f64);
    if (buildNumberParts(env, this, value)) |parts| {
        var list = parts;
        defer list.deinit(env.allocator);
        var buf = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return .{ .value = .{ .void = {} } };
        defer buf.deinit(env.allocator);
        for (list.items) |seg| buf.appendSlice(env.allocator, seg.value) catch {};
        const owned = env.allocator.dupe(u8, buf.items) catch return .{ .value = .{ .void = {} } };
        env.owned_strings.append(env.allocator, owned) catch {};
        return .{ .value = .{ .string = owned } };
    } else |_| {
        return fallbackNumberFormat(args, env);
    }
}

/// `NumberFormat.prototype.formatToParts(number)`.
pub fn NumberFormatFormatToParts(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return failWith(env, "TypeError", "NumberFormat formatToParts called on incompatible receiver");
    const this = args[0].js_object;
    if (!isNumberFormatInstance(this)) return failWith(env, "TypeError", "NumberFormat formatToParts called on incompatible receiver");
    const value = if (args.len >= 2) numberFormatValue(args[1]) else std.math.nan(f64);
    const arr = Types.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    if (buildNumberParts(env, this, value)) |parts| {
        var list = parts;
        defer list.deinit(env.allocator);
        for (list.items) |seg| makePart(env, arr, seg.type_name, seg.value);
        return .{ .value = .{ .array = arr } };
    } else |_| {
        return .{ .value = .{ .array = arr } };
    }
}

/// `NumberFormat.prototype.resolvedOptions()`.
pub fn NumberFormatResolvedOptions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return failWith(env, "TypeError", "NumberFormat resolvedOptions called on incompatible receiver");
    const this = args[0].js_object;
    if (!isNumberFormatInstance(this)) return failWith(env, "TypeError", "NumberFormat resolvedOptions called on incompatible receiver");
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const style = propString(this, "style") orelse "decimal";
    obj.properties.put("locale", .{ .string = propString(this, "locale") orelse "en-US" }) catch {};
    obj.properties.put("numberingSystem", .{ .string = propString(this, "numberingSystem") orelse "latn" }) catch {};
    obj.properties.put("style", .{ .string = style }) catch {};
    if (std.mem.eql(u8, style, "currency")) {
        obj.properties.put("currency", .{ .string = propString(this, "currency") orelse "USD" }) catch {};
        obj.properties.put("currencyDisplay", .{ .string = propString(this, "currencyDisplay") orelse "symbol" }) catch {};
        obj.properties.put("currencySign", .{ .string = propString(this, "currencySign") orelse "standard" }) catch {};
    }
    if (std.mem.eql(u8, style, "unit")) {
        obj.properties.put("unit", .{ .string = propString(this, "unit") orelse "meter" }) catch {};
        obj.properties.put("unitDisplay", .{ .string = propString(this, "unitDisplay") orelse "short" }) catch {};
    }
    obj.properties.put("minimumIntegerDigits", .{ .integer = numberPropInt(this, "minimumIntegerDigits", 1) }) catch {};
    obj.properties.put("minimumFractionDigits", .{ .integer = numberPropInt(this, "minimumFractionDigits", 0) }) catch {};
    obj.properties.put("maximumFractionDigits", .{ .integer = numberPropInt(this, "maximumFractionDigits", 3) }) catch {};
    if (this.properties.get("minimumSignificantDigits")) |v| obj.properties.put("minimumSignificantDigits", v) catch {};
    if (this.properties.get("maximumSignificantDigits")) |v| obj.properties.put("maximumSignificantDigits", v) catch {};
    if (this.properties.get("useGrouping")) |ug| obj.properties.put("useGrouping", ug) catch {};
    const notation = propString(this, "notation") orelse "standard";
    obj.properties.put("notation", .{ .string = notation }) catch {};
    if (std.mem.eql(u8, notation, "compact")) {
        obj.properties.put("compactDisplay", .{ .string = propString(this, "compactDisplay") orelse "short" }) catch {};
    }
    obj.properties.put("signDisplay", .{ .string = propString(this, "signDisplay") orelse "auto" }) catch {};
    obj.properties.put("roundingIncrement", .{ .integer = numberPropInt(this, "roundingIncrement", 1) }) catch {};
    obj.properties.put("roundingMode", .{ .string = propString(this, "roundingMode") orelse "halfExpand" }) catch {};
    obj.properties.put("roundingPriority", .{ .string = propString(this, "roundingPriority") orelse "auto" }) catch {};
    obj.properties.put("trailingZeroDisplay", .{ .string = propString(this, "trailingZeroDisplay") orelse "auto" }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

/// Minimal locale-separator formatter used when ICU is unavailable.
fn fallbackNumberFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1) return .{ .value = .{ .void = {} } };
    if (args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const num = if (args.len >= 2) toF64(args[1]) else std.math.nan(f64);
    if (std.math.isNan(num)) return .{ .value = .{ .string = "NaN" } };

    var locale: []const u8 = "en-US";
    if (args[0].js_object.properties.get("locale")) |lv| {
        if (lv == .string) locale = lv.string;
    }

    const formatted = formatNumberLocale(env.allocator, num, locale) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, formatted) catch {};
    return .{ .value = .{ .string = formatted } };
}

fn isValidTimeZone(tz: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(tz, "UTC")) return true;
    for (supported.TIME_ZONE_VALUES) |z| {
        if (std.mem.eql(u8, z, tz)) return true;
    }
    // Numeric offset zones such as "+05:30" / "-04:00".
    if (tz.len >= 6 and (tz[0] == '+' or tz[0] == '-')) {
        const hh = tz[1..3];
        if (tz[3] != ':') return false;
        const mm = tz[4..6];
        if (!allDigits(hh) or !allDigits(mm)) return false;
        if (tz.len == 6) return true;
        return tz.len == 9 and tz[6] == ':' and allDigits(tz[7..9]);
    }
    return false;
}

fn isOneOf(values: []const []const u8, v: []const u8) bool {
    for (values) |x| {
        if (std.mem.eql(u8, x, v)) return true;
    }
    return false;
}

fn defaultTimeZone(env: *Types.Environment) []const u8 {
    const root = env.root();
    if (root.default_time_zone) |tz| return tz;
    const tz = icu.defaultTimezone(env.allocator) catch "UTC";
    root.default_time_zone = tz;
    env.owned_strings.append(env.allocator, tz) catch {};
    return tz;
}

/// `Intl.prototype.DateTimeFormat(locale, options)` — called as method
/// on Intl object, or via `new`. Returns a `DateTimeFormat` js_object
/// tagged with `@@type="DateTimeFormat"` carrying its resolved options.
pub fn IntlDateTimeFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const method = isMethodCall(args);
    const loc_idx: usize = if (method) 1 else 0;
    const opts_idx: usize = if (method) 2 else 1;
    var locale: []const u8 = "en-US";
    if (loc_idx < args.len and args[loc_idx] != .void) {
        locale = resolveLocale(env, args[loc_idx]) orelse return failWith(env, "RangeError", "Invalid language tag");
    }
    const obj = localeObject(env, "DateTimeFormat", locale) orelse return .{ .value = .{ .void = {} } };

    var time_zone: []const u8 = defaultTimeZone(env);
    var calendar: []const u8 = "gregory";
    var numbering: []const u8 = "latn";
    var date_style: ?[]const u8 = null;
    var time_style: ?[]const u8 = null;
    var has_components = false;

    if (opts_idx < args.len and args[opts_idx] != .void) {
        const opts = args[opts_idx];
        if (optionsString(opts, "timeZone")) |tz| {
            if (!isValidTimeZone(tz)) return failWith(env, "RangeError", "Invalid time zone");
            if (std.ascii.eqlIgnoreCase(tz, "UTC")) {
                time_zone = "UTC";
            } else {
                const owned = env.allocator.dupe(u8, tz) catch return .{ .value = .{ .void = {} } };
                env.owned_strings.append(env.allocator, owned) catch {};
                time_zone = owned;
            }
        }
        if (optionsString(opts, "calendar")) |cal| {
            if (!isOneOf(&supported.CALENDAR_VALUES, cal)) return failWith(env, "RangeError", "Invalid calendar");
            calendar = cal;
        }
        if (optionsString(opts, "numberingSystem")) |ns| {
            if (!isOneOf(&supported.NUMBERING_SYSTEM_VALUES, ns)) return failWith(env, "RangeError", "Invalid numbering system");
            numbering = ns;
        }
        if (optionsString(opts, "dateStyle")) |ds| {
            if (!isOneOf(&.{ "full", "long", "medium", "short" }, ds)) return failWith(env, "RangeError", "Invalid dateStyle");
            date_style = ds;
        }
        if (optionsString(opts, "timeStyle")) |ts| {
            if (!isOneOf(&.{ "full", "long", "medium", "short" }, ts)) return failWith(env, "RangeError", "Invalid timeStyle");
            time_style = ts;
        }
        const Comp = struct { key: []const u8, allowed: []const []const u8 };
        const comps = [_]Comp{
            .{ .key = "year", .allowed = &.{ "numeric", "2-digit" } },
            .{ .key = "month", .allowed = &.{ "numeric", "2-digit", "long", "short", "narrow" } },
            .{ .key = "day", .allowed = &.{ "numeric", "2-digit" } },
            .{ .key = "weekday", .allowed = &.{ "long", "short", "narrow" } },
            .{ .key = "era", .allowed = &.{ "long", "short", "narrow" } },
            .{ .key = "hour", .allowed = &.{ "numeric", "2-digit" } },
            .{ .key = "minute", .allowed = &.{ "numeric", "2-digit" } },
            .{ .key = "second", .allowed = &.{ "numeric", "2-digit" } },
            .{ .key = "timeZoneName", .allowed = &.{ "long", "short", "longOffset", "shortOffset", "longGeneric", "shortGeneric" } },
            .{ .key = "dayPeriod", .allowed = &.{ "narrow", "short", "long" } },
        };
        for (comps) |comp| {
            if (optionsString(opts, comp.key)) |v| {
                if (!isOneOf(comp.allowed, v)) return failWith(env, "RangeError", "Invalid date/time option");
                putOwnedString(env, obj, comp.key, v);
                has_components = true;
            }
        }
        if (opts == .js_object) {
            if (opts.js_object.properties.get("fractionalSecondDigits")) |fd| {
                const n = toF64(fd);
                if (std.math.isNan(n) or @trunc(n) != n or n < 1 or n > 3) return failWith(env, "RangeError", "Invalid fractionalSecondDigits");
                obj.properties.put("fractionalSecondDigits", .{ .integer = @intFromFloat(n) }) catch {};
                has_components = true;
            }
            if (opts.js_object.properties.get("hour12")) |h12| {
                const truthy = switch (h12) {
                    .boolean => |b| b,
                    .void, .null => false,
                    .integer => |i| i != 0,
                    .float => |f| f != 0.0 and !std.math.isNan(f),
                    .string => |s| s.len > 0,
                    else => true,
                };
                obj.properties.put("hour12", .{ .boolean = truthy }) catch {};
            }
        }
        if (optionsString(opts, "hourCycle")) |hc| {
            if (!isOneOf(&.{ "h11", "h12", "h23", "h24" }, hc)) return failWith(env, "RangeError", "Invalid hourCycle");
            putOwnedString(env, obj, "hourCycle", hc);
        }
        if ((date_style != null or time_style != null) and has_components) {
            return failWith(env, "TypeError", "dateStyle and timeStyle cannot be used together with component options");
        }
    }

    putOwnedString(env, obj, "timeZone", time_zone);
    putOwnedString(env, obj, "calendar", calendar);
    putOwnedString(env, obj, "numberingSystem", numbering);
    if (date_style) |ds| putOwnedString(env, obj, "dateStyle", ds);
    if (time_style) |ts| putOwnedString(env, obj, "timeStyle", ts);
    return .{ .value = .{ .js_object = obj } };
}

fn styleCode(style: []const u8) i32 {
    if (std.mem.eql(u8, style, "full")) return 0;
    if (std.mem.eql(u8, style, "long")) return 1;
    if (std.mem.eql(u8, style, "medium")) return 2;
    return 3; // short
}

fn resolvedHourCycle(env: *Types.Environment, this: *Types.ObjectValue) []const u8 {
    if (propString(this, "hourCycle")) |hc| return hc;
    if (this.properties.get("hour12")) |h12| {
        if (h12 == .boolean) return if (h12.boolean) "h12" else "h23";
    }
    const locale = propString(this, "locale") orelse "en-US";
    return switch (icu.dateHourCycle(env.allocator, locale)) {
        0 => "h11",
        1 => "h12",
        3 => "h24",
        else => "h23",
    };
}

fn buildDateSkeleton(env: *Types.Environment, this: *Types.ObjectValue) ![]u8 {
    var sk = std.ArrayList(u8).initCapacity(env.allocator, 32) catch return error.OutOfMemory;
    errdefer sk.deinit(env.allocator);
    const appendRep = struct {
        fn f(list: *std.ArrayList(u8), allocator: std.mem.Allocator, ch: u8, n: usize) !void {
            for (0..n) |_| try list.append(allocator, ch);
        }
    }.f;
    if (propString(this, "era")) |v| {
        const n: usize = if (std.mem.eql(u8, v, "long")) 4 else if (std.mem.eql(u8, v, "short")) 3 else 1;
        try appendRep(&sk, env.allocator, 'G', n);
    }
    if (propString(this, "year")) |v| try appendRep(&sk, env.allocator, 'y', if (std.mem.eql(u8, v, "2-digit")) 2 else 1);
    if (propString(this, "month")) |v| {
        const n: usize = if (std.mem.eql(u8, v, "long")) 4 else if (std.mem.eql(u8, v, "short")) 3 else if (std.mem.eql(u8, v, "narrow")) 5 else if (std.mem.eql(u8, v, "2-digit")) 2 else 1;
        try appendRep(&sk, env.allocator, 'M', n);
    }
    if (propString(this, "day")) |v| try appendRep(&sk, env.allocator, 'd', if (std.mem.eql(u8, v, "2-digit")) 2 else 1);
    if (propString(this, "weekday")) |v| try appendRep(&sk, env.allocator, 'e', if (std.mem.eql(u8, v, "short")) 3 else 4);
    if (propString(this, "hour")) |v| {
        const cycle = resolvedHourCycle(env, this);
        const ch: u8 = if (std.mem.eql(u8, cycle, "h11")) 'K' else if (std.mem.eql(u8, cycle, "h12")) 'h' else if (std.mem.eql(u8, cycle, "h24")) 'k' else 'H';
        try appendRep(&sk, env.allocator, ch, if (std.mem.eql(u8, v, "2-digit")) 2 else 1);
    }
    if (propString(this, "minute")) |v| try appendRep(&sk, env.allocator, 'm', if (std.mem.eql(u8, v, "2-digit")) 2 else 1);
    if (propString(this, "second")) |v| try appendRep(&sk, env.allocator, 's', if (std.mem.eql(u8, v, "2-digit")) 2 else 1);
    if (this.properties.get("fractionalSecondDigits")) |fd| {
        if (fd == .integer) try appendRep(&sk, env.allocator, 'S', @intCast(fd.integer));
    }
    if (propString(this, "dayPeriod")) |v| {
        const n: usize = if (std.mem.eql(u8, v, "long")) 5 else if (std.mem.eql(u8, v, "short")) 3 else 1;
        try appendRep(&sk, env.allocator, 'a', n);
    }
    if (propString(this, "timeZoneName")) |v| {
        const pat: []const u8 = if (std.mem.eql(u8, v, "long")) "zzzz" else if (std.mem.eql(u8, v, "short")) "z" else if (std.mem.eql(u8, v, "longOffset")) "OOOO" else if (std.mem.eql(u8, v, "shortOffset")) "O" else if (std.mem.eql(u8, v, "longGeneric")) "vvvv" else "v";
        try sk.appendSlice(env.allocator, pat);
    }
    if (sk.items.len == 0) try sk.appendSlice(env.allocator, "yMd");
    return sk.toOwnedSlice(env.allocator);
}

fn dateFormatEpochMs(args: []Types.Value, env: *Types.Environment) f64 {
    if (args.len < 2 or args[1] == .void) {
        const Constructor = @import("../date/constructor.zig");
        return @floatFromInt(Constructor.currentTimeMs());
    }
    _ = env;
    return switch (args[1]) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .js_object => |o| blk: {
            if (o.properties.get("timestamp_ms")) |tsv| {
                break :blk switch (tsv) {
                    .float => |f| f,
                    .integer => |i| @floatFromInt(i),
                    else => std.math.nan(f64),
                };
            }
            break :blk std.math.nan(f64);
        },
        else => std.math.nan(f64),
    };
}

fn formatDateViaIcu(env: *Types.Environment, this: *Types.ObjectValue, epoch_ms: f64) !icu.Result {
    const locale = propString(this, "locale") orelse "en-US";
    const time_zone = propString(this, "timeZone") orelse "UTC";
    if (propString(this, "dateStyle") != null or propString(this, "timeStyle") != null) {
        const ds: i32 = if (propString(this, "dateStyle")) |s| styleCode(s) else -1;
        const ts: i32 = if (propString(this, "timeStyle")) |s| styleCode(s) else -1;
        return icu.formatDateOnce(env.allocator, locale, time_zone, null, ds, ts, epoch_ms);
    }
    const skeleton = try buildDateSkeleton(env, this);
    defer env.allocator.free(skeleton);
    return icu.formatDateOnce(env.allocator, locale, time_zone, skeleton, -1, -1, epoch_ms);
}

/// Replace U+202F before AM/PM markers with a regular space
/// (V8 format() behavior; byte length shrinks by 2 per occurrence).
fn normalizeAmPmSpace(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var out = std.ArrayList(u8).initCapacity(allocator, text.len) catch return error.OutOfMemory;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < text.len) {
        if (i + 3 < text.len and text[i] == 0xE2 and text[i + 1] == 0x80 and text[i + 2] == 0xAF and
            (text[i + 3] == 'A' or text[i + 3] == 'P'))
        {
            try out.append(allocator, ' ');
            i += 3;
        } else {
            try out.append(allocator, text[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(allocator);
}

fn isDateTimeFormatInstance(obj: *Types.ObjectValue) bool {
    const tag = propString(obj, "@@type") orelse return false;
    return std.mem.eql(u8, tag, "DateTimeFormat");
}

/// `DateTimeFormat.prototype.format(date)` — formats a Date (or epoch ms,
/// or the current time) with ICU. Falls back to a minimal M/D/YYYY
/// rendering when ICU is unavailable.
pub fn DateTimeFormatFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return failWith(env, "TypeError", "DateTimeFormat format called on incompatible receiver");
    const this = args[0].js_object;
    if (!isDateTimeFormatInstance(this)) return failWith(env, "TypeError", "DateTimeFormat format called on incompatible receiver");
    const ts = dateFormatEpochMs(args, env);
    if (std.math.isNan(ts)) return failWith(env, "RangeError", "Invalid time value");
    if (formatDateViaIcu(env, this, ts)) |result| {
        var res = result;
        defer res.deinit(env.allocator);
        // V8's format() replaces U+202F before AM/PM with a regular
        // space (formatToParts keeps U+202F — matched by leaving the
        // raw text untouched there).
        const owned = normalizeAmPmSpace(env.allocator, res.text) catch return .{ .value = .{ .void = {} } };
        env.owned_strings.append(env.allocator, owned) catch {};
        return .{ .value = .{ .string = owned } };
    } else |_| {
        return fallbackDateTimeFormat(args, env);
    }
}

/// Map a UDAT field code to the ECMA-402 part type.
fn datePartType(field: i32) []const u8 {
    return switch (field) {
        0 => "era",
        1, 20 => "year",
        2, 26 => "month",
        3 => "day",
        4, 5, 15 => "hour",
        6 => "minute",
        7 => "second",
        8 => "fractionalSecond",
        9, 19, 25 => "weekday",
        14 => "dayPeriod",
        17, 23 => "timeZoneName",
        else => "literal",
    };
}

/// `DateTimeFormat.prototype.formatToParts(date)`.
pub fn DateTimeFormatFormatToParts(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1 or args[0] != .js_object) return failWith(env, "TypeError", "DateTimeFormat formatToParts called on incompatible receiver");
    const this = args[0].js_object;
    if (!isDateTimeFormatInstance(this)) return failWith(env, "TypeError", "DateTimeFormat formatToParts called on incompatible receiver");
    const ts = dateFormatEpochMs(args, env);
    if (std.math.isNan(ts)) return failWith(env, "RangeError", "Invalid time value");
    const arr = Types.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    if (formatDateViaIcu(env, this, ts)) |result| {
        var res = result;
        defer res.deinit(env.allocator);
        // ICU field spans cover only the fields; literals are the gaps.
        // Collect segments (literals synthesized), merge adjacent
        // same-type segments, then emit parts.
        const Seg = struct { type_name: []const u8, start: usize, end: usize };
        var segs = std.ArrayList(Seg).empty;
        defer segs.deinit(env.allocator);
        var pos: usize = 0;
        for (0..res.types.len) |i| {
            const start = utf16ToUtf8Offset(res.text, @intCast(@max(res.starts[i], 0)));
            const end = utf16ToUtf8Offset(res.text, @intCast(@max(res.ends[i], 0)));
            if (start > pos) segs.append(env.allocator, .{ .type_name = "literal", .start = pos, .end = start }) catch {};
            segs.append(env.allocator, .{ .type_name = datePartType(res.types[i]), .start = start, .end = end }) catch {};
            pos = end;
        }
        if (pos < res.text.len) segs.append(env.allocator, .{ .type_name = "literal", .start = pos, .end = res.text.len }) catch {};
        var idx: usize = 0;
        while (idx < segs.items.len) {
            var end_idx = idx + 1;
            while (end_idx < segs.items.len and std.mem.eql(u8, segs.items[end_idx].type_name, segs.items[idx].type_name) and
                segs.items[end_idx].start == segs.items[end_idx - 1].end)
            {
                end_idx += 1;
            }
            makePart(env, arr, segs.items[idx].type_name, res.text[segs.items[idx].start..segs.items[end_idx - 1].end]);
            idx = end_idx;
        }
        return .{ .value = .{ .array = arr } };
    } else |_| {}
    // Fallback: a single literal part with the M/D/YYYY rendering.
    const fallback_args = args;
    const rendered = fallbackDateTimeFormat(fallback_args, env);
    if (rendered == .value and rendered.value == .string) {
        makePart(env, arr, "literal", rendered.value.string);
    }
    return .{ .value = .{ .array = arr } };
}

/// Length of the first run of any of `chars` in an ICU pattern
/// (quoted literals ignored) — 1 for numeric, 2+ for 2-digit fields.
fn patternFieldCount(pattern: []const u8, chars: []const u8) usize {
    var in_quote = false;
    var i: usize = 0;
    while (i < pattern.len) {
        const c = pattern[i];
        if (c == '\'') {
            in_quote = !in_quote;
            i += 1;
            continue;
        }
        if (!in_quote and std.mem.indexOfScalar(u8, chars, c) != null) {
            var n: usize = 0;
            while (i + n < pattern.len and pattern[i + n] == c) n += 1;
            return n;
        }
        i += 1;
    }
    return 0;
}

/// `DateTimeFormat.prototype.resolvedOptions()`.
pub fn DateTimeFormatResolvedOptions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return failWith(env, "TypeError", "DateTimeFormat resolvedOptions called on incompatible receiver");
    const this = args[0].js_object;
    if (!isDateTimeFormatInstance(this)) return failWith(env, "TypeError", "DateTimeFormat resolvedOptions called on incompatible receiver");
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const cycle = resolvedHourCycle(env, this);
    obj.properties.put("locale", .{ .string = propString(this, "locale") orelse "en-US" }) catch {};
    obj.properties.put("calendar", .{ .string = propString(this, "calendar") orelse "gregory" }) catch {};
    obj.properties.put("numberingSystem", .{ .string = propString(this, "numberingSystem") orelse "latn" }) catch {};
    obj.properties.put("timeZone", .{ .string = propString(this, "timeZone") orelse "UTC" }) catch {};
    obj.properties.put("hourCycle", .{ .string = cycle }) catch {};
    obj.properties.put("hour12", .{ .boolean = std.mem.eql(u8, cycle, "h11") or std.mem.eql(u8, cycle, "h12") }) catch {};
    if (propString(this, "dateStyle")) |v| obj.properties.put("dateStyle", .{ .string = v }) catch {};
    if (propString(this, "timeStyle")) |v| obj.properties.put("timeStyle", .{ .string = v }) catch {};
    for ([_][]const u8{ "weekday", "era", "year", "month", "day", "hour", "minute", "second" }) |key| {
        if (propString(this, key)) |v| obj.properties.put(key, .{ .string = v }) catch {};
    }
    // V8 derives resolved hour/minute/second from the actual pattern
    // (en-GB pads numeric hours to two digits), not the raw options.
    if (propString(this, "hour") != null or propString(this, "minute") != null or propString(this, "second") != null) {
        if (buildDateSkeleton(env, this)) |skeleton| {
            defer env.allocator.free(skeleton);
            const locale2 = propString(this, "locale") orelse "en-US";
            if (icu.bestPattern(env.allocator, locale2, skeleton)) |pattern| {
                defer env.allocator.free(pattern);
                const adjustments = [_]struct { key: []const u8, chars: []const u8 }{
                    .{ .key = "hour", .chars = "HhKk" },
                    .{ .key = "minute", .chars = "m" },
                    .{ .key = "second", .chars = "s" },
                };
                for (adjustments) |adj| {
                    const current = propString(this, adj.key) orelse continue;
                    if (!std.mem.eql(u8, current, "numeric")) continue;
                    if (patternFieldCount(pattern, adj.chars) >= 2) {
                        obj.properties.put(adj.key, .{ .string = "2-digit" }) catch {};
                    }
                }
            } else |_| {}
        } else |_| {}
    }
    if (this.properties.get("fractionalSecondDigits")) |fd| obj.properties.put("fractionalSecondDigits", fd) catch {};
    if (propString(this, "timeZoneName")) |v| obj.properties.put("timeZoneName", .{ .string = v }) catch {};
    if (propString(this, "dayPeriod")) |v| obj.properties.put("dayPeriod", .{ .string = v }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

/// Minimal M/D/YYYY rendering used only when ICU is unavailable.
fn fallbackDateTimeFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1) return .{ .value = .{ .void = {} } };
    if (args[0] != .js_object) return .{ .value = .{ .void = {} } };

    const date_val: Types.Value = if (args.len >= 2) args[1] else .{ .void = {} };
    const ts: f64 = switch (date_val) {
        .js_object => |o| blk: {
            if (o.properties.get("timestamp_ms")) |tsv| {
                break :blk switch (tsv) {
                    .float => |f| f,
                    .integer => |i| @as(f64, @floatFromInt(i)),
                    else => std.math.nan(f64),
                };
            }
            break :blk std.math.nan(f64);
        },
        else => std.math.nan(f64),
    };

    if (std.math.isNan(ts)) return .{ .value = .{ .string = "Invalid Date" } };

    const ms: i64 = @intFromFloat(ts);
    const sec = @divFloor(ms, 1000);
    var epoch_day: i64 = @divFloor(sec, 86400);
    var secs_of_day = sec - epoch_day * 86400;
    if (secs_of_day < 0) {
        epoch_day -= 1;
        secs_of_day += 86400;
    }

    // Leap-year-aware conversion from epoch days to YYYY-MM-DD.
    const isLeapYear = struct {
        fn check(y: i64) bool {
            return (@rem(y, 4) == 0 and @rem(y, 100) != 0) or (@rem(y, 400) == 0);
        }
    }.check;

    var year: i64 = 1970;
    while (true) {
        const days_in_year: i64 = if (isLeapYear(year)) 366 else 365;
        if (epoch_day < days_in_year) break;
        epoch_day -= days_in_year;
        year += 1;
    }

    const dim = [_]u8{ 31, if (isLeapYear(year)) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    var month: u8 = 0;
    while (month < 12) : (month += 1) {
        if (epoch_day < dim[month]) break;
        epoch_day -= dim[month];
    }
    const day: i64 = epoch_day + 1;

    // Node default DateTimeFormat("en-US") short date: M/D/YYYY
    const formatted = std.fmt.allocPrint(env.allocator, "{d}/{d}/{d}", .{ month + 1, day, year }) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, formatted) catch {};
    return .{ .value = .{ .string = formatted } };
}

/// Base locale (before '-') used by the lightweight plural rules.
fn localeLanguage(locale: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, locale, '-')) |dash| return locale[0..dash];
    return locale;
}

fn pluralCategory(locale: []const u8, n: f64) []const u8 {
    const lang = localeLanguage(locale);
    const is_one = n == 1.0;
    if (std.mem.eql(u8, lang, "fr")) return if (n == 0.0 or is_one) "one" else "other";
    if (std.mem.eql(u8, lang, "es") or std.mem.eql(u8, lang, "it") or std.mem.eql(u8, lang, "pt")) return if (is_one) "one" else "other";
    if (std.mem.eql(u8, lang, "pl")) {
        if (is_one) return "one";
        const i: i64 = @intFromFloat(@floor(n));
        const mod10 = @mod(i, 10);
        const mod100 = @mod(i, 100);
        if (i != 1 and mod10 >= 2 and mod10 <= 4 and !(mod100 >= 12 and mod100 <= 14)) return "few";
        return "many";
    }
    return if (is_one) "one" else "other";
}

fn localeObject(env: *Types.Environment, tag: []const u8, locale: []const u8) ?*Types.ObjectValue {
    const obj = Types.ObjectValue.init(env.allocator) catch return null;
    obj.prototype = env.getBuiltinPrototype(tag);
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return null;
    };
    obj.properties.put("@@type", .{ .string = tag }) catch {};
    const owned_locale = env.allocator.dupe(u8, locale) catch locale;
    env.owned_strings.append(env.allocator, owned_locale) catch {};
    obj.properties.put("locale", .{ .string = owned_locale }) catch {};
    return obj;
}

fn optionsString(value: Types.Value, key: []const u8) ?[]const u8 {
    if (value != .js_object) return null;
    const prop = value.js_object.properties.get(key) orelse return null;
    return if (prop == .string) prop.string else null;
}

pub fn IntlPluralRules(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const locale = if (isMethodCall(args)) localeFrom(args, 1) else localeFrom(args, 0);
    const opts_idx: usize = if (isMethodCall(args)) 2 else 1;
    const obj = localeObject(env, "PluralRules", locale) orelse return .{ .value = .{ .void = {} } };
    const rule_type = if (opts_idx < args.len) optionsString(args[opts_idx], "type") orelse "cardinal" else "cardinal";
    const type_owned = env.allocator.dupe(u8, rule_type) catch "cardinal";
    env.owned_strings.append(env.allocator, type_owned) catch {};
    obj.properties.put("type", .{ .string = type_owned }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

pub fn PluralRulesSelect(args: []Types.Value, _: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return .{ .value = .{ .string = "other" } };
    const n = toF64(args[1]);
    if (std.math.isNan(n)) return .{ .value = .{ .string = "other" } };
    var locale: []const u8 = "en-US";
    if (args[0].js_object.properties.get("locale")) |lv| {
        if (lv == .string) locale = lv.string;
    }
    return .{ .value = .{ .string = pluralCategory(locale, n) } };
}

fn pluralCategoriesFor(locale: []const u8) []const []const u8 {
    const lang = localeLanguage(locale);
    if (std.mem.eql(u8, lang, "es") or std.mem.eql(u8, lang, "fr")) return &.{ "one", "many", "other" };
    if (std.mem.eql(u8, lang, "pl")) return &.{ "one", "few", "many", "other" };
    return &.{ "one", "other" };
}

pub fn PluralRulesResolvedOptions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    var locale: []const u8 = "en-US";
    if (args[0].js_object.properties.get("locale")) |lv| {
        if (lv == .string) locale = lv.string;
    }
    obj.properties.put("locale", .{ .string = locale }) catch {};
    obj.properties.put("type", .{ .string = "cardinal" }) catch {};
    obj.properties.put("minimumIntegerDigits", .{ .integer = 1 }) catch {};
    obj.properties.put("minimumFractionDigits", .{ .integer = 0 }) catch {};
    obj.properties.put("maximumFractionDigits", .{ .integer = 3 }) catch {};
    const cats = Types.ArrayObject.init(env.allocator) catch return .{ .value = .{ .js_object = obj } };
    env.arrays.append(env.allocator, cats) catch {};
    for (pluralCategoriesFor(locale)) |cat| cats.elements.append(env.allocator, .{ .string = cat }) catch {};
    obj.properties.put("pluralCategories", .{ .array = cats }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

pub fn IntlSegmenter(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const locale = if (isMethodCall(args)) localeFrom(args, 1) else localeFrom(args, 0);
    const opts_idx: usize = if (isMethodCall(args)) 2 else 1;
    const obj = localeObject(env, "Segmenter", locale) orelse return .{ .value = .{ .void = {} } };
    const granularity = if (opts_idx < args.len) optionsString(args[opts_idx], "granularity") orelse "grapheme" else "grapheme";
    const gran_owned = env.allocator.dupe(u8, granularity) catch "grapheme";
    env.owned_strings.append(env.allocator, gran_owned) catch {};
    obj.properties.put("granularity", .{ .string = gran_owned }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

fn appendSegment(env: *Types.Environment, arr: *Types.ArrayObject, input: []const u8, start: usize, end: usize, word_like: ?bool) void {
    const seg = Types.ObjectValue.init(env.allocator) catch return;
    env.objects.append(env.allocator, seg) catch {
        seg.deinit();
        return;
    };
    const text = env.allocator.dupe(u8, input[start..end]) catch return;
    env.owned_strings.append(env.allocator, text) catch {};
    seg.properties.put("segment", .{ .string = text }) catch {};
    seg.properties.put("index", .{ .integer = @intCast(start) }) catch {};
    const input_owned = env.allocator.dupe(u8, input) catch input;
    env.owned_strings.append(env.allocator, input_owned) catch {};
    seg.properties.put("input", .{ .string = input_owned }) catch {};
    if (word_like) |wl| seg.properties.put("isWordLike", .{ .boolean = wl }) catch {};
    arr.elements.append(env.allocator, .{ .js_object = seg }) catch {};
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

fn segmentWords(env: *Types.Environment, arr: *Types.ArrayObject, input: []const u8) void {
    var i: usize = 0;
    while (i < input.len) {
        const start = i;
        if (isWordByte(input[i])) {
            while (i < input.len and isWordByte(input[i])) i += 1;
            appendSegment(env, arr, input, start, i, true);
        } else {
            while (i < input.len and !isWordByte(input[i])) i += 1;
            appendSegment(env, arr, input, start, i, false);
        }
    }
}

fn segmentGraphemes(env: *Types.Environment, arr: *Types.ArrayObject, input: []const u8) void {
    var i: usize = 0;
    while (i < input.len) {
        const start = i;
        const seq_len = std.unicode.utf8ByteSequenceLength(input[i]) catch 1;
        i += @min(@as(usize, seq_len), input.len - i);
        appendSegment(env, arr, input, start, i, null);
    }
}

fn segmentSentences(env: *Types.Environment, arr: *Types.ArrayObject, input: []const u8) void {
    var start: usize = 0;
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        if (input[i] == '.' or input[i] == '!' or input[i] == '?') {
            i += 1;
            while (i < input.len and input[i] == ' ') i += 1;
            appendSegment(env, arr, input, start, i, null);
            start = i;
            if (i < input.len) i -= 1;
        }
    }
    if (start < input.len) appendSegment(env, arr, input, start, input.len, null);
}

pub fn SegmenterSegment(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object or args[1] != .string) return .{ .value = .{ .void = {} } };
    const arr = Types.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    var granularity: []const u8 = "grapheme";
    if (args[0].js_object.properties.get("granularity")) |gv| {
        if (gv == .string) granularity = gv.string;
    }
    if (std.mem.eql(u8, granularity, "word")) {
        segmentWords(env, arr, args[1].string);
    } else if (std.mem.eql(u8, granularity, "sentence")) {
        segmentSentences(env, arr, args[1].string);
    } else {
        segmentGraphemes(env, arr, args[1].string);
    }
    return .{ .value = .{ .array = arr } };
}

pub fn SegmenterResolvedOptions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    if (args[0].js_object.properties.get("locale")) |lv| obj.properties.put("locale", lv) catch {};
    if (args[0].js_object.properties.get("granularity")) |gv| obj.properties.put("granularity", gv) catch {};
    return .{ .value = .{ .js_object = obj } };
}

// === RelativeTimeFormat / ListFormat / DisplayNames / Locale ===

fn failWith(env: *Types.Environment, subtype: []const u8, msg: []const u8) Types.BuiltinResult {
    _ = throwError(env, subtype, .{ .string = msg });
    return .{ .value = .{ .void = {} } };
}

fn isValidLangTag(tag: []const u8) bool {
    if (tag.len == 0 or tag.len > 64) return false;
    if (tag[0] == '-' or tag[tag.len - 1] == '-') return false;
    var i: usize = 0;
    var first = true;
    while (i < tag.len) {
        const start = i;
        while (i < tag.len and tag[i] != '-') : (i += 1) {
            if (!std.ascii.isAlphanumeric(tag[i])) return false;
        }
        const sub = tag[start..i];
        if (sub.len == 0 or sub.len > 8) return false;
        if (first) {
            if (sub.len == 1 and sub[0] != 'x' and sub[0] != 'X' and sub[0] != 'i' and sub[0] != 'I') return false;
            if (sub.len >= 2) {
                for (sub) |c| {
                    if (!std.ascii.isAlphabetic(c)) return false;
                }
            }
            first = false;
        }
        i += 1;
    }
    return true;
}

/// Resolve a locale argument (string, array of strings, or Intl.Locale)
/// to an owned canonical tag. Null when the argument is not a usable
/// locale (wrong type or structurally invalid tag).
fn resolveLocale(env: *Types.Environment, value: Types.Value) ?[]const u8 {
    const raw: []const u8 = switch (value) {
        .string => |s| s,
        .array => |arr| blk: {
            if (arr.elements.items.len == 0) break :blk "en-US";
            const first = arr.elements.items[0];
            if (first != .string) return null;
            break :blk first.string;
        },
        .js_object => |o| blk: {
            if (o.properties.get("baseName")) |bn| {
                if (bn == .string) break :blk bn.string;
            }
            return null;
        },
        else => return null,
    };
    if (!isValidLangTag(raw)) return null;
    var canon_owned: ?[]u8 = icu.canonicalizeLocale(env.allocator, raw) catch null;
    const canon: []const u8 = if (canon_owned) |c| c else raw;
    const owned = env.allocator.dupe(u8, canon) catch return null;
    env.owned_strings.append(env.allocator, owned) catch {};
    if (canon_owned) |c| {
        env.allocator.free(c);
        canon_owned = null;
    }
    return owned;
}

fn propString(obj: *Types.ObjectValue, key: []const u8) ?[]const u8 {
    const v = obj.properties.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn putOwnedString(env: *Types.Environment, obj: *Types.ObjectValue, key: []const u8, value: []const u8) void {
    const owned = env.allocator.dupe(u8, value) catch return;
    env.owned_strings.append(env.allocator, owned) catch {};
    obj.properties.put(key, .{ .string = owned }) catch {};
}

/// Read an enum option: default when absent/non-string, the value when
/// allowed, null when present but not allowed (caller throws RangeError).
fn enumOpt(opts: Types.Value, key: []const u8, allowed: []const []const u8, default: []const u8) ?[]const u8 {
    const v = optionsString(opts, key) orelse return default;
    for (allowed) |a| {
        if (std.mem.eql(u8, a, v)) return v;
    }
    return null;
}

fn stringArray(env: *Types.Environment, items: []const []const u8) Types.BuiltinResult {
    const arr = Types.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };
    for (items) |item| arr.elements.append(env.allocator, .{ .string = item }) catch {};
    return .{ .value = .{ .array = arr } };
}

// --- RelativeTimeFormat ---

fn relativeUnitCode(unit: []const u8) ?i32 {
    // Shim order: 0 year, 1 quarter, 2 month, 3 week, 4 day, 5 hour, 6 minute, 7 second.
    if (std.mem.eql(u8, unit, "year")) return 0;
    if (std.mem.eql(u8, unit, "quarter")) return 1;
    if (std.mem.eql(u8, unit, "month")) return 2;
    if (std.mem.eql(u8, unit, "week")) return 3;
    if (std.mem.eql(u8, unit, "day")) return 4;
    if (std.mem.eql(u8, unit, "hour")) return 5;
    if (std.mem.eql(u8, unit, "minute")) return 6;
    if (std.mem.eql(u8, unit, "second")) return 7;
    return null;
}

pub fn IntlRelativeTimeFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const method = isMethodCall(args);
    const loc_idx: usize = if (method) 1 else 0;
    const opts_idx: usize = if (method) 2 else 1;
    var locale: []const u8 = "en-US";
    if (loc_idx < args.len and args[loc_idx] != .void) {
        locale = resolveLocale(env, args[loc_idx]) orelse return failWith(env, "RangeError", "Invalid language tag");
    }
    const obj = localeObject(env, "RelativeTimeFormat", locale) orelse return .{ .value = .{ .void = {} } };
    var style: []const u8 = "long";
    var numeric: []const u8 = "always";
    if (opts_idx < args.len and args[opts_idx] != .void) {
        style = enumOpt(args[opts_idx], "style", &.{ "long", "short", "narrow" }, "long") orelse return failWith(env, "RangeError", "Invalid style option");
        numeric = enumOpt(args[opts_idx], "numeric", &.{ "always", "auto" }, "always") orelse return failWith(env, "RangeError", "Invalid numeric option");
    }
    putOwnedString(env, obj, "style", style);
    putOwnedString(env, obj, "numeric", numeric);
    return .{ .value = .{ .js_object = obj } };
}

fn fallbackRelative(allocator: std.mem.Allocator, value: f64, unit: []const u8, numeric_auto: bool) ![]u8 {
    const clamped = @min(@max(value, -9e15), 9e15);
    const n: i64 = @intFromFloat(clamped);
    if (numeric_auto) {
        if (std.mem.eql(u8, unit, "day") and n == -1) return allocator.dupe(u8, "yesterday");
        if (std.mem.eql(u8, unit, "day") and n == 1) return allocator.dupe(u8, "tomorrow");
        if (std.mem.eql(u8, unit, "day") and n == 0) return allocator.dupe(u8, "today");
        if (std.mem.eql(u8, unit, "week") and n == -1) return allocator.dupe(u8, "last week");
        if (std.mem.eql(u8, unit, "week") and n == 1) return allocator.dupe(u8, "next week");
        if (std.mem.eql(u8, unit, "month") and n == -1) return allocator.dupe(u8, "last month");
        if (std.mem.eql(u8, unit, "month") and n == 1) return allocator.dupe(u8, "next month");
        if (std.mem.eql(u8, unit, "year") and n == -1) return allocator.dupe(u8, "last year");
        if (std.mem.eql(u8, unit, "year") and n == 1) return allocator.dupe(u8, "next year");
    }
    const abs_n: u64 = if (n >= 0) @intCast(n) else @intCast(-n);
    const name = if (abs_n == 1) unit else try std.fmt.allocPrint(allocator, "{s}s", .{unit});
    defer if (abs_n != 1) allocator.free(name);
    if (n < 0) return std.fmt.allocPrint(allocator, "{d} {s} ago", .{ abs_n, name });
    return std.fmt.allocPrint(allocator, "in {d} {s}", .{ abs_n, name });
}

pub fn RelativeTimeFormatFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return failWith(env, "TypeError", "RelativeTimeFormat format requires an instance");
    const raw_value = toF64(args[1]);
    if (std.math.isNan(raw_value) or std.math.isInf(raw_value)) return failWith(env, "RangeError", "Invalid value");
    if (args.len < 3 or args[2] != .string) return failWith(env, "TypeError", "Unit must be a string");
    if (!std.mem.eql(u8, propString(args[0].js_object, "@@type") orelse "", "RelativeTimeFormat")) return failWith(env, "TypeError", "RelativeTimeFormat format called on incompatible receiver");
    const unit_str = args[2].string;
    const unit_code = relativeUnitCode(unit_str) orelse return failWith(env, "RangeError", "Invalid unit");
    const value: f64 = @trunc(raw_value);
    const this = args[0].js_object;
    const locale = propString(this, "locale") orelse "en-US";
    const style = propString(this, "style") orelse "long";
    const numeric = propString(this, "numeric") orelse "always";
    const style_code: i32 = if (std.mem.eql(u8, style, "short")) 1 else if (std.mem.eql(u8, style, "narrow")) 2 else 0;
    const formatted = icu.formatRelativeOnce(env.allocator, locale, style_code, value, unit_code, std.mem.eql(u8, numeric, "auto")) catch
        fallbackRelative(env.allocator, value, unit_str, std.mem.eql(u8, numeric, "auto")) catch
        return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, formatted) catch {};
    return .{ .value = .{ .string = formatted } };
}

pub fn RelativeTimeFormatResolvedOptions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const this = args[0].js_object;
    obj.properties.put("locale", .{ .string = propString(this, "locale") orelse "en-US" }) catch {};
    obj.properties.put("style", .{ .string = propString(this, "style") orelse "long" }) catch {};
    obj.properties.put("numeric", .{ .string = propString(this, "numeric") orelse "always" }) catch {};
    obj.properties.put("numberingSystem", .{ .string = "latn" }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

// --- ListFormat ---

pub fn IntlListFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const method = isMethodCall(args);
    const loc_idx: usize = if (method) 1 else 0;
    const opts_idx: usize = if (method) 2 else 1;
    var locale: []const u8 = "en-US";
    if (loc_idx < args.len and args[loc_idx] != .void) {
        locale = resolveLocale(env, args[loc_idx]) orelse return failWith(env, "RangeError", "Invalid language tag");
    }
    const obj = localeObject(env, "ListFormat", locale) orelse return .{ .value = .{ .void = {} } };
    var type_opt: []const u8 = "conjunction";
    var style: []const u8 = "long";
    if (opts_idx < args.len and args[opts_idx] != .void) {
        type_opt = enumOpt(args[opts_idx], "type", &.{ "conjunction", "disjunction", "unit" }, "conjunction") orelse return failWith(env, "RangeError", "Invalid type option");
        style = enumOpt(args[opts_idx], "style", &.{ "long", "short", "narrow" }, "long") orelse return failWith(env, "RangeError", "Invalid style option");
    }
    putOwnedString(env, obj, "type", type_opt);
    putOwnedString(env, obj, "style", style);
    return .{ .value = .{ .js_object = obj } };
}

/// Collect string items from a JS array (or a string's code points).
/// The strings themselves are not copied; callers keep the env alive
/// for the duration of the call.
fn listItems(env: *Types.Environment, value: Types.Value, out: *std.ArrayList([]const u8)) bool {
    switch (value) {
        .array => |arr| {
            for (arr.elements.items) |el| {
                const s = switch (el) {
                    .string => |str| str,
                    .integer => |i| std.fmt.allocPrint(env.allocator, "{d}", .{i}) catch return false,
                    .float => |f| blk: {
                        if (std.math.isNan(f)) break :blk "NaN";
                        if (std.math.isInf(f)) break :blk if (f > 0) "+Infinity" else "-Infinity";
                        break :blk std.fmt.allocPrint(env.allocator, "{d}", .{f}) catch return false;
                    },
                    .boolean => |b| if (b) "true" else "false",
                    .null => "null",
                    .void => "undefined",
                    else => return false,
                };
                out.append(env.allocator, s) catch return false;
            }
            return true;
        },
        .string => |str| {
            var it = std.unicode.Utf8View.init(str) catch return false;
            var iter = it.iterator();
            while (iter.nextCodepointSlice()) |slice| {
                out.append(env.allocator, slice) catch return false;
            }
            return true;
        },
        else => return false,
    }
}

fn listTypeCode(type_opt: []const u8) i32 {
    if (std.mem.eql(u8, type_opt, "disjunction")) return 1;
    if (std.mem.eql(u8, type_opt, "unit")) return 2;
    return 0;
}

fn listWidthCode(style: []const u8) i32 {
    if (std.mem.eql(u8, style, "short")) return 1;
    if (std.mem.eql(u8, style, "narrow")) return 2;
    return 0;
}

fn fallbackListJoin(allocator: std.mem.Allocator, items: []const []const u8, type_opt: []const u8) ![]u8 {
    if (items.len == 0) return allocator.dupe(u8, "");
    if (items.len == 1) return allocator.dupe(u8, items[0]);
    const is_unit = std.mem.eql(u8, type_opt, "unit");
    const last_word: []const u8 = if (std.mem.eql(u8, type_opt, "disjunction")) "or" else "and";
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    for (items, 0..) |item, i| {
        if (i > 0) {
            if (i == items.len - 1 and !is_unit) {
                if (items.len > 2) try w.writeAll(", ");
                try w.writeAll(last_word);
                try w.writeAll(" ");
            } else {
                try w.writeAll(", ");
            }
        }
        try w.writeAll(item);
    }
    return allocator.dupe(u8, w.buffered());
}

pub fn ListFormatFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return failWith(env, "TypeError", "ListFormat format requires an instance and a list");
    const this = args[0].js_object;
    if (!std.mem.eql(u8, propString(this, "@@type") orelse "", "ListFormat")) return failWith(env, "TypeError", "ListFormat format called on incompatible receiver");
    var items = std.ArrayList([]const u8).empty;
    defer items.deinit(env.allocator);
    if (!listItems(env, args[1], &items)) return failWith(env, "TypeError", "List must be an array of strings");
    const locale = propString(this, "locale") orelse "en-US";
    const type_opt = propString(this, "type") orelse "conjunction";
    const style = propString(this, "style") orelse "long";
    const formatted = icu.formatListOnce(env.allocator, locale, listTypeCode(type_opt), listWidthCode(style), items.items) catch
        fallbackListJoin(env.allocator, items.items, type_opt) catch
        return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, formatted) catch {};
    return .{ .value = .{ .string = formatted } };
}

pub fn ListFormatResolvedOptions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const this = args[0].js_object;
    obj.properties.put("locale", .{ .string = propString(this, "locale") orelse "en-US" }) catch {};
    obj.properties.put("type", .{ .string = propString(this, "type") orelse "conjunction" }) catch {};
    obj.properties.put("style", .{ .string = propString(this, "style") orelse "long" }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

/// Map a UTF-16 code-unit index in `text` (UTF-8) to a UTF-8 byte offset.
fn utf16ToUtf8Offset(text: []const u8, utf16_index: usize) usize {
    var units: usize = 0;
    var i: usize = 0;
    while (i < text.len and units < utf16_index) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        units += if (len == 4) 2 else 1;
        i += len;
    }
    return i;
}

fn makePart(env: *Types.Environment, arr: *Types.ArrayObject, type_name: []const u8, value: []const u8) void {
    const part = Types.ObjectValue.init(env.allocator) catch return;
    env.objects.append(env.allocator, part) catch {
        part.deinit();
        return;
    };
    const owned = env.allocator.dupe(u8, value) catch return;
    env.owned_strings.append(env.allocator, owned) catch {};
    part.properties.put("type", .{ .string = type_name }) catch {};
    part.properties.put("value", .{ .string = owned }) catch {};
    arr.elements.append(env.allocator, .{ .js_object = part }) catch {};
}

pub fn ListFormatFormatToParts(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return failWith(env, "TypeError", "ListFormat formatToParts requires an instance and a list");
    const this = args[0].js_object;
    if (!std.mem.eql(u8, propString(this, "@@type") orelse "", "ListFormat")) return failWith(env, "TypeError", "ListFormat formatToParts called on incompatible receiver");
    var items = std.ArrayList([]const u8).empty;
    defer items.deinit(env.allocator);
    if (!listItems(env, args[1], &items)) return failWith(env, "TypeError", "List must be an array of strings");
    const locale = propString(this, "locale") orelse "en-US";
    const type_opt = propString(this, "type") orelse "conjunction";
    const style = propString(this, "style") orelse "long";

    const arr = Types.ArrayObject.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.arrays.append(env.allocator, arr) catch {
        arr.deinit();
        return .{ .value = .{ .void = {} } };
    };

    if (icu.formatListParts(env.allocator, locale, listTypeCode(type_opt), listWidthCode(style), items.items)) |result| {
        var res = result;
        defer res.deinit(env.allocator);
        // ICU LIST_SPAN spans cover only the elements; literals are the
        // gaps before, between, and after them.
        var pos: usize = 0;
        for (0..res.types.len) |i| {
            const start = utf16ToUtf8Offset(res.text, @intCast(@max(res.starts[i], 0)));
            const end = utf16ToUtf8Offset(res.text, @intCast(@max(res.ends[i], 0)));
            if (start > pos) makePart(env, arr, "literal", res.text[pos..start]);
            makePart(env, arr, "element", res.text[start..end]);
            pos = end;
        }
        if (pos < res.text.len) makePart(env, arr, "literal", res.text[pos..]);
        return .{ .value = .{ .array = arr } };
    } else |_| {
        // Fallback: locate each item sequentially in the joined string.
        const formatted = fallbackListJoin(env.allocator, items.items, type_opt) catch return .{ .value = .{ .void = {} } };
        defer env.allocator.free(formatted);
        var pos: usize = 0;
        for (items.items) |item| {
            const found = std.mem.indexOf(u8, formatted[pos..], item) orelse break;
            if (found > 0) makePart(env, arr, "literal", formatted[pos .. pos + found]);
            makePart(env, arr, "element", item);
            pos += found + item.len;
        }
        if (pos < formatted.len) makePart(env, arr, "literal", formatted[pos..]);
        return .{ .value = .{ .array = arr } };
    }
}

// --- DisplayNames ---

pub fn IntlDisplayNames(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const method = isMethodCall(args);
    const loc_idx: usize = if (method) 1 else 0;
    const opts_idx: usize = if (method) 2 else 1;
    var locale: []const u8 = "en-US";
    if (loc_idx < args.len and args[loc_idx] != .void) {
        locale = resolveLocale(env, args[loc_idx]) orelse return failWith(env, "RangeError", "Invalid language tag");
    }
    const obj = localeObject(env, "DisplayNames", locale) orelse return .{ .value = .{ .void = {} } };
    if (opts_idx >= args.len or args[opts_idx] == .void) {
        return failWith(env, "TypeError", "DisplayNames requires an options object with a type");
    }
    const type_opt = optionsString(args[opts_idx], "type") orelse return failWith(env, "TypeError", "DisplayNames requires a type option");
    if (!std.mem.eql(u8, type_opt, "language") and !std.mem.eql(u8, type_opt, "region") and
        !std.mem.eql(u8, type_opt, "script") and !std.mem.eql(u8, type_opt, "currency"))
    {
        return failWith(env, "RangeError", "Invalid type option");
    }
    const style = enumOpt(args[opts_idx], "style", &.{ "long", "short", "narrow" }, "long") orelse return failWith(env, "RangeError", "Invalid style option");
    const fallback = enumOpt(args[opts_idx], "fallback", &.{ "code", "none" }, "code") orelse return failWith(env, "RangeError", "Invalid fallback option");
    putOwnedString(env, obj, "type", type_opt);
    putOwnedString(env, obj, "style", style);
    putOwnedString(env, obj, "fallback", fallback);
    return .{ .value = .{ .js_object = obj } };
}

fn allAlpha(s: []const u8) bool {
    for (s) |c| {
        if (!std.ascii.isAlphabetic(c)) return false;
    }
    return s.len > 0;
}

fn allDigits(s: []const u8) bool {
    for (s) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return s.len > 0;
}

pub fn DisplayNamesOf(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 2 or args[0] != .js_object) return failWith(env, "TypeError", "DisplayNames.of requires an instance and a code");
    const this = args[0].js_object;
    if (!std.mem.eql(u8, propString(this, "@@type") orelse "", "DisplayNames")) return failWith(env, "TypeError", "DisplayNames.of called on incompatible receiver");
    const type_opt = propString(this, "type") orelse "region";
    const locale = propString(this, "locale") orelse "en-US";
    const fallback = propString(this, "fallback") orelse "code";
    const style = propString(this, "style") orelse "long";
    const code: []const u8 = switch (args[1]) {
        .string => |s| s,
        .integer => |i| std.fmt.allocPrint(env.allocator, "{d}", .{i}) catch return .{ .value = .{ .void = {} } },
        else => return failWith(env, "TypeError", "Code must be a string"),
    };

    var kind: i32 = 0;
    var icu_code_buf: [64]u8 = undefined;
    var icu_code: []const u8 = code;
    if (std.mem.eql(u8, type_opt, "region")) {
        if (!(code.len == 2 and allAlpha(code)) and !(code.len == 3 and allDigits(code))) {
            return failWith(env, "RangeError", "Invalid region code");
        }
        kind = 0;
        for (code, 0..) |c, i| icu_code_buf[i] = std.ascii.toUpper(c);
        icu_code = icu_code_buf[0..code.len];
    } else if (std.mem.eql(u8, type_opt, "currency")) {
        if (!(code.len == 3 and allAlpha(code))) return failWith(env, "RangeError", "Invalid currency code");
        kind = 3;
        for (code, 0..) |c, i| icu_code_buf[i] = std.ascii.toUpper(c);
        icu_code = icu_code_buf[0..code.len];
    } else if (std.mem.eql(u8, type_opt, "script")) {
        if (!(code.len == 4 and allAlpha(code))) return failWith(env, "RangeError", "Invalid script code");
        kind = 2;
        for (code, 0..) |c, i| icu_code_buf[i] = if (i == 0) std.ascii.toUpper(c) else std.ascii.toLower(c);
        icu_code = icu_code_buf[0..code.len];
    } else {
        // language: compound codes ("zh-Hans") need the full-name lookup.
        const dash = std.mem.indexOfScalar(u8, code, '-');
        const lang = if (dash) |d| code[0..d] else code;
        if (!(lang.len >= 2 and lang.len <= 3 and allAlpha(lang))) return failWith(env, "RangeError", "Invalid language code");
        if (dash != null) {
            kind = 4;
            var n: usize = 0;
            for (code) |c| {
                if (n >= icu_code_buf.len) break;
                icu_code_buf[n] = if (c == '-') '_' else c;
                n += 1;
            }
            icu_code = icu_code_buf[0..n];
        } else {
            kind = 1;
            for (code, 0..) |c, i| icu_code_buf[i] = std.ascii.toLower(c);
            icu_code = icu_code_buf[0..code.len];
        }
    }

    // Short region names are the ISO codes themselves in Node/ICU en data.
    if (kind == 0 and std.mem.eql(u8, style, "short")) {
        const owned = env.allocator.dupe(u8, icu_code) catch return .{ .value = .{ .void = {} } };
        env.owned_strings.append(env.allocator, owned) catch {};
        return .{ .value = .{ .string = owned } };
    }

    const name = icu.displayName(env.allocator, icu_code, locale, kind) catch null;
    if (name) |n| {
        defer env.allocator.free(n);
        if (n.len > 0 and !std.ascii.eqlIgnoreCase(n, code)) {
            // ICU's C display-name API renders compound language codes as
            // "Chinese (Simplified)"; ECMA-402 (en) wants "Simplified Chinese".
            var display_n: []const u8 = n;
            // Likewise the C API gives "Simplified Han" where ECMA-402
            // (en) uses the alias "Simplified".
            if (kind == 2 and std.mem.startsWith(u8, locale, "en") and std.mem.endsWith(u8, n, " Han")) {
                display_n = n[0 .. n.len - 4];
            }
            var rearranged: ?[]u8 = null;
            if (kind == 4 and std.mem.startsWith(u8, locale, "en")) {
                if (std.mem.indexOf(u8, n, " (")) |open| {
                    if (std.mem.endsWith(u8, n, ")")) {
                        const lang_name = n[0..open];
                        const script_name = n[open + 2 .. n.len - 1];
                        rearranged = std.fmt.allocPrint(env.allocator, "{s} {s}", .{ script_name, lang_name }) catch null;
                        if (rearranged) |r| display_n = r;
                    }
                }
            }
            defer if (rearranged) |r| env.allocator.free(r);
            const owned = env.allocator.dupe(u8, display_n) catch return .{ .value = .{ .void = {} } };
            env.owned_strings.append(env.allocator, owned) catch {};
            return .{ .value = .{ .string = owned } };
        }
    }
    // ECMA-402: with fallback "none" an unrecognized code yields undefined.
    if (std.mem.eql(u8, fallback, "none")) return .{ .value = .{ .void = {} } };
    const owned_code = env.allocator.dupe(u8, code) catch return .{ .value = .{ .void = {} } };
    env.owned_strings.append(env.allocator, owned_code) catch {};
    return .{ .value = .{ .string = owned_code } };
}

pub fn DisplayNamesResolvedOptions(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return .{ .value = .{ .void = {} } };
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    const this = args[0].js_object;
    obj.properties.put("locale", .{ .string = propString(this, "locale") orelse "en-US" }) catch {};
    obj.properties.put("style", .{ .string = propString(this, "style") orelse "long" }) catch {};
    obj.properties.put("type", .{ .string = propString(this, "type") orelse "region" }) catch {};
    obj.properties.put("fallback", .{ .string = propString(this, "fallback") orelse "code" }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

// --- Locale ---

const LocaleParts = struct {
    language: []const u8,
    script: ?[]const u8 = null,
    region: ?[]const u8 = null,
    hour_cycle: ?[]const u8 = null,
    rest: []const u8 = "",
};

fn parseLocaleParts(tag: []const u8) LocaleParts {
    var base = tag;
    var hour_cycle: ?[]const u8 = null;
    // Split off the -u- extension for hourCycle; keep variants in rest.
    if (std.mem.indexOf(u8, base, "-u-")) |u_pos| {
        const ext = base[u_pos + 3 ..];
        var it = std.mem.splitScalar(u8, ext, '-');
        var prev: []const u8 = "";
        while (it.next()) |sub| {
            if (std.mem.eql(u8, prev, "hc")) {
                hour_cycle = sub;
                break;
            }
            if (sub.len == 1) break;
            prev = sub;
        }
        base = base[0..u_pos];
    }
    var it = std.mem.splitScalar(u8, base, '-');
    const language = it.next() orelse return .{ .language = "" };
    var parts = LocaleParts{ .language = language, .hour_cycle = hour_cycle };
    var rest_start: usize = base.len;
    while (it.next()) |sub| {
        if (sub.len == 1) break;
        if (parts.script == null and parts.region == null and sub.len == 4 and allAlpha(sub)) {
            parts.script = sub;
            continue;
        }
        if (parts.region == null and ((sub.len == 2 and allAlpha(sub)) or (sub.len == 3 and allDigits(sub)))) {
            parts.region = sub;
            continue;
        }
        // Variant or other subtag: everything from here stays in baseName.
        rest_start = @intCast(@intFromPtr(sub.ptr) - @intFromPtr(base.ptr));
        break;
    }
    if (rest_start < base.len) parts.rest = base[rest_start..];
    return parts;
}

fn titleScript(allocator: std.mem.Allocator, s: []const u8) []const u8 {
    const out = allocator.dupe(u8, s) catch return s;
    for (out, 0..) |*c, i| c.* = if (i == 0) std.ascii.toUpper(c.*) else std.ascii.toLower(c.*);
    return out;
}

fn buildLocaleObject(env: *Types.Environment, base_name: []const u8, language: []const u8, script: ?[]const u8, region: ?[]const u8, hour_cycle: ?[]const u8) ?*Types.ObjectValue {
    const obj = Types.ObjectValue.init(env.allocator) catch return null;
    obj.prototype = env.getBuiltinPrototype("Locale");
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return null;
    };
    obj.properties.put("@@type", .{ .string = "Locale" }) catch {};
    obj.properties.put("@@toStringTag", .{ .string = "Intl.Locale" }) catch {};
    putOwnedString(env, obj, "baseName", base_name);
    putOwnedString(env, obj, "language", language);
    if (script) |s| putOwnedString(env, obj, "script", s);
    if (region) |r| putOwnedString(env, obj, "region", r);
    if (hour_cycle) |h| putOwnedString(env, obj, "hourCycle", h);
    return obj;
}

fn joinLocaleParts(allocator: std.mem.Allocator, language: []const u8, script: ?[]const u8, region: ?[]const u8, rest: []const u8) ![]u8 {
    if (script == null and region == null and rest.len == 0) return allocator.dupe(u8, language);
    var buf: [128]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try w.writeAll(language);
    if (script) |s| {
        try w.writeAll("-");
        try w.writeAll(s);
    }
    if (region) |r| {
        try w.writeAll("-");
        try w.writeAll(r);
    }
    if (rest.len > 0) {
        try w.writeAll("-");
        try w.writeAll(rest);
    }
    return allocator.dupe(u8, w.buffered());
}

pub fn IntlLocale(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const method = isMethodCall(args);
    const tag_idx: usize = if (method) 1 else 0;
    const opts_idx: usize = if (method) 2 else 1;
    if (tag_idx >= args.len or args[tag_idx] == .void) {
        return failWith(env, "TypeError", "Intl.Locale requires a language tag");
    }
    const resolved = resolveLocale(env, args[tag_idx]) orelse return failWith(env, "RangeError", "Invalid language tag");
    const parsed = parseLocaleParts(resolved);
    const language = blk: {
        const owned = env.allocator.dupe(u8, parsed.language) catch break :blk parsed.language;
        env.owned_strings.append(env.allocator, owned) catch {};
        break :blk @as([]const u8, owned);
    };
    var parts = parsed;
    var script_owned: ?[]const u8 = if (parsed.script) |s| titleScript(env.allocator, s) else null;
    if (script_owned) |s| env.owned_strings.append(env.allocator, @constCast(s)) catch {};
    var region_owned: ?[]const u8 = if (parsed.region) |r| blk: {
        const owned = env.allocator.dupe(u8, r) catch break :blk r;
        env.owned_strings.append(env.allocator, owned) catch {};
        break :blk @as([]const u8, owned);
    } else null;
    var hour_cycle = parsed.hour_cycle;
    var overridden = false;

    if (opts_idx < args.len and args[opts_idx] != .void) {
        const opts = args[opts_idx];
        if (optionsString(opts, "language")) |lang| {
            if (!(lang.len >= 2 and lang.len <= 3 and allAlpha(lang))) return failWith(env, "RangeError", "Invalid language option");
            const owned = env.allocator.dupe(u8, lang) catch return .{ .value = .{ .void = {} } };
            env.owned_strings.append(env.allocator, owned) catch {};
            _ = language;
            parts.language = owned;
            overridden = true;
        }
        if (optionsString(opts, "script")) |scr| {
            if (!(scr.len == 4 and allAlpha(scr))) return failWith(env, "RangeError", "Invalid script option");
            script_owned = titleScript(env.allocator, scr);
            if (script_owned) |s| env.owned_strings.append(env.allocator, @constCast(s)) catch {};
            overridden = true;
        }
        if (optionsString(opts, "region")) |reg| {
            if (!((reg.len == 2 and allAlpha(reg)) or (reg.len == 3 and allDigits(reg)))) return failWith(env, "RangeError", "Invalid region option");
            const owned = env.allocator.dupe(u8, reg) catch return .{ .value = .{ .void = {} } };
            env.owned_strings.append(env.allocator, owned) catch {};
            region_owned = owned;
            overridden = true;
        }
        if (optionsString(opts, "hourCycle")) |hc| {
            if (!std.mem.eql(u8, hc, "h11") and !std.mem.eql(u8, hc, "h12") and !std.mem.eql(u8, hc, "h23") and !std.mem.eql(u8, hc, "h24")) {
                return failWith(env, "RangeError", "Invalid hourCycle option");
            }
            const owned = env.allocator.dupe(u8, hc) catch return .{ .value = .{ .void = {} } };
            env.owned_strings.append(env.allocator, owned) catch {};
            hour_cycle = owned;
        }
    }

    const effective_language = parts.language;
    const effective_script = script_owned orelse parsed.script;
    const effective_region = region_owned orelse parsed.region;
    var join_owned: ?[]u8 = null;
    const base_name: []const u8 = if (!overridden) blk: {
        // Canonical base (extension stripped) from the resolved tag.
        const owned = env.allocator.dupe(u8, resolved[0 .. resolved.len - (if (std.mem.indexOf(u8, resolved, "-u-")) |u_pos| resolved.len - u_pos else 0)]) catch break :blk resolved;
        env.owned_strings.append(env.allocator, owned) catch {};
        break :blk @as([]const u8, owned);
    } else blk: {
        join_owned = joinLocaleParts(env.allocator, effective_language, effective_script, effective_region, parsed.rest) catch null;
        break :blk join_owned orelse resolved;
    };
    defer if (join_owned) |j| env.allocator.free(j);

    const obj = buildLocaleObject(env, base_name, effective_language, effective_script, effective_region, hour_cycle) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

fn isLocaleInstance(obj: *Types.ObjectValue) bool {
    const tag = propString(obj, "@@type") orelse return false;
    return std.mem.eql(u8, tag, "Locale");
}

pub fn LocaleToString(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object) return failWith(env, "TypeError", "Intl.Locale.prototype.toString called on incompatible receiver");
    if (!isLocaleInstance(args[0].js_object)) return failWith(env, "TypeError", "Intl.Locale.prototype.toString called on incompatible receiver");
    return .{ .value = .{ .string = propString(args[0].js_object, "baseName") orelse "" } };
}

fn localeObjectFromTag(env: *Types.Environment, tag: []const u8) Types.BuiltinResult {
    const canon = resolveLocale(env, .{ .string = tag }) orelse return .{ .value = .{ .void = {} } };
    const parsed = parseLocaleParts(canon);
    const base_end = if (std.mem.indexOf(u8, canon, "-u-")) |u_pos| u_pos else canon.len;
    const script_owned: ?[]const u8 = if (parsed.script) |s| titleScript(env.allocator, s) else null;
    if (script_owned) |s| env.owned_strings.append(env.allocator, @constCast(s)) catch {};
    const obj = buildLocaleObject(env, canon[0..base_end], parsed.language, script_owned orelse parsed.script, parsed.region, parsed.hour_cycle) orelse return .{ .value = .{ .void = {} } };
    return .{ .value = .{ .js_object = obj } };
}

pub fn LocaleMaximize(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object or !isLocaleInstance(args[0].js_object)) return failWith(env, "TypeError", "Locale.prototype.maximize requires an instance");
    const base = propString(args[0].js_object, "baseName") orelse return .{ .value = .{ .void = {} } };
    const maximized = icu.maximizeLocale(env.allocator, base) catch return .{ .value = .{ .void = {} } };
    defer env.allocator.free(maximized);
    return localeObjectFromTag(env, maximized);
}

pub fn LocaleMinimize(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len == 0 or args[0] != .js_object or !isLocaleInstance(args[0].js_object)) return failWith(env, "TypeError", "Locale.prototype.minimize requires an instance");
    const base = propString(args[0].js_object, "baseName") orelse return .{ .value = .{ .void = {} } };
    const parsed = parseLocaleParts(base);
    // Drop script/region when they equal the likely-subtag defaults.
    const lang_max = icu.maximizeLocale(env.allocator, parsed.language) catch return localeObjectFromTag(env, base);
    defer env.allocator.free(lang_max);
    const lang_parsed = parseLocaleParts(lang_max);
    var script: ?[]const u8 = parsed.script;
    if (script) |s| {
        if (lang_parsed.script) |def| {
            if (std.ascii.eqlIgnoreCase(s, def)) script = null;
        }
    }
    var region: ?[]const u8 = parsed.region;
    if (region) |r| {
        const probe_tag = joinLocaleParts(env.allocator, parsed.language, script, null, "") catch base;
        defer if (probe_tag.ptr != base.ptr) env.allocator.free(probe_tag);
        const probe_max = icu.maximizeLocale(env.allocator, probe_tag) catch null;
        if (probe_max) |pm| {
            defer env.allocator.free(pm);
            const pm_parsed = parseLocaleParts(pm);
            if (pm_parsed.region) |def_region| {
                if (std.ascii.eqlIgnoreCase(r, def_region)) region = null;
            }
        }
    }
    const minimized = joinLocaleParts(env.allocator, parsed.language, script, region, parsed.rest) catch return localeObjectFromTag(env, base);
    defer env.allocator.free(minimized);
    return localeObjectFromTag(env, minimized);
}

// --- Intl.getCanonicalLocales / supportedValuesOf ---

pub fn IntlGetCanonicalLocales(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const loc_idx: usize = if (isMethodCall(args)) 1 else 0;
    if (loc_idx >= args.len or args[loc_idx] == .void) return stringArray(env, &.{});
    var result = std.ArrayList([]const u8).empty;
    defer result.deinit(env.allocator);
    const value = args[loc_idx];
    switch (value) {
        .string => result.append(env.allocator, value.string) catch {},
        .array => |arr| {
            for (arr.elements.items) |el| {
                if (el != .string) return failWith(env, "TypeError", "Locales must be strings");
                result.append(env.allocator, el.string) catch {};
            }
        },
        else => return failWith(env, "TypeError", "Locales must be a string or array of strings"),
    }
    var deduped = std.ArrayList([]const u8).empty;
    defer deduped.deinit(env.allocator);
    for (result.items) |raw| {
        if (!isValidLangTag(raw)) return failWith(env, "RangeError", "Invalid language tag");
        const canon = resolveLocale(env, .{ .string = raw }) orelse return failWith(env, "RangeError", "Invalid language tag");
        var seen = false;
        for (deduped.items) |prev| {
            if (std.mem.eql(u8, prev, canon)) seen = true;
        }
        if (!seen) deduped.append(env.allocator, canon) catch {};
    }
    return stringArray(env, deduped.items);
}

pub fn IntlSupportedValuesOf(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const key_idx: usize = if (isMethodCall(args)) 1 else 0;
    if (key_idx >= args.len or args[key_idx] != .string) return failWith(env, "TypeError", "supportedValuesOf requires a string key");
    const key = args[key_idx].string;
    const values: []const []const u8 = blk: {
        if (std.mem.eql(u8, key, "calendar")) break :blk &supported.CALENDAR_VALUES;
        if (std.mem.eql(u8, key, "collation")) break :blk &supported.COLLATION_VALUES;
        if (std.mem.eql(u8, key, "currency")) break :blk &supported.CURRENCY_VALUES;
        if (std.mem.eql(u8, key, "numberingSystem")) break :blk &supported.NUMBERING_SYSTEM_VALUES;
        if (std.mem.eql(u8, key, "timeZone")) break :blk &supported.TIME_ZONE_VALUES;
        if (std.mem.eql(u8, key, "unit")) break :blk &supported.UNIT_VALUES;
        return failWith(env, "RangeError", "Invalid key");
    };
    return stringArray(env, values);
}

pub const PLURALRULES_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "select", .func = PluralRulesSelect },
    .{ .name = "resolvedOptions", .func = PluralRulesResolvedOptions },
};

pub const PLURALRULES_OBJECT = Types.BuiltinObjectImpl{
    .name = "PluralRules",
    .methods = &PLURALRULES_METHODS,
    .properties = &.{},
};

pub const SEGMENTER_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "segment", .func = SegmenterSegment },
    .{ .name = "resolvedOptions", .func = SegmenterResolvedOptions },
};

pub const SEGMENTER_OBJECT = Types.BuiltinObjectImpl{
    .name = "Segmenter",
    .methods = &SEGMENTER_METHODS,
    .properties = &.{},
};

pub const RELATIVETIMEFORMAT_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "format", .func = RelativeTimeFormatFormat },
    .{ .name = "resolvedOptions", .func = RelativeTimeFormatResolvedOptions },
};

pub const RELATIVETIMEFORMAT_OBJECT = Types.BuiltinObjectImpl{
    .name = "RelativeTimeFormat",
    .methods = &RELATIVETIMEFORMAT_METHODS,
    .properties = &.{},
};

pub const LISTFORMAT_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "format", .func = ListFormatFormat },
    .{ .name = "formatToParts", .func = ListFormatFormatToParts },
    .{ .name = "resolvedOptions", .func = ListFormatResolvedOptions },
};

pub const LISTFORMAT_OBJECT = Types.BuiltinObjectImpl{
    .name = "ListFormat",
    .methods = &LISTFORMAT_METHODS,
    .properties = &.{},
};

pub const DISPLAYNAMES_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "of", .func = DisplayNamesOf },
    .{ .name = "resolvedOptions", .func = DisplayNamesResolvedOptions },
};

pub const DISPLAYNAMES_OBJECT = Types.BuiltinObjectImpl{
    .name = "DisplayNames",
    .methods = &DISPLAYNAMES_METHODS,
    .properties = &.{},
};

pub const LOCALE_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "toString", .func = LocaleToString },
    .{ .name = "maximize", .func = LocaleMaximize },
    .{ .name = "minimize", .func = LocaleMinimize },
};

pub const LOCALE_OBJECT = Types.BuiltinObjectImpl{
    .name = "Locale",
    .methods = &LOCALE_METHODS,
    .properties = &.{},
};

// === Builtin object registrations ===

pub const INTL_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "NumberFormat", .func = IntlNumberFormat },
    .{ .name = "DateTimeFormat", .func = IntlDateTimeFormat },
    .{ .name = "Collator", .func = IntlCollator },
    .{ .name = "PluralRules", .func = IntlPluralRules },
    .{ .name = "Segmenter", .func = IntlSegmenter },
    .{ .name = "RelativeTimeFormat", .func = IntlRelativeTimeFormat },
    .{ .name = "ListFormat", .func = IntlListFormat },
    .{ .name = "DisplayNames", .func = IntlDisplayNames },
    .{ .name = "Locale", .func = IntlLocale },
    .{ .name = "getCanonicalLocales", .func = IntlGetCanonicalLocales },
    .{ .name = "supportedValuesOf", .func = IntlSupportedValuesOf },
};

pub const INTL_OBJECT = Types.BuiltinObjectImpl{
    .name = "Intl",
    .methods = &INTL_METHODS,
    .properties = &.{},
};

pub const NUMBERFORMAT_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "format", .func = NumberFormatFormat },
    .{ .name = "formatToParts", .func = NumberFormatFormatToParts },
    .{ .name = "resolvedOptions", .func = NumberFormatResolvedOptions },
};

pub const NUMBERFORMAT_OBJECT = Types.BuiltinObjectImpl{
    .name = "NumberFormat",
    .methods = &NUMBERFORMAT_METHODS,
    .properties = &.{},
};

pub const DATETIMEFORMAT_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "format", .func = DateTimeFormatFormat },
    .{ .name = "formatToParts", .func = DateTimeFormatFormatToParts },
    .{ .name = "resolvedOptions", .func = DateTimeFormatResolvedOptions },
};

pub const DATETIMEFORMAT_OBJECT = Types.BuiltinObjectImpl{
    .name = "DateTimeFormat",
    .methods = &DATETIMEFORMAT_METHODS,
    .properties = &.{},
};

/// `Intl.prototype.Collator(locale, options)` — called as method on Intl object, or via `new`.
/// Returns a `Collator` js_object tagged with `@@type="Collator"`.
/// Options: `sensitivity` ("base" | "accent" | "case" | "variant").
pub fn IntlCollator(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const locale = if (isMethodCall(args)) localeFrom(args, 1) else localeFrom(args, 0);
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    obj.prototype = env.getBuiltinPrototype("Collator");
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    obj.properties.put("@@type", .{ .string = "Collator" }) catch {};

    const locale_owned = env.allocator.dupe(u8, locale) catch "en-US";
    env.owned_strings.append(env.allocator, locale_owned) catch {};
    obj.properties.put("locale", .{ .string = locale_owned }) catch {};

    // Parse options object if present
    var sensitivity: []const u8 = "variant";
    const opts_idx: usize = if (isMethodCall(args)) @as(usize, 2) else @as(usize, 1);
    if (opts_idx < args.len and args[opts_idx] == .js_object) {
        if (args[opts_idx].js_object.properties.get("sensitivity")) |sv| {
            if (sv == .string) sensitivity = sv.string;
        }
    }
    const sens_owned = env.allocator.dupe(u8, sensitivity) catch "variant";
    env.owned_strings.append(env.allocator, sens_owned) catch {};
    obj.properties.put("sensitivity", .{ .string = sens_owned }) catch {};

    return .{ .value = .{ .js_object = obj } };
}

/// `Collator.prototype.compare(a, b)` — compares two strings according to locale and sensitivity.
/// Returns -1 if a < b, 0 if equal, 1 if a > b.
pub fn CollatorCompare(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    if (args.len < 1) return .{ .value = .{ .void = {} } };
    if (args[0] != .js_object) return .{ .value = .{ .void = {} } };

    const a = if (args.len >= 2) switch (args[1]) {
        .string => |s| s,
        else => return .{ .value = .{ .integer = 0 } },
    } else "";
    const b = if (args.len >= 3) switch (args[2]) {
        .string => |s| s,
        else => return .{ .value = .{ .integer = 0 } },
    } else "";

    const sensitivity = args[0].js_object.properties.get("sensitivity");
    const sens = if (sensitivity) |s| (if (s == .string) s.string else "variant") else "variant";

    var cmp: i64 = 0;
    if (std.mem.eql(u8, sens, "base")) {
        // Base comparison: case-insensitive
        const a_lower = std.ascii.allocLowerString(env.allocator, a) catch return .{ .value = .{ .void = {} } };
        defer env.allocator.free(a_lower);
        const b_lower = std.ascii.allocLowerString(env.allocator, b) catch return .{ .value = .{ .void = {} } };
        defer env.allocator.free(b_lower);
        cmp = switch (std.mem.order(u8, a_lower, b_lower)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    } else {
        // Default "variant" (and "case"/"accent") — exact byte comparison
        cmp = switch (std.mem.order(u8, a, b)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    }

    return .{ .value = .{ .integer = cmp } };
}

pub const COLLATOR_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "compare", .func = CollatorCompare },
};

pub const COLLATOR_OBJECT = Types.BuiltinObjectImpl{
    .name = "Collator",
    .methods = &COLLATOR_METHODS,
    .properties = &.{},
};
