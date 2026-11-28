function sloppyAssign() { implicitGlobal = 41; return implicitGlobal + 1; }
console.log(sloppyAssign(), globalThis.implicitGlobal);
