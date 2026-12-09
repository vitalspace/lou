// Array length assignment (ECMA ArraySetLength): truncation,
// extension with holes, ToUint32 validation and compound updates.

function show(label, fn) { try { console.log(label, fn()); } catch(e){ console.log(label, "THROW", e.name); } }
const a = [1,2,3];
show("len0", () => { a.length = 0; return [a.length, a.join(",")].join("|"); });
show("grow", () => { a.push(9); a.length = 4; return [a.length, a.join(",")].join("|"); });
show("str2", () => { const b=[1,2,3]; b.length = "2"; return [b.length, b.join(",")].join("|"); });
show("frac", () => { const b=[1,2,3]; b.length = 2.5; return b.length; });
show("neg", () => { const b=[1,2,3]; b.length = -1; return b.length; });
show("big", () => { const b=[1,2,3]; b.length = 4294967296; return b.length; });
show("undef", () => { const b=[1,2,3]; b.length = undefined; return [b.length, b.join(",")].join("|"); });
show("nan", () => { const b=[1,2,3]; b.length = NaN; return b.length; });
show("plus", () => { const b=[1,2,3]; b.length += 2; return [b.length, b.join(",")].join("|"); });
show("inc", () => { const b=[1,2,3]; b.length++; return [b.length, b.join(",")].join("|"); });
show("dec", () => { const b=[1,2,3]; b.length--; return [b.length, b.join(",")].join("|"); });
show("named", () => { const b=[1,2]; b.foo = "bar"; return [b.foo, b.length].join("|"); });
show("idx-grow", () => { const b=[]; b[2] = "x"; return [b.length, b.join(",")].join("|"); });
show("objval", () => { const b=[1,2,3]; b.length = { valueOf(){ return 2; } }; return [b.length, b.join(",")].join("|"); });
show("bigint", () => { const b=[1,2,3]; b.length = 2n; return b.length; });
show("true", () => { const b=[1,2,3]; b.length = true; return [b.length, b.join(",")].join("|"); });
