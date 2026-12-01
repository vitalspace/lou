async function main() {
  const blob = new Blob(['hello ', 'world'], { type: 'Text/Plain' });
  console.log(blob.size, blob.type);
  console.log(await blob.text());
  console.log(Array.from(await blob.bytes()).join(','));
  const sliced = blob.slice(0, 5);
  console.log(await sliced.text(), sliced.size, sliced.type);
  const ab = await blob.arrayBuffer();
  console.log(ab.byteLength, Array.from(new Uint8Array(ab)).join(','));
  const file = new File(['abc'], 'x.txt', { type: 'text/plain', lastModified: 123 });
  console.log(file.name, file.size, file.type, file.lastModified, await file.text());
  const fd = new FormData();
  fd.append('a', '1');
  fd.append('a', '2');
  fd.append('b', file);
  console.log(fd.get('a'), fd.getAll('a').join(','), fd.has('b'), fd.has('z'));
  fd.set('a', '9');
  fd.delete('b');
  console.log([...fd.entries()].map(e => e[0] + '=' + (typeof e[1] === 'string' ? e[1] : e[1].name)).join('|'));
  console.log([...fd.keys()].join(','), [...fd.values()].join(','));
}
main();
