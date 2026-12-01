import twice, { add } from './lib/support.ts';
import type { Point } from './lib/support.ts';
const p: Point = { x: 1, y: 2 };
console.log(add(p.x, p.y), twice(3));
