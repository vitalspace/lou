// === 14-engine-edge.js — empty classes, empty repeats and anchor edges ===
// Run: lou run specs/regex/14-engine-edge.js

function registerSuite_14() {

// ========== EMPTY CLASSES ==========
test("empty class never", /[]/.test("a"), false);
test("empty class newline", /[]/.test("\n"), false);
test("negated empty any", /[^]/.test("a"), true);
test("negated empty newline", /[^]/.test("\n"), true);
test("negated empty any exec", /[^]/.exec("x")[0], "x");

// ========== EMPTY REPEATS ==========
test("empty group star", /()*/.test("b"), true);
test("empty noncap star", /(?:)*a/.test("a"), true);
test("optional star empty", /(a?)*/.exec("b")[0], "");
test("optional plus empty", /(a?)+/.exec("b")[0], "");
test("star of star", /(a*)*/.exec("b")[0], "");
test("empty alt star", /(a|)*/.exec("b")[0], "");
test("empty lookahead star", /(?=a)*a/.test("a"), true);
test("empty lookbehind star", /(?<=a)*a/.test("a"), true);

// ========== BACKREFERENCES ==========
test("unmatched backref empty", /(a)?\1/.test(""), true);
test("unmatched backref letter", /(a)?b\1/.test("b"), true);
test("empty group backref", /(a*)\1/.exec("b")[0], "");
test("backref mismatch", /(a)\1/.test("ab"), false);

// ========== ANCHORS ==========
test("dollar final newline", /foo$/.test("foo\n"), true);
test("dollar final cr", /foo$/.test("foo\r"), true);
test("dollar final crlf", /foo$/.test("foo\r\n"), true);
test("dollar not mid string", /foo$/.test("foo\nbar"), false);
test("caret start only", /^foo/.test("xfoo"), false);
test("caret after newline no m", /^foo/.test("x\nfoo"), false);
test("caret after newline m", /^foo/m.test("x\nfoo"), true);

// ========== EMPTY ALTERNATIVES ==========
test("empty alternative", /a|/.test(""), true);
test("trailing alternative", /(?:ab|)/.test(""), true);
test("leading alternative", /(?:|ab)/.test(""), true);
test("empty regexp constructor", new RegExp("").test(""), true);

// ========== QUANTIFIER EDGES ==========
test("exact zero", /a{0}b/.test("b"), true);
test("exact zero not a", /^a{0}b$/.test("ab"), false);
test("range zero max", /a{0,0}b/.test("b"), true);
test("nested quantifier", /(a*)*b/.exec("aaab")[0], "aaab");
test("alternation backtrack", /(?:a|ab)c/.exec("abc")[0], "abc");
test("repeated suffix", /(?:a|b)*abb/.test("aabb"), true);

// ========== BOUNDARIES AND DOTS ==========
test("word boundary", /\bword\b/.test("a word b"), true);
test("no word boundary", /\bword\b/.test("swordfish"), false);
test("non boundary", /\B/.test("ab"), true);
test("dot no newline", /a.b/.test("a\nb"), false);
test("dot all newline", /a.b/s.test("a\nb"), true);

};

// === STANDALONE MODE ===
(function () {
  var _passed = 0; var _failed = 0; var _failures = [];
  function test(name, actual, expected) {
    var ok = false;
    if (typeof expected === "boolean") { ok = actual === expected; }
    if (typeof expected === "string") { ok = actual === expected; }
    if (typeof expected === "number") { ok = actual === expected; }
    if (expected === null) { ok = (actual === null || actual === undefined); }
    if (expected === undefined) { ok = (actual === undefined || actual === null); }
    if (ok) { _passed++; } else { _failed++; _failures.push(name + ": got " + actual + ", expected " + expected); }
  }
  registerSuite_14();
  console.log("PASS:", _passed); console.log("FAIL:", _failed); console.log("TOTAL:", _passed + _failed);
  if (_failed > 0) { for (var i = 0; i < _failures.length; i++) console.log("  FAIL", _failures[i]); console.log("SOME TESTS FAILED"); } else { console.log("ALL TESTS PASSED"); }
})();