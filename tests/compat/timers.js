const order = [];
const cancelled = setTimeout(() => order.push('cancelled'), 0);
clearTimeout(cancelled);
setTimeout(() => order.push('timeout'), 2);
let n = 0;
const id = setInterval((label) => {
  order.push(label);
  n++;
  if (n === 2) clearInterval(id);
}, 5, 'tick');
setTimeout(() => {
  order.push('nested');
  setTimeout(() => console.log(order.join(',')), 0);
}, 20);
