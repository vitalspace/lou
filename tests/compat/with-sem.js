var obj = { x: 1, f: function () { return this === obj; } };
with (obj) {
  console.log(f());
  console.log(x);
  x = 2;
}
console.log(obj.x);
var outer = { y: 10 };
with (outer) {
  with ({ z: 20 }) {
    console.log(y + z);
  }
}
with ({ a: 1 }) {
  var captured = a;
}
console.log(captured);
