import pkgDefault, { where } from 'pkg-a';
import { sub } from 'pkg-a/sub';
import { feature } from 'pkg-a/feature/x';
import mainValue from 'pkg-main';
import { scoped } from '@scope/pkg';
import { scopedSub } from '@scope/pkg/sub';

console.log(where, pkgDefault, sub, feature, mainValue);
console.log(scoped, scopedSub);

const ns = await import('pkg-a');
console.log(ns.where, ns.default);

try {
  await import('pkg-a/private');
} catch (e) {
  console.log(e.name);
}
