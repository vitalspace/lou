// Intl constructors are real constructors: instances link to their
// prototype, constructors expose name/length/.prototype, instances
// report Intl.* tags and hide their internal option slots.
const ctors = [
  ["NumberFormat", Intl.NumberFormat],
  ["DateTimeFormat", Intl.DateTimeFormat],
  ["Collator", Intl.Collator],
  ["PluralRules", Intl.PluralRules],
  ["Segmenter", Intl.Segmenter],
  ["RelativeTimeFormat", Intl.RelativeTimeFormat],
  ["ListFormat", Intl.ListFormat],
  ["DisplayNames", Intl.DisplayNames],
  ["Locale", Intl.Locale],
];
for (let i = 0; i < ctors.length; i++) {
  console.log(ctors[i][0] + ": proto=" + typeof ctors[i][1].prototype + " name=" + ctors[i][1].name + " length=" + ctors[i][1].length);
}
console.log("nf proto link: " + (Object.getPrototypeOf(new Intl.NumberFormat("en")) === Intl.NumberFormat.prototype));
console.log("dtf proto link: " + (Object.getPrototypeOf(new Intl.DateTimeFormat("en")) === Intl.DateTimeFormat.prototype));
console.log("segment count: " + [...new Intl.Segmenter("en").segment("ab")].length);
console.log("nf resolvedOptions typeof: " + typeof Intl.NumberFormat.prototype.resolvedOptions);
console.log("nf resolvedOptions name/length: " + Intl.NumberFormat.prototype.resolvedOptions.name + "/" + Intl.NumberFormat.prototype.resolvedOptions.length);
console.log("nf instance formatRange typeof: " + typeof new Intl.NumberFormat("en").formatRange);
console.log("displaynames length: " + Intl.DisplayNames.length);
console.log("locale length: " + Intl.Locale.length);
console.log("getCanonicalLocales name/length: " + Intl.getCanonicalLocales.name + "/" + Intl.getCanonicalLocales.length);
console.log("Intl tag: " + Intl[Symbol.toStringTag]);
console.log("nf tag: " + Object.prototype.toString.call(new Intl.NumberFormat("en")));
console.log("dtf tag: " + Object.prototype.toString.call(new Intl.DateTimeFormat("en")));
console.log("collator tag: " + Object.prototype.toString.call(new Intl.Collator("en")));
console.log("plural tag: " + Object.prototype.toString.call(new Intl.PluralRules("en")));
console.log("segmenter tag: " + Object.prototype.toString.call(new Intl.Segmenter("en")));
console.log("list tag: " + Object.prototype.toString.call(new Intl.ListFormat("en")));
console.log("relative tag: " + Object.prototype.toString.call(new Intl.RelativeTimeFormat("en")));
console.log("display tag: " + Object.prototype.toString.call(new Intl.DisplayNames("en", { type: "region" })));
console.log("locale tag: " + Object.prototype.toString.call(new Intl.Locale("en")));
console.log("nf proto tag: " + Intl.NumberFormat.prototype[Symbol.toStringTag]);
console.log("nf keys: " + JSON.stringify(Object.keys(new Intl.NumberFormat("en"))));
console.log("dtf keys: " + JSON.stringify(Object.keys(new Intl.DateTimeFormat("en"))));
console.log("set keys: " + JSON.stringify(Object.keys(new Set([1]))));
console.log("map keys: " + JSON.stringify(Object.keys(new Map([["a", 1]]))));
console.log("date keys: " + JSON.stringify(Object.keys(new Date(0))));
console.log("set json: " + JSON.stringify(new Set([1])));
console.log("collator resolved: " + JSON.stringify(new Intl.Collator("en").resolvedOptions()));
console.log("collator resolved opts: " + JSON.stringify(new Intl.Collator("en", { usage: "search", sensitivity: "base", numeric: true, ignorePunctuation: true, caseFirst: "upper" }).resolvedOptions()));

// Locale unicode extension handling.
const loc = new Intl.Locale("en-US-u-ca-gregory-nu-latn");
console.log("locale: " + loc.baseName + "|" + loc.language + "|" + loc.region + "|" + loc.calendar + "|" + loc.numberingSystem);
console.log("locale toString: " + loc.toString());
console.log("locale hc: " + new Intl.Locale("en-u-hc-h23").hourCycle + "|" + new Intl.Locale("en-u-hc-h23").toString());
console.log("locale calendars: " + JSON.stringify(new Intl.Locale("en").getCalendars()));
console.log("locale calendars th: " + JSON.stringify(new Intl.Locale("th-TH").getCalendars()));
console.log("locale calendars ca: " + JSON.stringify(new Intl.Locale("en-u-ca-buddhist").getCalendars()));
console.log("weekinfo en: " + JSON.stringify(new Intl.Locale("en").getWeekInfo()));
console.log("weekinfo en-GB: " + JSON.stringify(new Intl.Locale("en-GB").getWeekInfo()));
console.log("weekinfo de: " + JSON.stringify(new Intl.Locale("de").getWeekInfo()));
console.log("weekinfo ar-EG: " + JSON.stringify(new Intl.Locale("ar-EG").getWeekInfo()));

// Canonicalization errors carry the offending input.
try { Intl.getCanonicalLocales(["i-notexist"]); } catch (e) { console.log("canonical err: " + e.name + ": " + e.message); }
try { Intl.supportedValuesOf("bogus"); } catch (e) { console.log("supported err: " + e.name + ": " + e.message); }
console.log("canonical: " + JSON.stringify(Intl.getCanonicalLocales(["en-us", "DE"])));

// Constructor lengths and String statics.
console.log("lengths: " + Set.length + "," + Array.length + "," + Error.length + "," + Date.length + "," + RegExp.length + "," + AggregateError.length);
console.log("fromCodePoint: " + String.fromCodePoint(0x1F600) + " " + String.fromCodePoint(65, 66));
console.log("fromCharCode: " + String.fromCharCode(72, 105));
console.log("fromCodePoint len/name: " + String.fromCodePoint.length + "/" + String.fromCodePoint.name);
try { String.fromCodePoint(0x110000); } catch (e) { console.log("fromCodePoint err: " + e.name + ": " + e.message); }
try { String.fromCodePoint(65.5); } catch (e) { console.log("fromCodePoint frac err: " + e.name + ": " + e.message); }
