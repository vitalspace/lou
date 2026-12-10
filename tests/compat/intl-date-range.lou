// DateTimeFormat.formatRange uses CLDR range patterns (via ICU
// UDateIntervalFormat): shared fields are emitted once with
// source "shared", differing fields appear in both ranges.
const jan1 = new Date(Date.UTC(1970, 0, 1));
const jan2 = new Date(Date.UTC(1970, 0, 2));
const feb1 = new Date(Date.UTC(1970, 1, 1));
const jan1_1971 = new Date(Date.UTC(1971, 0, 1));

const long = new Intl.DateTimeFormat("en-US", { dateStyle: "long", timeZone: "UTC" });
console.log("long same month: " + long.formatRange(jan1, jan2));
console.log("long diff month: " + long.formatRange(jan1, feb1));
console.log("long diff year: " + long.formatRange(jan1, jan1_1971));
console.log("long same parts: " + JSON.stringify(long.formatRangeToParts(jan1, jan2)));
console.log("long diff parts: " + JSON.stringify(long.formatRangeToParts(jan1, feb1)));
console.log("long same instant: " + JSON.stringify(long.formatRangeToParts(jan1, jan1)));

const medium = new Intl.DateTimeFormat("en-US", { dateStyle: "medium", timeZone: "UTC" });
console.log("medium same month: " + medium.formatRange(jan1, jan2));
console.log("medium same parts: " + JSON.stringify(medium.formatRangeToParts(jan1, jan2)));

const shortEn = new Intl.DateTimeFormat("en-US", { dateStyle: "short", timeZone: "UTC" });
console.log("short same: " + shortEn.formatRange(jan1, jan2));

const shortDe = new Intl.DateTimeFormat("de-DE", { dateStyle: "short", timeZone: "UTC" });
console.log("de short: " + shortDe.formatRange(jan1, jan2));
console.log("de parts: " + JSON.stringify(shortDe.formatRangeToParts(jan1, jan2)));

const time = new Intl.DateTimeFormat("en-US", { timeStyle: "short", timeZone: "UTC" });
const t11 = new Date(Date.UTC(1970, 0, 1, 11, 0));
const t13 = new Date(Date.UTC(1970, 0, 1, 13, 0));
console.log("time: " + time.formatRange(t11, t13));
console.log("time parts: " + JSON.stringify(time.formatRangeToParts(t11, t13)));
console.log("time reversed: " + time.formatRange(t13, t11));

const comps = new Intl.DateTimeFormat("en-US", { year: "numeric", month: "long", day: "numeric", timeZone: "UTC" });
console.log("components same month: " + comps.formatRange(jan1, jan2));
console.log("components parts: " + JSON.stringify(comps.formatRangeToParts(jan1, jan2)));
