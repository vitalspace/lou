const path = require("path");
const lib = require("./lib/math");
const data = require("./data.json");
console.log(lib.double(3), data.name, path.basename(require.resolve("./lib/math")));
console.log(lib.moduleFile.endsWith("math.js"), lib.nested());
console.log(require.cache[require.resolve("./lib/math")] !== undefined);