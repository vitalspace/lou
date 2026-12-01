import { bValue, callA } from './b.js';
export function aValue() { return 'a'; }
export const b = bValue;
console.log('a', b, callA());
