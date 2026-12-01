// === 10-replace.js — replacement strings, callbacks and empty matches ===
// Run: lou run specs/regex/10-replace.js

function registerSuite_10() {

// ========== BASIC ==========
test("replace first", "abcabc".replace(/b/, "X"), "aXcabc");
test("replace global", "abcabc".replace(/b/g, "X"), "aXcaXc");
test("replace no match", "abc".replace(/z/, "X"), "abc");
test("replace empty pattern", "ab".replace(/(?:)/, "-"), "-ab");
test("replace empty global", "ab".replace(/(?:)/g, "-"), "-a-b-");
test("replace empty star", "ab".replace(/a*/g, "-"), "--b-");

// ========== $ REFERENCES ==========
test("dollar amp", "abc".replace(/b/, "[$&]"), "a[b]c");
test("dollar group", "abc".replace(/(b)/, "$1$1"), "abbc");
test("dollar left", "abc".replace(/b/, "$`"), "aac");
test("dollar right", "abc".replace(/b/, "$'"), "acc");
test("dollar literal", "abc".replace(/b/, "$$"), "a$c");
test("dollar zero", "abc".replace(/b/, "$0"), "ac");
test("dollar missing group", "b".replace(/(a)?b/, "[$1]"), "[]");
test("dollar unknown", "abc".replace(/b/, "$x"), "a$xc");
test("named ref", "a-b".replace(/(?<x>a)/, "$<x>!"), "a!-b");

// ========== CALLBACK ==========
test("callback match", "abc".replace(/b/, function (m) { return m.toUpperCase(); }), "aBc");
test("callback offset", "abc".replace(/b/, function (m, off) { return off; }), "a1c");
test("callback captures", "abc".replace(/(b)/, function (m, p1) { return p1 + p1; }), "abbc");
test("callback number", "abc".replace(/b/, function () { return 7; }), "a7c");
test("callback literal dollar", "abc".replace(/b/, function () { return "$&"; }), "a$&c");
test("callback global count", "aaa".replace(/a/g, function () { return "x"; }), "xxx");
test("callback no match", "abc".replace(/z/, function () { return "x"; }), "abc");

// ========== SPECIAL CHARACTERS ==========
test("replacement slash", "a/b".replace(/\//, "-"), "a-b");
test("replacement newline", "ab".replace(/b/, "\n"), "a\n");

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
  registerSuite_10();
  console.log("PASS:", _passed); console.log("FAIL:", _failed); console.log("TOTAL:", _passed + _failed);
  if (_failed > 0) { for (var i = 0; i < _failures.length; i++) console.log("  FAIL", _failures[i]); console.log("SOME TESTS FAILED"); } else { console.log("ALL TESTS PASSED"); }
})();