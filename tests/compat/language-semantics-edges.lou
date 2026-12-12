// Edges closed while finishing language-semantics.md: `let match`
// declarations, shared bindings for closures created in blocks,
// enumeration/deletion of exec-result array extras, Unicode escapes in
// capture-group names, and RegExp subclass prototype handling.

let match = /(?<x>.)/.exec("a");
console.log(match[0], match.groups.x, match.index);

let counter = 0;
{
  let c = 10;
  const inc = () => { c++; counter = c; };
  inc();
  inc();
  console.log(c, counter);
}
console.log(counter);

const arrow = () => {
  let n = 1;
  const bump = () => { n++; };
  bump();
  return n;
};
console.log(arrow());

const execResult = /b(c)/d.exec("abcd");
let seen = [];
for (const key in execResult) seen.push(key);
console.log(seen.join(","));
console.log(Object.prototype.propertyIsEnumerable.call(execResult, "groups"));
console.log(delete execResult.groups, execResult.hasOwnProperty("groups"));
console.log(delete execResult["indices"], execResult.hasOwnProperty("indices"));

console.log(/(?<π>a)/u.exec("bab").groups.π);
console.log(/(?<\u{0041}>.)/u.test("a"));
console.log(/(?<a\uD801\uDCA4>.)/u.test("a"));
try { new RegExp("(?<\\u{1F98A}>a)", "u"); } catch (e) { console.log(e.name); }
try { new RegExp("(?<\\u{1D7DA}>a)", "u"); } catch (e) { console.log(e.name); }

class FakeRegExp extends RegExp {
  exec(subject) {
    const fakeResult = ["ab", "a"];
    fakeResult.index = 0;
    fakeResult.groups = { a: "b" };
    Object.getPrototypeOf(fakeResult.groups).b = "c";
    return fakeResult;
  }
}
console.log("ab".replace(new FakeRegExp(), "$<a>$<b>"));
console.log(Object.getPrototypeOf(new FakeRegExp()) === FakeRegExp.prototype);

const symArr = [1];
symArr[Symbol.isConcatSpreadable] = false;
console.log([].concat(symArr).length, Array.isArray([].concat(symArr)[0]));

console.log(/^.$/.test("π"), /^.$/.test("\u2028"), /^..$/.test("\u{10300}"));
console.log(/(?m:^b)/.test("a\rb"), /(?i:\b)/u.test("\u017f"));
console.log(/(?i:\P{Lu})/u.test("A"), /(?i:\P{Ll})/u.test("b"));
console.log(/c$/.test("c\n"));
