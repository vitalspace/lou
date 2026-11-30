var P = Promise;
console.log(String.raw`hello\n${1 + 1}`);
var context;
var obj = { tag: function(strings, value) { context = this; return strings.raw[0] + ":" + value; } };
console.log(obj.tag`raw\n${7}`);
console.log(context === obj);
var seen;
function Ctor() { this.ok = true; }
var tag = function(strings) { seen = strings[0]; return Ctor; };
var instance = new tag`x${1}`;
console.log(instance instanceof Ctor, instance.ok, seen);
var f = String.raw;
console.log(f`a\tb`);
