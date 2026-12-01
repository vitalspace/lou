import { value, greet, def, all, answer } from './bridge.js';
console.log(value, answer, greet('y'), def(), all.answer);
console.log(all.default());
