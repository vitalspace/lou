#!/usr/bin/env python3
"""Generate ID_Start / ID_Continue range tables for RegExp group-name
validation (src/builtins/regex/engine/id_tables.zig).

Uses Python's identifier rules (XID_Start / XID_Continue, Unicode 16.0 in
unicodedata) as the source. ECMAScript's ID_Start/ID_Continue differ from
XID only marginally (e.g. ES adds '$' and keeps ZWNJ/ZWJ in ID_Continue);
the parser adds '$' explicitly and ZWNJ/ZWJ are already XID_Continue.
"""
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "src/builtins/regex/engine/id_tables.zig"


def ranges(pred):
    result = []
    start = None
    prev = None
    for cp in range(0x110000):
        if 0xD800 <= cp <= 0xDFFF:
            ok = False
        else:
            ok = pred(chr(cp))
        if ok:
            if start is None:
                start = prev = cp
            elif cp == prev + 1:
                prev = cp
            else:
                result.append((start, prev))
                start = prev = cp
    if start is not None:
        result.append((start, prev))
    return result


def emit(name, rs):
    lines = [f"pub const {name} = [_]Range{{"]
    chunk = []
    for s, e in rs:
        chunk.append(f".{{ .start = 0x{s:X}, .end = 0x{e:X} }}")
        if len(chunk) == 4:
            lines.append("    " + ", ".join(chunk) + ",")
            chunk = []
    if chunk:
        lines.append("    " + ", ".join(chunk) + ",")
    lines.append("};")
    return lines


def main():
    id_start = ranges(lambda c: c.isidentifier())
    id_continue = ranges(lambda c: ("a" + c).isidentifier())
    out = []
    out.append("// Generated ID_Start / ID_Continue ranges (Unicode 16.0 identifier")
    out.append("// rules via scripts/gen_id_tables.py). ES adds '$' as ID_Start and")
    out.append("// ZWNJ/ZWJ as ID_Continue on top of these base tables.")
    out.append('const Range = @import("ast.zig").Range;')
    out.append("")
    out += emit("ID_Start", id_start)
    out.append("")
    out += emit("ID_Continue", id_continue)
    out.append("")
    out.append("/// Binary search membership in a sorted range table.")
    out.append("pub fn contains(ranges: []const Range, cp: u32) bool {")
    out.append("    var lo: usize = 0;")
    out.append("    var hi: usize = ranges.len;")
    out.append("    while (lo < hi) {")
    out.append("        const mid = lo + (hi - lo) / 2;")
    out.append("        if (cp < ranges[mid].start) {")
    out.append("            hi = mid;")
    out.append("        } else if (cp > ranges[mid].end) {")
    out.append("            lo = mid + 1;")
    out.append("        } else {")
    out.append("            return true;")
    out.append("        }")
    out.append("    }")
    out.append("    return false;")
    out.append("}")
    OUT.write_text("\n".join(out) + "\n")
    print(f"wrote {OUT}: {len(id_start)} ID_Start ranges, {len(id_continue)} ID_Continue ranges")


if __name__ == "__main__":
    main()
