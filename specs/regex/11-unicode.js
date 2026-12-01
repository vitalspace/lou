// === 11-unicode.js — Unicode property escapes and non-ASCII classes ===
// Run: lou run specs/regex/11-unicode.js

function registerSuite_11() {

// ========== PROPERTY ESCAPES ==========
test("p L accented", /\p{L}/u.test("á"), true);
test("p L greek", /\p{L}/u.test("β"), true);
test("p L digit", /\p{L}/u.test("5"), false);
test("p L underscore", /\p{L}/u.test("_"), false);
test("p Lu upper", /\p{Lu}/u.test("A"), true);
test("p Lu lower", /\p{Lu}/u.test("a"), false);
test("p Ll lower", /\p{Ll}/u.test("a"), true);
test("p Ll upper", /\p{Ll}/u.test("A"), false);
test("p ASCII letter", /\p{ASCII}/u.test("A"), true);
test("p ASCII accented", /\p{ASCII}/u.test("á"), false);
test("p N digit", /\p{N}/u.test("5"), true);
test("p N letter", /\p{N}/u.test("a"), false);
test("p Nd digit", /\p{Nd}/u.test("5"), true);
test("p P punctuation", /\p{P}/u.test("!"), true);
test("p Alphabetic", /\p{Alphabetic}/u.test("a"), true);
test("p Uppercase", /\p{Uppercase}/u.test("A"), true);
test("p Lowercase", /\p{Lowercase}/u.test("a"), true);
test("P L digit", /\P{L}/u.test("5"), true);
test("P L letter", /\P{L}/u.test("a"), false);
test("P N letter", /\P{N}/u.test("a"), true);

// ========== NON-ASCII RANGES ==========
test("greek range beta", /[α-ω]/u.test("β"), true);
test("greek range omega", /[α-ω]/u.test("ω"), true);
test("greek range upper", /[α-ω]/u.test("Α"), true);
test("greek range outside", /[α-ω]/u.test("a"), false);
test("accented literal", /á/.test("á"), true);
test("accented class", /[áéíóú]/.test("é"), true);

// ========== UNICODE ESCAPES ==========
test("u0041", /\u0041/u.test("A"), true);
test("u{41}", /\u{41}/u.test("A"), true);
test("x41", /\x41/u.test("A"), true);
test("u{7a} z", /\u{7a}/u.test("z"), true);

// ========== CONSTRUCTOR AND FLAGS ==========
test("constructor p L", new RegExp("\\p{L}", "u").test("ñ"), true);
test("u flag", /abc/u.test("abc"), true);
test("v flag", /abc/v.test("abc"), true);
test("u global", /\p{L}/gu.test("a"), true);
test("unicode class quantifier", /^\p{L}+$/u.test("abc"), true);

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
  registerSuite_11();
  console.log("PASS:", _passed); console.log("FAIL:", _failed); console.log("TOTAL:", _passed + _failed);
  if (_failed > 0) { for (var i = 0; i < _failures.length; i++) console.log("  FAIL", _failures[i]); console.log("SOME TESTS FAILED"); } else { console.log("ALL TESTS PASSED"); }
})();