function f() { return 1; }
f.x = 7;
console.log(f.x, f.hasOwnProperty('x'), f.hasOwnProperty('y'));
f.valueOf = function () { return 42; };
console.log(String(f + 1));
f.toString = function () { return 'F'; };
console.log(String(f + 1));
