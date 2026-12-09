// Intl.DateTimeFormat via ICU: styles, components, time zones,
// hour cycles, formatToParts and resolvedOptions vs Node.

function show(label, fn) { try { console.log(label, fn()); } catch(e){ console.log(label, "THROW", e.name); } }
const d = new Date(Date.UTC(2024, 0, 15, 10, 30, 45, 123));
show("full-long", () => new Intl.DateTimeFormat("en-US", {dateStyle:"full", timeStyle:"long"}).format(d));
show("res-full", () => JSON.stringify(new Intl.DateTimeFormat("en-US", {dateStyle:"full", timeStyle:"long"}).resolvedOptions()));
show("comp", () => new Intl.DateTimeFormat("en-US", {year:"numeric",month:"long",day:"numeric",hour:"numeric",minute:"2-digit"}).format(d));
show("res-comp", () => JSON.stringify(new Intl.DateTimeFormat("en-US", {year:"numeric",month:"long",day:"numeric",hour:"numeric",minute:"2-digit"}).resolvedOptions()));
show("gb-tz", () => new Intl.DateTimeFormat("en-GB", {timeZone:"America/New_York", hour:"numeric", minute:"numeric", timeZoneName:"long"}).format(new Date(Date.UTC(2024,6,15,10,30,45))));
show("gb-res", () => JSON.stringify(new Intl.DateTimeFormat("en-GB", {timeZone:"America/New_York", hour:"numeric", minute:"numeric", timeZoneName:"long"}).resolvedOptions()));
show("parts", () => JSON.stringify(new Intl.DateTimeFormat("en-US",{hour:"numeric",minute:"numeric",second:"numeric",fractionalSecondDigits:2}).formatToParts(d)));
show("short-md", () => new Intl.DateTimeFormat("en-US", {month:"numeric", day:"2-digit", year:"2-digit"}).format(new Date(Date.UTC(2024,0,5))));
show("default", () => new Intl.DateTimeFormat("en-US").format(d));
show("num-now", () => typeof new Intl.DateTimeFormat("en-US").format(0));
show("badtz", () => new Intl.DateTimeFormat("en", {timeZone:"Bogus/Zone"}));
show("badstyle", () => new Intl.DateTimeFormat("en", {dateStyle:"bogus"}));
show("badhc", () => new Intl.DateTimeFormat("en", {hourCycle:"bogus"}));
show("mixed", () => new Intl.DateTimeFormat("en", {dateStyle:"full", year:"numeric"}));
show("hc23", () => new Intl.DateTimeFormat("en-US", {hour:"numeric", minute:"numeric", hourCycle:"h23"}).format(d));
show("h12opt", () => new Intl.DateTimeFormat("en-US", {hour:"numeric", minute:"numeric", hour12:false}).format(d));
show("weekday", () => new Intl.DateTimeFormat("en-US", {weekday:"long", year:"numeric", month:"long", day:"numeric"}).format(d));
show("tzname-short", () => new Intl.DateTimeFormat("en-US", {timeZone:"America/New_York", hour:"numeric", timeZoneName:"short"}).format(d));
show("frac", () => new Intl.DateTimeFormat("en-US", {hour:"numeric", minute:"numeric", second:"numeric", fractionalSecondDigits:3}).format(d));
show("de", () => new Intl.DateTimeFormat("de-DE", {dateStyle:"full"}).format(d));
show("nan", () => new Intl.DateTimeFormat("en-US").format(new Date(NaN)));
