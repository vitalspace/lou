// Internal slots are not own properties: storage for Set/Map/Date/Intl
// instances lives under @@-prefixed keys, invisible to own-property
// lists and plain-name reads, and never shadows prototype methods.
console.log("set.values typeof: " + typeof new Set().values);
console.log("map.entries typeof: " + typeof new Map().entries);
console.log("Set.values.call: " + JSON.stringify([...Set.prototype.values.call(new Set([1]))]));
console.log("Map.entries.call: " + JSON.stringify([...Map.prototype.entries.call(new Map([["a", 1]]))]));
console.log("set ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Set())));
console.log("map ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Map())));

const shadow = new Set([1]);
shadow.values = 5;
console.log("user shadow: " + shadow.values + "/" + shadow.has(1) + "/" + (Set.prototype.values.call(shadow) !== undefined));

console.log("date timestamp_ms: " + new Date(0).timestamp_ms);
console.log("date ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Date(0))));
console.log("date getTime: " + new Date(123).getTime());

console.log("nf locale: " + new Intl.NumberFormat("en").locale);
console.log("nf ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.NumberFormat("en"))));
console.log("dtf ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.DateTimeFormat("en"))));
console.log("collator ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.Collator("en"))));
console.log("plural ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.PluralRules("en"))));
console.log("segmenter ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.Segmenter("en"))));
console.log("relative ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.RelativeTimeFormat("en"))));
console.log("list ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.ListFormat("en"))));
console.log("display ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.DisplayNames("en", { type: "region" }))));
console.log("locale ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Intl.Locale("en-US"))));
console.log("locale getters: " + new Intl.Locale("en-US").baseName + "/" + new Intl.Locale("en-US").language + "/" + new Intl.Locale("en-US").region);
console.log("nf resolved locale: " + new Intl.NumberFormat("en").resolvedOptions().locale);
console.log("dtf resolved year: " + new Intl.DateTimeFormat("en", { year: "numeric" }).resolvedOptions().year);
console.log("nf format: " + new Intl.NumberFormat("en").format(1234.5));

console.log("error hasOwn name: " + new Error("x").hasOwnProperty("name"));
console.log("error names: " + new Error("x").name + "/" + new TypeError("x").name + "/" + Error.prototype.name + "/" + TypeError.prototype.name);
console.log("error ownNames sorted: " + [...Object.getOwnPropertyNames(new Error("x"))].sort().join(","));
const nameDesc = Object.getOwnPropertyDescriptor(Error.prototype, "name");
console.log("Error.prototype name desc: " + nameDesc.value + "/" + nameDesc.writable + "/" + nameDesc.enumerable + "/" + nameDesc.configurable);
console.log("error constructor: " + (new TypeError("x").constructor === TypeError) + "/" + new TypeError("x").hasOwnProperty("constructor"));
console.log("error toString: " + new TypeError("boom").toString());

console.log("headers entries typeof: " + typeof new Headers().entries);
console.log("headers ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new Headers())));
console.log("weakmap ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new WeakMap())));
console.log("weakset ownNames: " + JSON.stringify(Object.getOwnPropertyNames(new WeakSet())));
console.log("weakmap entries: " + new WeakMap().entries);
const wk = {};
const wm = new WeakMap([[wk, 7]]);
console.log("weakmap get: " + wm.get(wk));

// B1: internal slots live in a separate map, so a user string key with
// the same spelling cannot read or overwrite the real slot.
console.log("slot collisions: " + new Set()["@@setValues"] + "/" + new Map()["@@mapEntries"] + "/" + new Date(0)["@@timestampMs"] + "/" + new Intl.NumberFormat("en")["@@locale"] + "/" + new Headers()["@@headerEntries"] + "/" + new WeakMap()["@@weakMapEntries"] + "/" + new WeakSet()["@@weakSetValues"]);
console.log("slot descriptor fresh: " + Object.getOwnPropertyDescriptor(new Set(), "@@setValues"));
console.log("slot in fresh: " + ("@@setValues" in new Set()));
const slotSet = new Set([1, 2]);
slotSet["@@setValues"] = 9;
console.log("set user @@setValues: " + slotSet["@@setValues"] + "/" + slotSet.has(1) + "/" + slotSet.size);
const slotMap = new Map([["a", 1]]);
slotMap["@@mapEntries"] = 9;
console.log("map user @@mapEntries: " + slotMap["@@mapEntries"] + "/" + slotMap.get("a"));
const slotDate = new Date(123);
slotDate["@@timestampMs"] = 9;
console.log("date user @@timestampMs: " + slotDate["@@timestampMs"] + "/" + slotDate.getTime());
const slotNf = new Intl.NumberFormat("en");
slotNf["@@locale"] = "fr";
console.log("nf user @@locale: " + slotNf["@@locale"] + "/" + slotNf.format(1234.5) + "/" + slotNf.resolvedOptions().locale);
console.log("nf @@minimumFractionDigits: " + new Intl.NumberFormat("en")["@@minimumFractionDigits"] + "/" + new Intl.NumberFormat("en").resolvedOptions().minimumFractionDigits);
const slotLocale = new Intl.Locale("en-US");
slotLocale["@@baseName"] = "xx";
console.log("locale user @@baseName: " + slotLocale["@@baseName"] + "/" + slotLocale.baseName);
const slotHeaders = new Headers([["x-a", "1"]]);
slotHeaders["@@headerEntries"] = 9;
console.log("headers user: " + slotHeaders["@@headerEntries"] + "/" + slotHeaders.get("x-a"));
console.log("reflect ownKeys set: " + JSON.stringify(Reflect.ownKeys(new Set())));
console.log("reflect ownKeys nf: " + JSON.stringify(Reflect.ownKeys(new Intl.NumberFormat("en"))));
console.log("clone set: " + [...structuredClone(new Set([1, 2]))].join(","));
console.log("clone date: " + structuredClone(new Date(123)).getTime());
console.log("clone map: " + [...structuredClone(new Map([["a", 1]]))].map(e => e.join("=")).join(","));
