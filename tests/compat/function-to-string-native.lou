// Function.prototype.toString: native forms and non-callable receivers.
function f(a) { return a; }
const b = f.bind(null, 1);
console.log(b.toString());
console.log(Function.prototype.toString.call(Array.prototype.map));
try { Function.prototype.toString.call({}); } catch (e) { console.log("plain: " + e.name); }
try { Function.prototype.toString.call(1); } catch (e) { console.log("number: " + e.name); }
try { Function.prototype.toString.call(null); } catch (e) { console.log("null: " + e.name); }
console.log(Function.prototype.toString.call(new Proxy(f, {})));
