enum Color { Red, Green, Blue }
enum Mixed { A = 5, B, C = "c", D = 10, E }
const enum Dir { Up, Down }
console.log(Color.Red, Color.Green, Color.Blue);
console.log(Color[0], Color[2]);
console.log(Mixed.A, Mixed.B, Mixed.C, Mixed.D, Mixed.E);
console.log(Mixed[5], Mixed[6], Mixed[10], Mixed[11]);
console.log(Dir.Up, Dir.Down);
console.log(typeof Color, Color.Red === 0);
