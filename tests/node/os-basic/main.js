const os = require("os");
console.log(os.platform());
console.log(os.arch());
console.log(os.EOL.length, os.endianness());
console.log(os.type(), os.release().length > 0);
console.log(os.hostname().length > 0);
console.log(os.homedir().length > 0, os.tmpdir().length > 0);