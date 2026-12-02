try { require("./missing"); } catch (e) { console.log(e.name, e.code, Array.isArray(e.requireStack)); }
try { require(1); } catch (e) { console.log(e.name, e.code); }
try { require("./esm.mjs"); } catch (e) { console.log(e.code); }
try { require("esm-pkg"); } catch (e) { console.log(e.code); }
for (let i = 0; i < 2; i++) {
  try { require("./bad"); } catch (e) { console.log(e.message); }
}
console.log(require.cache[require.resolve("./bad")] === undefined);