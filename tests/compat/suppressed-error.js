// SuppressedError and DisposableStack/AsyncDisposableStack surface.
const se = new SuppressedError(new Error("a"), new TypeError("b"), "both");
console.log("suppressed: " + (se instanceof SuppressedError) + "," + (se instanceof Error) + " name=" + se.name +
  " msg=" + se.message + " err=" + se.error.message + " supp=" + se.suppressed.message + " str=" + String(se) +
  " len=" + SuppressedError.length + " ctor=" + (SuppressedError.prototype.constructor === SuppressedError));
console.log("suppressed keys: " + JSON.stringify(Object.keys(se)) + " protochain=" + (Object.getPrototypeOf(SuppressedError.prototype) === Error.prototype));
const se2 = new SuppressedError(1, 2);
console.log("suppressed defaults: msg='" + se2.message + "' err=" + se2.error + " supp=" + se2.suppressed + " str=" + String(se2));

const ds = new DisposableStack();
const seen = [];
ds.defer(() => { seen.push("defer"); });
console.log("ds disposed: " + ds.disposed + " disposeFn=" + (typeof ds[Symbol.dispose]) + " len=" + DisposableStack.length);
ds[Symbol.dispose]();
console.log("ds after: " + ds.disposed + " seen=" + seen.join(","));
const ds2 = new DisposableStack();
ds2.dispose();
console.log("ds disposed2: " + ds2.disposed);

(async () => {
  const ads = new AsyncDisposableStack();
  const order = [];
  ads.defer(() => { order.push("defer"); });
  ads.use({ [Symbol.asyncDispose]() { order.push("asyncDispose"); } });
  ads.use({ [Symbol.dispose]() { order.push("dispose"); } });
  console.log("ads before: " + ads.disposed + " fn=" + typeof ads.disposeAsync + "/" + typeof ads[Symbol.asyncDispose] + " len=" + AsyncDisposableStack.length + " move=" + typeof ads.move);
  const p = ads.disposeAsync();
  console.log("ads promise: " + (p instanceof Promise));
  await p;
  console.log("ads after: " + ads.disposed + " order=" + order.join(","));
  const ads2 = new AsyncDisposableStack();
  ads2.defer(() => { throw new Error("boom"); });
  try { await ads2.disposeAsync(); console.log("ads err: none"); } catch (e) { console.log("ads err: " + e.name + " " + e.message); }
  const ads3 = new AsyncDisposableStack();
  ads3.defer(() => {});
  const moved = ads3.move();
  console.log("ads moved: srcDisposed=" + ads3.disposed + " dstDisposed=" + moved.disposed + " dstType=" + (moved instanceof AsyncDisposableStack));
  await moved.disposeAsync();
  console.log("ads moved disposed: " + moved.disposed);
})();
