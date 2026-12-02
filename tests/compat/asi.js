function f() {
  return
  42;
}
console.log(f());

function g() {
  return (
    42
  );
}
console.log(g());

// `++` binds to `b` on the next line; the previous line ends with ASI.
var a = 1
var b = 2
var c = a
++b
console.log(a, b, c)

// `+ y` continues the previous expression, so no semicolon is inserted.
var x = 1
var y = 2
var z = x
+ y
console.log(x, y, z)

var i = 0
do
  i++
while (i < 3)
console.log(i)

// Restricted productions: no LineTerminator between break/continue and
// their label, so `break` ends the statement and `loop` is an expression.
var m = 0
try {
  loop: for (var k = 0; k < 3; k++) {
    for (var j = 0; j < 3; j++) {
      m++
      if (j === 1)
        break
        loop
    }
  }
  console.log("no throw", m)
} catch (e) {
  console.log(e.name, m)
}

var n = 0
try {
  outer: while (n < 3) {
    n++
    if (n === 2)
      continue
      outer
  }
  console.log("no throw", n)
} catch (e) {
  console.log(e.name, n)
}

try { eval("throw\n1"); } catch (e) { console.log(e.name); }

// Restricted productions: no ASI before `while` of a do statement.
var d = 0
do { d++ } while (d < 2)
console.log(d)
