// The `Iterator` global is an abstract constructor: typeof is "function",
// it has a real .prototype, direct calls throw, and subclasses can extend
// it and be constructed.
console.log("typeof: " + typeof Iterator);
console.log("name/length: " + Iterator.name + "/" + Iterator.length);
console.log("prototype typeof: " + typeof Iterator.prototype);
console.log("proto ctor: " + (Iterator.prototype.constructor === Iterator));
console.log("proto of proto: " + (Object.getPrototypeOf(Iterator.prototype) === Object.prototype));
console.log("proto tag: " + Iterator.prototype[Symbol.toStringTag]);
console.log("proto next: " + typeof Iterator.prototype.next);
console.log("instance next: " + typeof Iterator.from([1]).next);
console.log("proto own names has map/constructor: " + Object.getOwnPropertyNames(Iterator.prototype).includes("map") + "/" + Object.getOwnPropertyNames(Iterator.prototype).includes("constructor"));

try { new Iterator(); console.log("new: no throw"); } catch (e) { console.log("new: " + e.name + ": " + e.message); }
try { Iterator(); console.log("call: no throw"); } catch (e) { console.log("call: " + e.name + ": " + e.message); }
const Ctor = Iterator;
try { new Ctor(); console.log("alias new: no throw"); } catch (e) { console.log("alias new: " + e.name + ": " + e.message); }
try { Ctor(); console.log("alias call: no throw"); } catch (e) { console.log("alias call: " + e.name + ": " + e.message); }

console.log("from: " + typeof Iterator.from + " " + Iterator.from.name + "/" + Iterator.from.length);
console.log("from chain: " + JSON.stringify(Iterator.from([1, 2]).map(x => x * 2).filter(x => x > 2).toArray()));
console.log("from instanceof: " + (Iterator.from([1]) instanceof Iterator));
console.log("values instanceof: " + ([1].values() instanceof Iterator));
function* gen() { yield 1; }
console.log("generator instanceof: " + (gen() instanceof Iterator));

const it = Iterator.from([9]);
console.log("@@iterator identity: " + (Iterator.prototype[Symbol.iterator].call(it) === it));
console.log("map first-class: " + typeof Iterator.prototype.map + " " + Iterator.prototype.map.name + "/" + Iterator.prototype.map.length);
console.log("map.call: " + JSON.stringify(Iterator.prototype.map.call(Iterator.from([9]), x => x + 1).toArray()));
console.log("helper lengths: " + ["map", "filter", "take", "drop", "flatMap", "reduce", "forEach", "some", "every", "find", "toArray"].map(m => Iterator.prototype[m].length).join(","));

class Sub extends Iterator {}
console.log("subclass proto link: " + (Object.getPrototypeOf(Sub.prototype) === Iterator.prototype));
const subInst = new Sub();
console.log("subclass inst: " + (subInst instanceof Sub) + "/" + (subInst instanceof Iterator));

class WithCtor extends Iterator {
  constructor() { super(); this.tag = "with-ctor"; }
}
console.log("subclass ctor tag: " + new WithCtor().tag);
