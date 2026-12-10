// ECMA-402 bound-format getters: NumberFormat/DateTimeFormat `format`
// and Collator `compare` are prototype accessors returning a cached
// bound function (name "", spec length). Reading them on the prototype
// itself throws. `formatRange` stays a plain method.
const nf = new Intl.NumberFormat("en-US");
const dtf = new Intl.DateTimeFormat("en-US", { timeZone: "UTC" });
const coll = new Intl.Collator("en");

try { Intl.NumberFormat.prototype.format; console.log("nf proto format: no throw"); } catch (e) { console.log("nf proto format: " + e.name); }
try { Intl.DateTimeFormat.prototype.format; console.log("dtf proto format: no throw"); } catch (e) { console.log("dtf proto format: " + e.name); }
try { Intl.Collator.prototype.compare; console.log("coll proto compare: no throw"); } catch (e) { console.log("coll proto compare: " + e.name); }

console.log("nf format meta: " + typeof nf.format + " '" + nf.format.name + "'/" + nf.format.length);
console.log("nf format cached: " + (nf.format === nf.format));
console.log("nf method call: " + nf.format(1234.5));
const detached = nf.format;
console.log("nf detached: " + detached(1234.5));

console.log("dtf format meta: " + typeof dtf.format + " '" + dtf.format.name + "'/" + dtf.format.length);
console.log("dtf method call: " + dtf.format(new Date(Date.UTC(1970, 0, 1))));
const detachedDate = dtf.format;
console.log("dtf detached: " + detachedDate(new Date(Date.UTC(1970, 0, 1))));

console.log("coll compare meta: " + typeof coll.compare + " '" + coll.compare.name + "'/" + coll.compare.length);
console.log("coll method call: " + coll.compare("a", "b"));
const detachedCmp = coll.compare;
console.log("coll detached: " + detachedCmp("a", "b"));

const nfDesc = Object.getOwnPropertyDescriptor(Intl.NumberFormat.prototype, "format");
console.log("nf format desc: " + typeof nfDesc.get + " '" + nfDesc.get.name + "'/" + nfDesc.get.length + " enum=" + nfDesc.enumerable + " conf=" + nfDesc.configurable + " set=" + nfDesc.set);
try { nfDesc.get.call({}); console.log("getter plain receiver: no throw"); } catch (e) { console.log("getter plain receiver: " + e.name); }
console.log("getter call on instance: " + nfDesc.get.call(nf)(42));

console.log("nf formatRange plain: " + typeof Intl.NumberFormat.prototype.formatRange + " " + Intl.NumberFormat.prototype.formatRange.name + "/" + Intl.NumberFormat.prototype.formatRange.length);
console.log("dtf formatRange plain: " + typeof Intl.DateTimeFormat.prototype.formatRange + " " + Intl.DateTimeFormat.prototype.formatRange.name + "/" + Intl.DateTimeFormat.prototype.formatRange.length);
