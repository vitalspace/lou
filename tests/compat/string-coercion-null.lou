// null/undefined string coercion in concatenation and += paths.
const values = [null, undefined];
for (let i = 0; i < values.length; i++) {
  console.log("concat " + i + ": " + ("" + values[i]));
}
const adjacent = [Promise.prototype, null];
console.log("adjacent: " + adjacent[1] + " isNull: " + (adjacent[1] === null));
let compound = "";
compound += null;
compound += "/";
compound += undefined;
console.log("compound: " + compound);
const obj = { a: null, b: undefined };
console.log("props: " + ("" + obj.a) + " " + ("" + obj.b));
console.log("literal: " + ("" + null) + " " + ("" + undefined));
