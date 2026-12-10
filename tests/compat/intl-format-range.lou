// Intl range formatting: NumberFormat/DateTimeFormat formatRange and
// formatRangeToParts, PluralRules.selectRange, roundingIncrement.
const nf = new Intl.NumberFormat("en");
console.log("nf range: " + nf.formatRange(3, 5));
console.log("nf range grouped: " + nf.formatRange(1000, 2000));
console.log("nf range same: " + nf.formatRange(3, 3));
console.log("nf range neg: " + nf.formatRange(-5, 5));
console.log("nf range parts: " + JSON.stringify(nf.formatRangeToParts(3, 5)));
console.log("nf range same parts: " + JSON.stringify(nf.formatRangeToParts(3, 3)));

const currency = new Intl.NumberFormat("en", { style: "currency", currency: "USD" });
console.log("currency range: " + currency.formatRange(3, 5));
console.log("currency range parts: " + JSON.stringify(currency.formatRangeToParts(3, 5)));
console.log("currency range neg parts: " + JSON.stringify(currency.formatRangeToParts(-3, 5)));

const percent = new Intl.NumberFormat("en", { style: "percent" });
console.log("percent range: " + percent.formatRange(0.03, 0.05));
console.log("percent range parts: " + JSON.stringify(percent.formatRangeToParts(0.03, 0.05)));

const unit = new Intl.NumberFormat("en", { style: "unit", unit: "meter" });
console.log("unit range: " + unit.formatRange(3, 5));
console.log("unit range parts: " + JSON.stringify(unit.formatRangeToParts(3, 5)));

try { nf.formatRange(NaN, 1); } catch (e) { console.log("nf range NaN: " + e.name + ": " + e.message); }

const dtfShort = new Intl.DateTimeFormat("en", { timeZone: "UTC", dateStyle: "short" });
console.log("dtf range short: " + dtfShort.formatRange(new Date(0), new Date(86400000)));
console.log("dtf range short parts: " + JSON.stringify(dtfShort.formatRangeToParts(new Date(0), new Date(86400000))));
console.log("dtf range same day: " + dtfShort.formatRange(new Date(0), new Date(0)));

const dtfTime = new Intl.DateTimeFormat("en", { timeZone: "UTC", hour: "numeric", minute: "2-digit" });
console.log("dtf range time: " + dtfTime.formatRange(new Date(0), new Date(3600000)));
console.log("dtf range time parts: " + JSON.stringify(dtfTime.formatRangeToParts(new Date(0), new Date(3600000))));

const dtfMonth = new Intl.DateTimeFormat("en", { timeZone: "UTC", year: "numeric", month: "long" });
console.log("dtf range month same: " + dtfMonth.formatRange(new Date(0), new Date(3600000)));
console.log("dtf range month parts: " + JSON.stringify(dtfMonth.formatRangeToParts(new Date(0), new Date(3600000))));

try { dtfShort.formatRange(new Date(NaN), new Date(0)); } catch (e) { console.log("dtf range invalid: " + e.name + ": " + e.message); }

const prEn = new Intl.PluralRules("en");
console.log("pr en: " + prEn.selectRange(1, 2) + "," + prEn.selectRange(1, 1) + "," + prEn.selectRange(0, 0) + "," + prEn.selectRange(2, 5));
const prRu = new Intl.PluralRules("ru");
console.log("pr ru: " + prRu.selectRange(21, 22) + "," + prRu.selectRange(22, 25) + "," + prRu.selectRange(1, 1) + "," + prRu.selectRange(2, 2));
console.log("pr ru select: " + prRu.select(21) + "," + prRu.select(22) + "," + prRu.select(25) + "," + prRu.select(1.5));
const prAr = new Intl.PluralRules("ar");
console.log("pr ar: " + prAr.selectRange(0, 2) + "," + prAr.selectRange(0, 0));
console.log("pr ar select: " + prAr.select(0) + "," + prAr.select(2) + "," + prAr.select(3) + "," + prAr.select(11));
const prPl = new Intl.PluralRules("pl");
console.log("pr pl: " + prPl.selectRange(2, 5) + "," + prPl.selectRange(1, 1));
try { prEn.selectRange(NaN, 1); } catch (e) { console.log("pr NaN: " + e.name + ": " + e.message); }
console.log("selectRange len/name: " + Intl.PluralRules.prototype.selectRange.length + "/" + Intl.PluralRules.prototype.selectRange.name);

// roundingIncrement: validated like Node and applied at mxfd == 0.
console.log("ri inc10: " + new Intl.NumberFormat("en", { maximumFractionDigits: 0, roundingIncrement: 10 }).format(1234.567));
console.log("ri inc25: " + new Intl.NumberFormat("en", { maximumFractionDigits: 0, roundingIncrement: 25 }).format(1234.567));
console.log("ri inc5 ceil: " + new Intl.NumberFormat("en", { maximumFractionDigits: 0, roundingIncrement: 5, roundingMode: "ceil" }).format(1234.567));
try { new Intl.NumberFormat("en", { maximumFractionDigits: 2, roundingIncrement: 5 }); } catch (e) { console.log("ri mx err: " + e.name + ": " + e.message); }
try { new Intl.NumberFormat("en", { maximumFractionDigits: 0, roundingIncrement: 3 }); } catch (e) { console.log("ri div err: " + e.name + ": " + e.message); }
console.log("ri resolved: " + new Intl.NumberFormat("en", { roundingIncrement: 1 }).resolvedOptions().roundingIncrement);
