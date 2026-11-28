// Function constructor, prototype link, and toString surface.
console.log(typeof Function);
console.log(globalThis.Function === Function);
console.log(Function.prototype.constructor === Function);

const add = new Function("a", "b", "return a + b;");
console.log(add(2, 3));
console.log(add.name);
console.log(add.prototype.constructor === add);
console.log(typeof add.toString());
console.log(typeof Function.prototype.toString);

const answer = Function("return 42;");
console.log(answer());

try {
  new Function("a", "return (");
} catch (e) {
  console.log(e.name);
}
