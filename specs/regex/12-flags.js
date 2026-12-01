// === 12-flags.js — flag combinations, accessors, indices and statics ===
// Run: lou run specs/regex/12-flags.js

function registerSuite_12() {

// ========== INDIVIDUAL FLAGS ==========
test("i flag", /abc/i.test("ABC"), true);
test("m flag", /^b/m.test("a\nb"), true);
test("s flag", /a.b/s.test("a\nb"), true);
test("no s flag", /a.b/.test("a\nb"), false);
test("g accessor", /a/g.global, true);
test("y accessor", /a/y.sticky, true);
test("u accessor", /a/u.unicode, true);
test("v accessor", /a/v.unicodeSets, true);
test("d accessor", /a/d.hasIndices, true);
test("case accessor off", /a/.ignoreCase, false);

// ========== COMBINED ==========
test("gi flags", /a/gi.flags, "gi");
test("gim flags", /a/gim.flags, "gim");
test("gimsy flags", new RegExp("a", "gimsy").flags, "gimsy");
test("gimsuy flags", new RegExp("a", "gimsuy").flags, "gimsuy");
test("global case insensitive", /abc/gi.test("xABCx"), true);
test("multiline dotall", /^a.b$/ms.test("a\nb"), true);
test("sticky case insensitive", /a/i.test("A"), true);

// ========== INDICES ==========
var m = /a(b)/d.exec("ab");
test("indices length", m.indices.length, 2);
test("indices full", m.indices[0].join(","), "0,2");
test("indices group", m.indices[1].join(","), "1,2");
var named = /(?<x>a)/d.exec("ab");
test("indices named", named.indices.groups.x.join(","), "0,1");
test("indices no group", named.indices.length, 2);
test("d with g", /a/dg.exec("a")[0], "a");

// ========== FLAG ERRORS / DEDUP ==========
test("duplicate flags ignored", new RegExp("a", "gg").global, true);
test("canonical order", new RegExp("a", "yusmig").flags, "gimsuy");

// ========== LEGACY STATIC PROPERTIES ==========
/a(b)/.exec("xxab");
test("RegExp input", RegExp.input, "xxab");
test("RegExp lastMatch", RegExp.lastMatch, "ab");
test("RegExp lastParen", RegExp.lastParen, "b");
test("RegExp leftContext", RegExp.leftContext, "xx");
test("RegExp rightContext", RegExp.rightContext, "");
test("RegExp $1", RegExp.$1, "b");
test("RegExp $&", RegExp["$&"], "ab");
test("RegExp $`", RegExp["$`"], "xx");
test("RegExp $'", RegExp["$'"], "");
test("RegExp $_", RegExp["$_"], "xxab");
test("RegExp $+", RegExp["$+"], "b");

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
  registerSuite_12();
  console.log("PASS:", _passed); console.log("FAIL:", _failed); console.log("TOTAL:", _passed + _failed);
  if (_failed > 0) { for (var i = 0; i < _failures.length; i++) console.log("  FAIL", _failures[i]); console.log("SOME TESTS FAILED"); } else { console.log("ALL TESTS PASSED"); }
})();