"use strict";

function strictThis() { return this; }
console.log(strictThis() === undefined);

// The whole script is strict: nested function expressions are strict too.
console.log((function () { return this; })() === undefined);

var obj = { m: function () { return this; } };
console.log(obj.m() === obj);
console.log((0, obj.m)() === undefined);

try { undeclared = 1; } catch (e) { console.log(e.name); }

try { eval("delete x"); } catch (e) { console.log(e.name); }
try { eval("(function (a, a) {})"); } catch (e) { console.log(e.name); }
try { eval("with ({}) {}"); } catch (e) { console.log(e.name); }
try { eval("var eval = 1"); } catch (e) { console.log(e.name); }
try { eval("010"); } catch (e) { console.log(e.name); }

// Functions created in a strict script inherit strict mode.
var inherited = function () { return this; };
console.log(inherited() === undefined);

try { null.foo; } catch (e) { console.log(e.name); }

// Strict assignment failures throw instead of being silent no-ops.
var readOnly = {};
Object.defineProperty(readOnly, "x", { value: 1, writable: false });
try { readOnly.x = 2; } catch (e) { console.log(e.name); }
console.log(readOnly.x);

var getterOnly = { get g() { return 3; } };
try { getterOnly.g = 4; } catch (e) { console.log(e.name); }
console.log(getterOnly.g);

try { Object.freeze(readOnly); readOnly.z = 1; } catch (e) { console.log(e.name); }
