// WeakMap/WeakSet: object-only keys, identity semantics, no enumerable API.
const key = { id: 1 };
const wm = new WeakMap();
wm.set(key, "a");
console.log(wm.get(key));
console.log(wm.has(key));
console.log(wm.has({ id: 1 }));
console.log(wm.delete(key));
console.log(wm.has(key));

const initialized = new WeakMap([[key, 5]]);
console.log(initialized.get(key));

try { wm.set("primitive", 1); } catch (e) { console.log(e instanceof TypeError, e.message); }

const item = { name: "x" };
const ws = new WeakSet();
ws.add(item);
console.log(ws.has(item));
console.log(ws.delete(item));
console.log(ws.has(item));

const ws2 = new WeakSet([item]);
console.log(ws2.has(item));

try { ws2.add(42); } catch (e) { console.log(e instanceof TypeError, e.message); }

// Non-registered symbols are valid weak keys; registered ones are not.
const sym = Symbol("k");
const wmSym = new WeakMap();
wmSym.set(sym, 9);
console.log(wmSym.get(sym), wmSym.has(sym), wmSym.delete(sym));
try { wmSym.set(Symbol.for("k"), 1); } catch (e) { console.log(e.name); }
const wsSym = new WeakSet();
wsSym.add(sym);
console.log(wsSym.has(sym), wsSym.delete(sym));
try { wsSym.add(Symbol.for("k")); } catch (e) { console.log(e.name); }

// Iterable entries must be entry objects with a valid key.
try { new WeakMap([1]); } catch (e) { console.log(e.name); }
try { new WeakMap([[1, 2]]); } catch (e) { console.log(e.name); }
try { new WeakSet([1]); } catch (e) { console.log(e.name); }
