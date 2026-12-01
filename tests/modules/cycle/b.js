import { aValue } from './a.js';
export const bValue = 'b';
export function callA() { return aValue(); }
console.log('b', aValue());
