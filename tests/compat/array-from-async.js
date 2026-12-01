async function main() {
  const a = await Array.fromAsync([1, 2, 3]);
  console.log(a.join(','));
  const b = await Array.fromAsync([Promise.resolve(4), 5]);
  console.log(b.join(','));
  const c = await Array.fromAsync([1, 2, 3], async x => x * 2);
  console.log(c.join(','));
}
main();
