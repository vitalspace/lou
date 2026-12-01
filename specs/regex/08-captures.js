// === 08-captures.js — Nested, optional, repeated and named captures ===
// Run: lou run specs/regex/08-captures.js

function registerSuite_08() {

// ========== NESTED CAPTURES ==========
var nested = /((a)(b))/.exec("ab");
test("nested full", nested[0], "ab");
test("nested outer", nested[1], "ab");
test("nested a", nested[2], "a");
test("nested b", nested[3], "b");
test("nested length", nested.length, 4);

// ========== OPTIONAL / NON-PARTICIPATING ==========
var optional = /(a)?b/.exec("b");
test("optional full", optional[0], "b");
test("optional absent", optional[1], undefined);
var optional2 = /(a)?b/.exec("ab");
test("optional present", optional2[1], "a");

// ========== EMPTY CAPTURE ==========
var empty = /(a*)b/.exec("b");
test("empty capture", empty[1], "");
test("empty capture length", empty[1].length, 0);

// ========== REPEATED CAPTURE KEEPS LAST ==========
var repeated = /(a)+/.exec("aaa");
test("repeated full", repeated[0], "aaa");
test("repeated last", repeated[1], "a");

// ========== CAPTURE IN LOOKAHEAD ==========
var ahead = /(?=(a+))a/.exec("aaa");
test("lookahead capture", ahead[1], "aaa");
var ahead2 = /(?=(a))\1/.exec("a");
test("lookahead backref", ahead2[0], "a");

// ========== NAMED CAPTURES / BACKREF ==========
var named = /(?<word>\w+)-\k<word>/.exec("hey-hey");
test("named backref full", named[0], "hey-hey");
test("named backref group", named.groups.word, "hey");
test("named backref no", /(?<x>a)\k<x>/.test("ab"), false);

// ========== ALTERNATION CAPTURES ==========
var alt = /(a)|(b)/.exec("b");
test("alt first absent", alt[1], undefined);
test("alt second", alt[2], "b");

// ========== CAPTURE COUNT ==========
test("empty groups count", /()()()/.exec("").length, 4);
test("many captures", /(a)(b)(c)(d)(e)(f)(g)(h)(i)/.exec("abcdefghi")[9], "i");

// ========== REPLACE DRIVES CAPTURES ==========
test("replace captures", "ab".replace(/(a)(b)/, "$2$1"), "ba");
test("replace named", "hey-hey".replace(/(?<w>\w+)-\k<w>/, "$<w>"), "hey");

};

// === STANDALONE MODE ===
(function () {
  var _passed = 0;
  var _failed = 0;
  var _failures = [];
  function test(name, actual, expected) {
    var ok = false;
    if (typeof expected === "boolean") { ok = actual === expected; }
    if (typeof expected === "string") { ok = actual === expected; }
    if (typeof expected === "number") { ok = actual === expected; }
    if (expected === null) { ok = (actual === null || actual === undefined); }
    if (expected === undefined) { ok = (actual === undefined || actual === null); }
    if (ok) { _passed++; }
    else { _failed++; _failures.push(name + ": got " + (actual === null ? "null" : actual) + ", expected " + (expected === null ? "null" : expected)); }
  }
  registerSuite_08();
  console.log("PASS:", _passed);
  console.log("FAIL:", _failed);
  console.log("TOTAL:", _passed + _failed);
  if (_failed > 0) { for (var i = 0; i < _failures.length; i++) { console.log("  FAIL", _failures[i]); } console.log("SOME TESTS FAILED"); }
  else { console.log("ALL TESTS PASSED"); }
})();