exports.double = (n) => n * 2;
exports.moduleFile = __filename;
exports.nested = function () { return require("./nested").value; };