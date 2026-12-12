// Intl.DurationFormat, supportedLocalesOf and Intl.Locale data getters.
const df = new Intl.DurationFormat("en");
console.log("short: " + df.format({ hours: 1, minutes: 2, seconds: 3 }));
console.log("plural: " + df.format({ years: 2, months: 2, weeks: 2, hours: 2, milliseconds: 2, microseconds: 2, nanoseconds: 2 }));
console.log("long: " + new Intl.DurationFormat("en", { style: "long" }).format({ years: 1, days: 2, hours: 1, minutes: 2, seconds: 3, milliseconds: 4 }));
console.log("narrow: " + new Intl.DurationFormat("en", { style: "narrow" }).format({ years: 1, days: 2, hours: 1, minutes: 2, seconds: 3, milliseconds: 4 }));
console.log("de long: " + new Intl.DurationFormat("de", { style: "long" }).format({ years: 1, days: 2, hours: 1, minutes: 2, seconds: 3, milliseconds: 4 }));
console.log("de short: " + new Intl.DurationFormat("de").format({ years: 2, months: 2, weeks: 2, days: 2, seconds: 2, milliseconds: 2 }));
console.log("negative: " + df.format({ hours: -1, minutes: -2 }));
console.log("zeros: '" + df.format({ days: 0, hours: 0 }) + "' skip: '" + df.format({ hours: 0, days: 1 }) + "'");
console.log("always: " + new Intl.DurationFormat("en", { style: "short", hoursDisplay: "always" }).format({ minutes: 2 }));
console.log("grouped: " + df.format({ hours: 1000 }));
console.log("arab digits: " + new Intl.DurationFormat("en", { numberingSystem: "arab" }).format({ hours: 1 }));
try { df.format({}); } catch (e) { console.log("empty: " + e.name); }
try { df.format({ hours: 1, minutes: -2 }); } catch (e) { console.log("mixed sign: " + e.name); }
try { df.format({ hours: 1.5 }); } catch (e) { console.log("fractional: " + e.name); }
try { df.format(5); } catch (e) { console.log("non-object: " + e.name); }
try { new Intl.DurationFormat("en", { style: "bogus" }); } catch (e) { console.log("bad style: " + e.name); }
console.log("string num: " + df.format({ hours: "2" }));
console.log("parts: " + JSON.stringify(df.formatToParts({ hours: 1000 })));
console.log("parts narrow: " + JSON.stringify(new Intl.DurationFormat("en", { style: "narrow" }).formatToParts({ hours: 1, minutes: 2 })));
console.log("resolved: " + JSON.stringify(new Intl.DurationFormat("en", { style: "long", hoursDisplay: "always" }).resolvedOptions()));
console.log("ctor: " + Intl.DurationFormat.name + "/" + Intl.DurationFormat.length + " tag: " + Object.prototype.toString.call(df));

console.log("slOf: " + JSON.stringify(Intl.NumberFormat.supportedLocalesOf(["en", "xx-YY", "de"])) + " " +
  JSON.stringify(Intl.Collator.supportedLocalesOf("en")) + " " +
  JSON.stringify(Intl.Segmenter.supportedLocalesOf(["fr", "zz"])) + " " +
  JSON.stringify(Intl.DurationFormat.supportedLocalesOf(["en-US", "xx"])) + " " +
  JSON.stringify(Intl.NumberFormat.supportedLocalesOf(new Intl.Locale("de-DE"))));
console.log("locale collations: " + JSON.stringify(new Intl.Locale("en").getCollations()) + " " + JSON.stringify(new Intl.Locale("de").getCollations()));
console.log("locale hourCycles: " + JSON.stringify(new Intl.Locale("en-US").getHourCycles()) + " " + JSON.stringify(new Intl.Locale("en-GB").getHourCycles()) + " " + JSON.stringify(new Intl.Locale("en-u-hc-h23").getHourCycles()));
console.log("locale numbering: " + JSON.stringify(new Intl.Locale("ar-EG").getNumberingSystems()) + " " + JSON.stringify(new Intl.Locale("fa").getNumberingSystems()) + " " + JSON.stringify(new Intl.Locale("en").getNumberingSystems()));
console.log("locale tz: " + JSON.stringify(new Intl.Locale("en-DE").getTimeZones()) + " countUS=" + new Intl.Locale("en-US").getTimeZones().length + " none=" + new Intl.Locale("en").getTimeZones());
console.log("locale textinfo: " + new Intl.Locale("en").getTextInfo().direction + "/" + new Intl.Locale("ar-EG").getTextInfo().direction + "/" + new Intl.Locale("he").getTextInfo().direction);
