console.log('sync');
process.nextTick(() => console.log('nextTick'));
Promise.resolve().then(() => console.log('promise'));
queueMicrotask(() => console.log('microtask'));
setImmediate(() => {
  console.log('immediate');
  process.nextTick(() => console.log('immediate nextTick'));
  Promise.resolve().then(() => console.log('immediate promise'));
});
setTimeout(() => {
  console.log('timeout');
  process.nextTick(() => console.log('timeout nextTick'));
  Promise.resolve().then(() => console.log('timeout promise'));
}, 20);
