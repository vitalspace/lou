// Binary operands are evaluated left to right; the first throw wins.
var x = function () { throw "x"; };
var y = function () { throw "y"; };
try {
  x() + y();
  console.log("unreachable");
} catch (e) {
  console.log(e);
}
