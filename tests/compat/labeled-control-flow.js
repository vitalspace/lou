var out = [];
outer: for (var i = 0; i < 3; i++) {
  for (var j = 0; j < 3; j++) {
    if (j === 1) continue outer;
    out.push(i + ':' + j);
  }
}
console.log(out.join(','));
function f() {
  let n = 0;
  block: {
    for (let i = 0; i < 5; i++) {
      if (i === 3) break block;
      n++;
    }
  }
  return n;
}
console.log(f());
