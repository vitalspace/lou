const std = @import("std");
const Types = @import("../../types/types.zig");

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

/// `Intl.prototype.NumberFormat(locale)` — called as method on Intl object, or via `new`.
/// Returns a `NumberFormat` js_object tagged with `@@type="NumberFormat"`.
pub fn IntlNumberFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const locale = if (isMethodCall(args)) localeFrom(args, 1) else localeFrom(args, 0);
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    obj.prototype = env.getBuiltinPrototype("NumberFormat");
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    obj.properties.put("@@type", .{ .string = "NumberFormat" }) catch {};

    const locale_owned = env.allocator.dupe(u8, locale) catch "en-US";
    env.owned_strings.append(env.allocator, locale_owned) catch {};
    obj.properties.put("locale", .{ .string = locale_owned }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

/// `NumberFormat.prototype.format(number)` — formats a number according to locale.
pub fn NumberFormatFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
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

/// `Intl.prototype.DateTimeFormat(locale)` — called as method on Intl object, or via `new`.
/// Returns a `DateTimeFormat` js_object tagged with `@@type="DateTimeFormat"`.
pub fn IntlDateTimeFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
    const locale = if (isMethodCall(args)) localeFrom(args, 1) else localeFrom(args, 0);
    const obj = Types.ObjectValue.init(env.allocator) catch return .{ .value = .{ .void = {} } };
    obj.prototype = env.getBuiltinPrototype("DateTimeFormat");
    env.objects.append(env.allocator, obj) catch {
        obj.deinit();
        return .{ .value = .{ .void = {} } };
    };
    obj.properties.put("@@type", .{ .string = "DateTimeFormat" }) catch {};

    const locale_owned = env.allocator.dupe(u8, locale) catch "en-US";
    env.owned_strings.append(env.allocator, locale_owned) catch {};
    obj.properties.put("locale", .{ .string = locale_owned }) catch {};
    return .{ .value = .{ .js_object = obj } };
}

/// `DateTimeFormat.prototype.format(date)` — formats a Date object.
/// Expects `date` to be a js_object with `@@type="Date"` and `timestamp_ms`.
/// Minimal implementation: outputs `M/D/YYYY` matching Node's default
/// `DateTimeFormat("en-US")` short-date format.
pub fn DateTimeFormatFormat(args: []Types.Value, env: *Types.Environment) Types.BuiltinResult {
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

// === Builtin object registrations ===

pub const INTL_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "NumberFormat", .func = IntlNumberFormat },
    .{ .name = "DateTimeFormat", .func = IntlDateTimeFormat },
    .{ .name = "Collator", .func = IntlCollator },
    .{ .name = "PluralRules", .func = IntlPluralRules },
    .{ .name = "Segmenter", .func = IntlSegmenter },
};

pub const INTL_OBJECT = Types.BuiltinObjectImpl{
    .name = "Intl",
    .methods = &INTL_METHODS,
    .properties = &.{},
};

pub const NUMBERFORMAT_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "format", .func = NumberFormatFormat },
};

pub const NUMBERFORMAT_OBJECT = Types.BuiltinObjectImpl{
    .name = "NumberFormat",
    .methods = &NUMBERFORMAT_METHODS,
    .properties = &.{},
};

pub const DATETIMEFORMAT_METHODS = [_]Types.BuiltinMethod{
    .{ .name = "format", .func = DateTimeFormatFormat },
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
