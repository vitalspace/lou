import data from './data.json' with { type: 'json' };
console.log(data.answer, data.nested.ok, data.list.length, data.name);
const ns = await import('./data.json', { with: { type: 'json' } });
console.log(ns.default.answer);
console.log(Object.prototype.toString.call(ns));
