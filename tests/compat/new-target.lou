// `new.target` distinguishes constructor calls from normal calls and is
// inherited lexically by arrow functions.
function Foo() {
  console.log(new.target === Foo, new.target === undefined);
}
Foo();
new Foo();

function Outer() {
  const inner = () => new.target === Outer;
  return { matched: inner() };
}
console.log(Outer().matched);
console.log(new Outer().matched);
