outer: for (let i = 0; i < 3; i++) {
  for (let j = 0; j < 3; j++) {
    if (j === 1) break outer;
    console.log(i, j);
  }
}
outer2: for (let i = 0; i < 3; i++) {
  if (i === 1) continue outer2;
  console.log('c', i);
}
let total = 0;
block: {
  total += 1;
  if (total === 1) break block;
  total += 100;
}
console.log('total', total);
