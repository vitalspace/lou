// @skip-if-no-gc
// GC-dependent weak-collection behavior (specs/objects/weak-collections-gc.md
// Option A): Lou's arena runtime has no tracing GC, so the runner skips
// this fixture (SKIP) instead of pretending collection works. Run with
// LOU_GC=1 once a real GC exists; under Node it needs --expose-gc.
async function main() {
  function makeRef() {
    const target = { x: 1 };
    return new WeakRef(target);
  }
  const ref = makeRef();
  if (typeof globalThis.gc === "function") globalThis.gc();
  async function pump() {
    for (let i = 0; i < 10; i++) await new Promise((resolve) => setImmediate(resolve));
    if (typeof globalThis.gc === "function") globalThis.gc();
  }
  await pump();
  console.log("weakref collected: " + (ref.deref() === undefined));

  let finalized = "";
  const registry = new FinalizationRegistry((held) => { finalized = held; });
  function register() {
    const target = { y: 2 };
    registry.register(target, "gone");
  }
  register();
  await pump();
  console.log("finalization callback: " + finalized);
}
main();
