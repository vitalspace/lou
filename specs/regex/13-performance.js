// === 13-performance.js — large inputs, bounded repeats and lookbehind ===
// Run: lou run specs/regex/13-performance.js

function registerSuite_13() {

// ========== LARGE INPUT ==========
var long = "a".repeat(50000);
test("large length", long.length, 50000);
test("large a+ end", /a+$/.test(long), true);
test("large anchored", /^a+$/.test(long), true);
test("large no match", /b/.test(long), false);

// ========== BOUNDED REPEATS ==========
test("bounded exact", /a{1000}/.test(long), true);
test("bounded range", /^a{1000,2000}$/.test("a".repeat(1500)), true);
test("bounded too short", /^a{2000,}$/.test("a".repeat(1000)), false);
test("nested group repeat", /^(?:ab)+$/.test("ab".repeat(2000)), true);

// ========== LOOKBEHIND WIDTH ==========
var tail = "x".repeat(20000) + "abc" + "def";
test("lookbehind at end", /(?<=abc)def/.test(tail), true);
test("lookbehind no match", /(?<=zzz)def/.test(tail), false);
test("lookbehind bounded", /(?<=a{3})def/.test("aaa" + "def"), true);
test("negative lookbehind", /(?<!zzz)def/.test(tail), true);

// ========== GLOBAL SCAN ==========
var counted = "ab".repeat(5000);
test("global match count", counted.match(/ab/g).length, 5000);
test("global replace length", counted.replace(/ab/g, "cd").length, 10000);

// ========== ALTERNATION ==========
var alt = "a".repeat(10000);
test("alternation scan", /^(?:a|b)+$/.test(alt), true);
test("alternation suffix", /(?:ab|a)+b$/.test("a".repeat(1000) + "b"), true);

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
  registerSuite_13();
  console.log("PASS:", _passed); console.log("FAIL:", _failed); console.log("TOTAL:", _passed + _failed);
  if (_failed > 0) { for (var i = 0; i < _failures.length; i++) console.log("  FAIL", _failures[i]); console.log("SOME TESTS FAILED"); } else { console.log("ALL TESTS PASSED"); }
})();