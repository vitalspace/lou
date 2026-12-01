// === 09-sticky.js — sticky (/y), lastIndex and global interactions ===
// Run: lou run specs/regex/09-sticky.js

function registerSuite_09() {

// ========== STICKY BASICS ==========
var re = /a/y;
test("sticky at zero", re.test("abc"), true);
test("sticky after test lastIndex", re.lastIndex, 1);
test("sticky not at zero", /a/y.test("ba"), false);
test("sticky exact pos", /b/y.test("b"), true);

// ========== lastIndex ==========
var at = /a/y;
at.lastIndex = 1;
var m = at.exec("ba");
test("lastIndex match", m[0], "a");
test("lastIndex match index", m.index, 1);
test("lastIndex advanced", at.lastIndex, 2);
at.lastIndex = 0;
test("lastIndex reset fails", at.test("ba"), false);
test("lastIndex reset to zero", at.lastIndex, 0);

// ========== STICKY + GLOBAL ==========
var gy = /a/gy;
gy.lastIndex = 1;
test("sticky global match", gy.test("ba"), true);
test("sticky global lastIndex", gy.lastIndex, 2);
gy.lastIndex = 0;
test("sticky global anchored", gy.test("ba"), false);
test("sticky global reset", gy.lastIndex, 0);

// ========== EMPTY STICKY MATCH ==========
var empty = /(?:)/y;
test("empty sticky", empty.test(""), true);
empty.lastIndex = 1;
test("empty sticky at end", empty.test("a"), true);
test("empty sticky keeps lastIndex", empty.lastIndex, 1);
empty.lastIndex = 2;
test("empty sticky beyond end", empty.test("a"), false);
test("empty sticky reset", empty.lastIndex, 0);

// ========== NON-STICKY DIFFERENCE ==========
test("non sticky scans", /a/.test("ba"), true);
test("sticky anchors", /a/y.test("ba"), false);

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
  registerSuite_09();
  console.log("PASS:", _passed); console.log("FAIL:", _failed); console.log("TOTAL:", _passed + _failed);
  if (_failed > 0) { for (var i = 0; i < _failures.length; i++) console.log("  FAIL", _failures[i]); console.log("SOME TESTS FAILED"); } else { console.log("ALL TESTS PASSED"); }
})();