// Intl.NumberFormat via ICU: decimal/currency/percent/unit,
// compact/scientific notation, grouping, parts and resolvedOptions vs Node.

function show(l,f){ try{console.log(l,f());}catch(e){console.log(l,"THROW",e.name);} }
show("dec", () => new Intl.NumberFormat("en-US").format(1234.567));
show("dec2", () => new Intl.NumberFormat("en-US",{minimumFractionDigits:2}).format(1234.5));
show("cur", () => new Intl.NumberFormat("en-US",{style:"currency",currency:"USD"}).format(1234.5));
show("cur-eur-de", () => new Intl.NumberFormat("de-DE",{style:"currency",currency:"EUR"}).format(1234.5));
show("cur-narrow", () => new Intl.NumberFormat("en-US",{style:"currency",currency:"USD",currencyDisplay:"narrowSymbol"}).format(1234.5));
show("cur-code", () => new Intl.NumberFormat("en-US",{style:"currency",currency:"USD",currencyDisplay:"code"}).format(1234.5));
show("pct", () => new Intl.NumberFormat("en-US",{style:"percent"}).format(0.756));
show("unit", () => new Intl.NumberFormat("en-US",{style:"unit",unit:"meter"}).format(1234.5));
show("unit-km", () => new Intl.NumberFormat("en",{style:"unit",unit:"kilometer",unitDisplay:"narrow"}).format(3));
show("compact", () => new Intl.NumberFormat("en-US",{notation:"compact"}).format(1234567));
show("compact-short", () => new Intl.NumberFormat("en-US",{notation:"compact",compactDisplay:"short"}).format(1234567));
show("sci", () => new Intl.NumberFormat("en-US",{notation:"scientific"}).format(12345));
show("eng", () => new Intl.NumberFormat("en-US",{notation:"engineering"}).format(12345));
show("group-false", () => new Intl.NumberFormat("en-US",{useGrouping:false}).format(1234567));
show("mindig", () => new Intl.NumberFormat("en-US",{minimumIntegerDigits:3}).format(5));
show("res", () => JSON.stringify(new Intl.NumberFormat("en-US",{style:"currency",currency:"USD"}).resolvedOptions()));
show("res-dec", () => JSON.stringify(new Intl.NumberFormat("en-US").resolvedOptions()));
show("parts", () => JSON.stringify(new Intl.NumberFormat("en-US",{style:"currency",currency:"USD"}).formatToParts(1234.5)));
show("parts-pct", () => JSON.stringify(new Intl.NumberFormat("en-US",{style:"percent"}).formatToParts(0.5)));
show("badcur", () => new Intl.NumberFormat("en",{style:"currency",currency:"XXX"}).format(1));
show("nocur", () => new Intl.NumberFormat("en",{style:"currency"}));
show("badunit", () => new Intl.NumberFormat("en",{style:"unit",unit:"bogus"}));
show("neg-cur", () => new Intl.NumberFormat("en-US",{style:"currency",currency:"USD"}).format(-5));
show("sign", () => new Intl.NumberFormat("en-US",{signDisplay:"always"}).format(5));
show("round", () => new Intl.NumberFormat("en-US",{maximumFractionDigits:2}).format(1.005));
