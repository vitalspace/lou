interface Point { x: number; y: number; }
type Pair<T> = [T, T];
type Maybe<T> = T | null;
declare const ignored: string;
namespace Helpers {
  export const answer: number = 42;
}
function identity<T>(value: T): T { return value; }
const id = identity<number>(7);
const arrow = (x: number): number => x * 2;
const values: number[] = [1, 2, 3];
const maybe: Maybe<number> = null;
const point = { x: 1, y: 2 } as const;
const satisfied = { x: 3, y: 4 } satisfies Point;
const definite = point!.x;
class Box<T> implements Point {
  public x: number;
  private y: number;
  constructor(x: number, y: number) { this.x = x; this.y = y; }
  sum(): number { return this.x + this.y; }
}
console.log(id, arrow(4), values.length, maybe);
console.log(satisfied.x + definite, new Box<number>(2, 5).sum());
console.log('done');
