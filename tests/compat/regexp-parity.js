console.log((/a/gi).toString());
console.log(String(/b/m), '' + /c/y, `/d/u`);
console.log(new RegExp(/foo/gi).flags, new RegExp(/foo/gi, 'm').flags, new RegExp(/foo/gi, undefined).flags);
console.log(/a/ydgims.flags, /a/vgimy.flags);
console.log('hello'.replace(/l/g, function (m) { return m.toUpperCase(); }));
console.log('a1b2'.replace(/([a-z])(\d)/g, function (m, a, b, offset, input) { return b + a + ':' + offset + ':' + input.length; }));
console.log('abc'.replace(/b/, function (m) { return '[' + m + ']'; }));
console.log(('hello'.match(/\B/g) || []).length);
console.log(/(?=(a))\1/.test('a'), /(?<x>a)\k<x>/.test('aa'));
console.log('abc'.replace(/(?<x>b)/, '[$<x>]'));
console.log('ab'.search(/\B/));
console.log('abc'.match(new RegExp('', 'g')).length);
const d = /a(d)?/d.exec('ad');
console.log(d.indices[0].join(','), d.indices[1].join(','));
try {
  Array.from('a'.matchAll(/a/));
  console.log('no throw');
} catch (e) {
  console.log(e.name);
}
console.log(Object.keys(d).join(','));