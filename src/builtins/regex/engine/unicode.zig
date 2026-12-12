const std = @import("std");
const ast = @import("ast.zig");
const Range = ast.Range;
const gc = @import("unicode_gc.zig");
const scripts_data = @import("scripts_data.zig");

/// Supported Unicode property categories.
const Category = enum {
    // General Categories - single letter
    L,
    Lu,
    Ll,
    Lt,
    Lm,
    Lo,
    M,
    Mn,
    Mc,
    Me,
    N,
    Nd,
    Nl,
    No,
    P,
    Pc,
    Pd,
    Ps,
    Pe,
    Pi,
    Pf,
    Po,
    S,
    Sm,
    Sc,
    Sk,
    So,
    Z,
    Zs,
    Zl,
    Zp,
    C,
    Cc,
    Cf,
    Cs,
    Co,
    Cn,

    // Binary properties
    Alphabetic,
    Uppercase,
    Lowercase,
    White_Space,
    ASCII,
    ASCII_Hex_Digit,
    Assigned,
};

/// Map a property name string to a Category.
const PROPERTY_MAP = std.StaticStringMap(Category).initComptime(.{
    // Long names
    .{ "General_Category=Letter", .L },
    .{ "Letter", .L },
    .{ "General_Category=L", .L },
    .{ "General_Category=Uppercase_Letter", .Lu },
    .{ "Uppercase_Letter", .Lu },
    .{ "General_Category=Lu", .Lu },
    .{ "General_Category=Lowercase_Letter", .Ll },
    .{ "Lowercase_Letter", .Ll },
    .{ "General_Category=Ll", .Ll },
    .{ "General_Category=Titlecase_Letter", .Lt },
    .{ "Titlecase_Letter", .Lt },
    .{ "General_Category=Lt", .Lt },
    .{ "General_Category=Modifier_Letter", .Lm },
    .{ "Modifier_Letter", .Lm },
    .{ "General_Category=Lm", .Lm },
    .{ "General_Category=Other_Letter", .Lo },
    .{ "Other_Letter", .Lo },
    .{ "General_Category=Lo", .Lo },
    .{ "General_Category=Mark", .M },
    .{ "Mark", .M },
    .{ "General_Category=M", .M },
    .{ "General_Category=Nonspacing_Mark", .Mn },
    .{ "Nonspacing_Mark", .Mn },
    .{ "General_Category=Mn", .Mn },
    .{ "General_Category=Spacing_Mark", .Mc },
    .{ "Spacing_Mark", .Mc },
    .{ "General_Category=Mc", .Mc },
    .{ "General_Category=Enclosing_Mark", .Me },
    .{ "Enclosing_Mark", .Me },
    .{ "General_Category=Me", .Me },
    .{ "General_Category=Number", .N },
    .{ "Number", .N },
    .{ "General_Category=N", .N },
    .{ "General_Category=Decimal_Number", .Nd },
    .{ "Decimal_Number", .Nd },
    .{ "General_Category=Nd", .Nd },
    .{ "General_Category=Letter_Number", .Nl },
    .{ "Letter_Number", .Nl },
    .{ "General_Category=Nl", .Nl },
    .{ "General_Category=Other_Number", .No },
    .{ "Other_Number", .No },
    .{ "General_Category=No", .No },
    .{ "General_Category=Punctuation", .P },
    .{ "Punctuation", .P },
    .{ "General_Category=P", .P },
    .{ "General_Category=Connector_Punctuation", .Pc },
    .{ "Connector_Punctuation", .Pc },
    .{ "General_Category=Pc", .Pc },
    .{ "General_Category=Dash_Punctuation", .Pd },
    .{ "Dash_Punctuation", .Pd },
    .{ "General_Category=Pd", .Pd },
    .{ "General_Category=Open_Punctuation", .Ps },
    .{ "Open_Punctuation", .Ps },
    .{ "General_Category=Ps", .Ps },
    .{ "General_Category=Close_Punctuation", .Pe },
    .{ "Close_Punctuation", .Pe },
    .{ "General_Category=Pe", .Pe },
    .{ "General_Category=Initial_Punctuation", .Pi },
    .{ "Initial_Punctuation", .Pi },
    .{ "General_Category=Pi", .Pi },
    .{ "General_Category=Final_Punctuation", .Pf },
    .{ "Final_Punctuation", .Pf },
    .{ "General_Category=Pf", .Pf },
    .{ "General_Category=Other_Punctuation", .Po },
    .{ "Other_Punctuation", .Po },
    .{ "General_Category=Po", .Po },
    .{ "General_Category=Symbol", .S },
    .{ "Symbol", .S },
    .{ "General_Category=S", .S },
    .{ "General_Category=Math_Symbol", .Sm },
    .{ "Math_Symbol", .Sm },
    .{ "General_Category=Sm", .Sm },
    .{ "General_Category=Currency_Symbol", .Sc },
    .{ "Currency_Symbol", .Sc },
    .{ "General_Category=Sc", .Sc },
    .{ "General_Category=Modifier_Symbol", .Sk },
    .{ "Modifier_Symbol", .Sk },
    .{ "General_Category=Sk", .Sk },
    .{ "General_Category=Other_Symbol", .So },
    .{ "Other_Symbol", .So },
    .{ "General_Category=So", .So },
    .{ "General_Category=Separator", .Z },
    .{ "Separator", .Z },
    .{ "General_Category=Z", .Z },
    .{ "General_Category=Space_Separator", .Zs },
    .{ "Space_Separator", .Zs },
    .{ "General_Category=Zs", .Zs },
    .{ "General_Category=Line_Separator", .Zl },
    .{ "Line_Separator", .Zl },
    .{ "General_Category=Zl", .Zl },
    .{ "General_Category=Paragraph_Separator", .Zp },
    .{ "Paragraph_Separator", .Zp },
    .{ "General_Category=Zp", .Zp },
    .{ "General_Category=Other", .C },
    .{ "Other", .C },
    .{ "General_Category=C", .C },
    .{ "General_Category=Control", .Cc },
    .{ "Control", .Cc },
    .{ "General_Category=Cc", .Cc },
    .{ "General_Category=Format", .Cf },
    .{ "Format", .Cf },
    .{ "General_Category=Cf", .Cf },
    .{ "General_Category=Surrogate", .Cs },
    .{ "Surrogate", .Cs },
    .{ "General_Category=Cs", .Cs },
    .{ "General_Category=Private_Use", .Co },
    .{ "Private_Use", .Co },
    .{ "General_Category=Co", .Co },
    .{ "General_Category=Unassigned", .Cn },
    .{ "Unassigned", .Cn },
    .{ "General_Category=Cn", .Cn },

    // Bare short-name entries (required for \p{L}, \p{Nd}, etc.)
    .{ "L", .L },
    .{ "Lu", .Lu },
    .{ "Ll", .Ll },
    .{ "Lt", .Lt },
    .{ "Lm", .Lm },
    .{ "Lo", .Lo },
    .{ "M", .M },
    .{ "Mn", .Mn },
    .{ "Mc", .Mc },
    .{ "Me", .Me },
    .{ "N", .N },
    .{ "Nd", .Nd },
    .{ "Nl", .Nl },
    .{ "No", .No },
    .{ "P", .P },
    .{ "Pc", .Pc },
    .{ "Pd", .Pd },
    .{ "Ps", .Ps },
    .{ "Pe", .Pe },
    .{ "Pi", .Pi },
    .{ "Pf", .Pf },
    .{ "Po", .Po },
    .{ "S", .S },
    .{ "Sm", .Sm },
    .{ "Sc", .Sc },
    .{ "Sk", .Sk },
    .{ "So", .So },
    .{ "Z", .Z },
    .{ "Zs", .Zs },
    .{ "Zl", .Zl },
    .{ "Zp", .Zp },
    .{ "C", .C },
    .{ "Cc", .Cc },
    .{ "Cf", .Cf },
    .{ "Cs", .Cs },
    .{ "Co", .Co },
    .{ "Cn", .Cn },

    // Binary property aliases
    .{ "Alphabetic", .Alphabetic },
    .{ "Alpha", .Alphabetic },
    .{ "Uppercase", .Uppercase },
    .{ "Lowercase", .Lowercase },
    .{ "White_Space", .White_Space },
    .{ "space", .White_Space },
    .{ "WSpace", .White_Space },
    .{ "ASCII", .ASCII },
    .{ "ASCII_Hex_Digit", .ASCII_Hex_Digit },
    .{ "AHex", .ASCII_Hex_Digit },
    .{ "Assigned", .Assigned },
});

fn lookupCategory(name: []const u8) ?Category {
    return PROPERTY_MAP.get(name);
}

/// Returns the category name after stripping a "General_Category=" prefix,
/// or just returns the original name.
fn extractPropertyName(name: []const u8) []const u8 {
    if (std.mem.indexOf(u8, name, "=")) |eq_pos| {
        return name[eq_pos + 1 ..];
    }
    return name;
}

/// Resolve a Unicode property name to a list of character ranges.
/// Returns null if the property is unknown. (Negation is expressed
/// with `\P`, never with a leading `^` inside the braces.)
pub fn getRanges(allocator: std.mem.Allocator, raw_name: []const u8) !?[]const Range {
    return resolvePropertyRanges(allocator, raw_name);
}

fn getCategoryRanges(allocator: std.mem.Allocator, cat: Category) ![]const Range {
    return switch (cat) {
        .L => try allocator.dupe(Range, &gc.GC_L),
        .Lu => try allocator.dupe(Range, &gc.GC_Lu),
        .Ll => try allocator.dupe(Range, &gc.GC_Ll),
        .Lt => try allocator.dupe(Range, &gc.GC_Lt),
        .Lm => try allocator.dupe(Range, &gc.GC_Lm),
        .Lo => try allocator.dupe(Range, &gc.GC_Lo),
        .M => try allocator.dupe(Range, &gc.GC_M),
        .Mn => try allocator.dupe(Range, &gc.GC_Mn),
        .Mc => try allocator.dupe(Range, &gc.GC_Mc),
        .Me => try allocator.dupe(Range, &gc.GC_Me),
        .N => try allocator.dupe(Range, &gc.GC_N),
        .Nd => try allocator.dupe(Range, &gc.GC_Nd),
        .Nl => try allocator.dupe(Range, &gc.GC_Nl),
        .No => try allocator.dupe(Range, &gc.GC_No),
        .P => try allocator.dupe(Range, &gc.GC_P),
        .Pc => try allocator.dupe(Range, &gc.GC_Pc),
        .Pd => try allocator.dupe(Range, &gc.GC_Pd),
        .Ps => try allocator.dupe(Range, &gc.GC_Ps),
        .Pe => try allocator.dupe(Range, &gc.GC_Pe),
        .Pi => try allocator.dupe(Range, &gc.GC_Pi),
        .Pf => try allocator.dupe(Range, &gc.GC_Pf),
        .Po => try allocator.dupe(Range, &gc.GC_Po),
        .S => try allocator.dupe(Range, &gc.GC_S),
        .Sm => try allocator.dupe(Range, &gc.GC_Sm),
        .Sc => try allocator.dupe(Range, &gc.GC_Sc),
        .Sk => try allocator.dupe(Range, &gc.GC_Sk),
        .So => try allocator.dupe(Range, &gc.GC_So),
        .Z => try allocator.dupe(Range, &gc.GC_Z),
        .Zs => try allocator.dupe(Range, &gc.GC_Zs),
        .Zl => try allocator.dupe(Range, &gc.GC_Zl),
        .Zp => try allocator.dupe(Range, &gc.GC_Zp),
        .C => try allocator.dupe(Range, &gc.GC_C),
        .Cc => try allocator.dupe(Range, &gc.GC_Cc),
        .Cf => try allocator.dupe(Range, &gc.GC_Cf),
        .Cs => try allocator.dupe(Range, &gc.GC_Cs),
        .Co => try allocator.dupe(Range, &gc.GC_Co),
        .Cn => try allocator.dupe(Range, &gc.GC_Cn),
        .Alphabetic => try allocator.dupe(Range, &gc.BIN_Alphabetic),
        .Uppercase => try allocator.dupe(Range, &gc.BIN_Uppercase),
        .Lowercase => try allocator.dupe(Range, &gc.BIN_Lowercase),
        .White_Space => try allocator.dupe(Range, &.{
            .{ .start = 0x0009, .end = 0x000D },
            .{ .start = 0x0020, .end = 0x0020 },
            .{ .start = 0x0085, .end = 0x0085 },
            .{ .start = 0x00A0, .end = 0x00A0 },
            .{ .start = 0x1680, .end = 0x1680 },
            .{ .start = 0x2000, .end = 0x200A },
            .{ .start = 0x2028, .end = 0x2029 },
            .{ .start = 0x202F, .end = 0x202F },
            .{ .start = 0x205F, .end = 0x205F },
            .{ .start = 0x3000, .end = 0x3000 },
        }),
        .ASCII => try allocator.dupe(Range, &.{.{ .start = 0x0000, .end = 0x007F }}),
        .ASCII_Hex_Digit => try allocator.dupe(Range, &.{
            .{ .start = 0x0030, .end = 0x0039 },
            .{ .start = 0x0041, .end = 0x0046 },
            .{ .start = 0x0061, .end = 0x0066 },
        }),
        .Assigned => blk: {
            const cn = try allocator.dupe(Range, &gc.GC_Cn);
            defer allocator.free(cn);
            break :blk try complementRanges(allocator, cn);
        },
    };
}

/// Complement of a range set over U+0000..U+10FFFF (ranges are sorted
/// and merged first; the input need not be either).
pub fn complementRanges(allocator: std.mem.Allocator, ranges: []const Range) ![]const Range {
    const sorted = try allocator.dupe(Range, ranges);
    defer allocator.free(sorted);
    std.mem.sort(Range, sorted, {}, struct {
        fn lt(_: void, a: Range, b: Range) bool {
            return if (a.start != b.start) a.start < b.start else a.end < b.end;
        }
    }.lt);
    var merged = std.ArrayList(Range).empty;
    defer merged.deinit(allocator);
    for (sorted) |r| {
        if (merged.items.len > 0) {
            const last = &merged.items[merged.items.len - 1];
            if (r.start <= last.end + 1) {
                if (r.end > last.end) last.end = r.end;
                continue;
            }
        }
        try merged.append(allocator, r);
    }
    var out = std.ArrayList(Range).empty;
    errdefer out.deinit(allocator);
    var next: u32 = 0;
    for (merged.items) |r| {
        if (r.start > next) {
            try out.append(allocator, .{ .start = @intCast(next), .end = r.start - 1 });
        }
        if (r.end >= next) next = @as(u32, r.end) + 1;
        if (next > 0x10FFFF) break;
    }
    if (next <= 0x10FFFF) {
        try out.append(allocator, .{ .start = @intCast(next), .end = 0x10FFFF });
    }
    return out.toOwnedSlice(allocator);
}

fn isIgnoredNameChar(c: u8) bool {
    return c == '_' or c == '-' or c == ' ' or c == '\t';
}

/// Unicode property name matching ignores case, whitespace, `_` and `-`.
fn looseNameEql(a: []const u8, b: []const u8) bool {
    var ia: usize = 0;
    var ib: usize = 0;
    while (true) {
        while (ia < a.len and isIgnoredNameChar(a[ia])) ia += 1;
        while (ib < b.len and isIgnoredNameChar(b[ib])) ib += 1;
        if (ia >= a.len or ib >= b.len) return ia >= a.len and ib >= b.len;
        if (std.ascii.toLower(a[ia]) != std.ascii.toLower(b[ib])) return false;
        ia += 1;
        ib += 1;
    }
}

fn lookupCategoryLoose(name: []const u8) ?Category {
    // Only canonical property names/values are accepted (the loose
    // matching of TR44 is not applied by V8 here either).
    return lookupCategory(name);
}

fn isBinaryCategory(cat: Category) bool {
    return switch (cat) {
        .Alphabetic, .Uppercase, .Lowercase, .White_Space, .ASCII, .ASCII_Hex_Digit, .Assigned => true,
        else => false,
    };
}

fn binaryValueState(value: []const u8) ?bool {
    if (looseNameEql(value, "yes") or looseNameEql(value, "y") or looseNameEql(value, "true") or looseNameEql(value, "t")) return true;
    if (looseNameEql(value, "no") or looseNameEql(value, "n") or looseNameEql(value, "false") or looseNameEql(value, "f")) return false;
    return null;
}

fn emojiRanges(allocator: std.mem.Allocator) ![]const Range {
    // Approximation of the Emoji property: the pictographic planes plus
    // the BMP symbol blocks that contain emoji code points.
    return allocator.dupe(Range, &.{
        .{ .start = 0x203C, .end = 0x203C },
        .{ .start = 0x2049, .end = 0x2049 },
        .{ .start = 0x2122, .end = 0x2122 },
        .{ .start = 0x2139, .end = 0x2139 },
        .{ .start = 0x2194, .end = 0x2199 },
        .{ .start = 0x21A9, .end = 0x21AA },
        .{ .start = 0x231A, .end = 0x231B },
        .{ .start = 0x23E9, .end = 0x23FA },
        .{ .start = 0x24C2, .end = 0x24C2 },
        .{ .start = 0x25AA, .end = 0x25AB },
        .{ .start = 0x25B6, .end = 0x25B6 },
        .{ .start = 0x25C0, .end = 0x25C0 },
        .{ .start = 0x25FB, .end = 0x25FE },
        .{ .start = 0x2600, .end = 0x27BF },
        .{ .start = 0x2934, .end = 0x2935 },
        .{ .start = 0x2B05, .end = 0x2B07 },
        .{ .start = 0x2B1B, .end = 0x2B1C },
        .{ .start = 0x2B50, .end = 0x2B50 },
        .{ .start = 0x2B55, .end = 0x2B55 },
        .{ .start = 0x3030, .end = 0x3030 },
        .{ .start = 0x303D, .end = 0x303D },
        .{ .start = 0x3297, .end = 0x3297 },
        .{ .start = 0x3299, .end = 0x3299 },
        .{ .start = 0xFE0F, .end = 0xFE0F },
        .{ .start = 0x1F000, .end = 0x1FAFF },
    });
}

fn isEmojiPropertyName(name: []const u8) bool {
    return std.mem.eql(u8, name, "Emoji") or std.mem.eql(u8, name, "Emoji_Presentation") or std.mem.eql(u8, name, "Extended_Pictographic");
}

fn scriptRanges(allocator: std.mem.Allocator, name: []const u8) !?[]const Range {
    // Unknown (Zzzz) is not listed in Scripts.txt; approximate with Cn.
    if (std.mem.eql(u8, name, "Unknown") or std.mem.eql(u8, name, "Zzzz")) {
        const result: ?[]const Range = try allocator.dupe(Range, &gc.GC_Cn);
        return result;
    }
    for (scripts_data.SCRIPTS) |entry| {
        if (std.mem.eql(u8, entry.code, name) or std.mem.eql(u8, entry.long, name)) {
            const result: ?[]const Range = try allocator.dupe(Range, entry.ranges);
            return result;
        }
    }
    return null;
}

/// Resolve a property name (`Letter`, `Script=Greek`, `Emoji=yes`, ...)
/// to ranges, or null when the name/value is not a known property.
fn resolvePropertyRanges(allocator: std.mem.Allocator, name: []const u8) !?[]const Range {
    if (std.mem.indexOfScalar(u8, name, '=')) |eq| {
        const left = name[0..eq];
        const right = name[eq + 1 ..];
        if (std.mem.eql(u8, left, "General_Category") or std.mem.eql(u8, left, "gc")) {
            const cat = lookupCategoryLoose(right) orelse return null;
            return try getCategoryRanges(allocator, cat);
        }
        if (std.mem.eql(u8, left, "Script") or std.mem.eql(u8, left, "sc") or std.mem.eql(u8, left, "Script_Extensions") or std.mem.eql(u8, left, "scx")) {
            return try scriptRanges(allocator, right);
        }
        // Binary properties take no `=value` in a property escape:
        // `\p{Emoji=yes}` is a SyntaxError, only `\p{Emoji}` is valid.
        if (isEmojiPropertyName(left)) return null;
        if (lookupCategoryLoose(left)) |cat| {
            if (isBinaryCategory(cat)) return null;
            return null;
        }
        return null;
    }
    if (lookupCategoryLoose(name)) |cat| {
        return try getCategoryRanges(allocator, cat);
    }
    if (isEmojiPropertyName(name)) {
        return try emojiRanges(allocator);
    }
    return null;
}
