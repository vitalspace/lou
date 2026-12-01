function f() {
  var local = 2;
  const direct = eval('typeof local');
  const geval = eval;
  const indirect = geval('typeof local');
  console.log(direct, indirect);
}
f();
function g() {
  const geval = eval;
  geval('var made = 7');
  console.log(typeof made);
}
g();
console.log(typeof made);
