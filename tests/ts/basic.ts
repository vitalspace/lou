interface User { name: string; age: number; }
type ID = string | number;
const user: User = { name: 'Ada', age: 36 };
function greet(name: string, times: number = 1): string {
  let out = '';
  for (let i = 0; i < times; i++) out += name;
  return out;
}
const nums: number[] = [1, 2, 3];
const double = (x: number): number => x * 2;
let maybe: string | null = null;
const assertion = 'x' as string;
const bare = 5 as const;
console.log(greet('hi', 2));
console.log(nums.map(double).join(','));
console.log(user.name, maybe, assertion, bare);
class C {
  x: number;
  constructor(y: number) { this.x = y; }
  method(z: number): number { return this.x + z; }
}
console.log(new C(4).method(3));
