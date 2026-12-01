import def, { answer, greet } from './dep.js';
import * as ns from './dep.js';
console.log(def(), answer, greet('x'));
console.log(ns.answer, ns.default());
console.log(Object.prototype.toString.call(ns));
const dynamicNamespace = await import('./dep.js');
console.log(dynamicNamespace.answer);
try { await import('./missing.js'); } catch (e) { console.log(e.message); }
console.log(import.meta.url.endsWith('/main.js'));
