# Builtins completion (modern ECMAScript)

## status
🟡 PARCIAL (2026-12-02) — `Array.fromAsync`, `Intl.PluralRules`/`Segmenter`,
`Number.prototype.toLocaleString`, typed arrays genéricos, `Float16Array`,
hex/base64, `ArrayBuffer` resizable, `DataView` completo, `Atomics`,
`structuredClone` con transferencia y `toLocaleString` con locale están
listos. Las instancias de `Set`, `Map`, `Date`, `Error` y `Promise` ya enlazan
su `[[Prototype]]` real, `RegExp` resuelve a `RegExp.prototype`,
`TypeError.prototype` encadena a `Error.prototype` y `Object.setPrototypeOf(fn,
null)` ya oculta `call`/`apply`/`bind` (fixture `builtin-prototype-links`).
Los wrappers de `Boolean`/`Number`/`String` ahora son objetos reales con su
prototype (antes `new Number(1)` devolvía el primitivo) y `Proxy` reenvía
`[[GetPrototypeOf]]`. `Set`, `Map`, wrappers, Intl, web y Temporal ya despachan por
prototype (`size` es accessor) y se eliminó el fallback genérico de despacho
por tag. Quedan detalles de Intl/GC y la limpieza de tags internos.

## Problema

Las builtins actuales cubren un subconjunto, pero faltan APIs estándar y
semántica de borde. No se trata de agregar todo de golpe: hay un primer bloque
de métodos de alto uso que se puede cerrar con tests concretos.

## Baseline confirmado

| API | Lou | Node |
|---|---|---|
| `typeof Function` | `function` | `function` |
| `typeof Array.of` | `function` | `function` |
| `typeof Array.fromAsync` | `function` | `function` |
| `typeof Intl.PluralRules` | `function` | `function` |
| `typeof Intl.Segmenter` | `function` | `function` |
| `(1234.5).toLocaleString("en-US")` | `1,234.5` | `1,234.5` |

Ver `tests/compat/array-from-async.lou` e `intl-expanded.lou`.
| `typeof Symbol.for` | `function` | `function` |
| `typeof Symbol.keyFor` | `function` | `function` |
| `Set.prototype.union` | `function` | `function` |
| `typeof Object.getPrototypeOf` | `function` | `function` |
| `typeof Object.defineProperties` | `function` | `function` |
| `typeof Promise.try` | `function` | `function` |
| `typeof String.raw` | `function` | `function` |
| `Number.prototype.toLocaleString` | `function` | `function` |
| `Intl.PluralRules` | `function` | `function` |
| `Intl.Segmenter` | `function` | `function` |

## Bloques de trabajo

### A. Statics fáciles (sin rediseño)
- ✅ `Array.of` y `Array.fromAsync` (fixture `array-from-async`).
- ✅ `String.raw` con template objects de tagged templates y `.raw`.
- ✅ `Symbol.for`, `Symbol.keyFor`, registro global, símbolos well-known y
  `Symbol.prototype.toString/valueOf` (fixture `symbols`).
- ✅ `Promise.try`.
- ✅ `RegExp.escape` (ES2025), con escapes hex para el primer carácter alfanumérico, sintaxis, `/` y whitespace.
- ✅ `Number.prototype.toLocaleString` (delega en la negociación de locale de `Intl`).

### B. Colecciones
- ✅ `Set.prototype.union`, `intersection`, `difference`, `symmetricDifference`,
  `isSubsetOf`, `isSupersetOf`, `isDisjointFrom`, con `SameValueZero` y
  set-like objects (`size`/`has`/`keys`).
- ✅ `WeakMap`/`WeakSet`: claves válidas (objetos y symbols no registrados), rechazo de primitives/entradas inválidas, iteración y `size` ausentes. La semántica de GC no es verificable con el modelo actual de arena sin GC trazador: las entradas viven mientras viva el entorno.
- ✅ `Map.groupBy` y `Map.prototype.getOrInsert` (ES2026; unit test, Node 25
  todavía no lo expone para comparar).

### C. Objetos y funciones
- Depende de `object-model-and-functions.md`: `Object.getPrototypeOf`,
  `defineProperties`, descriptores, `Function`.
- ✅ `Object.groupBy`/`Map.groupBy` con coerción `ToPropertyKey` (numbers, booleans, null, undefined y symbols) y claves arbitrarias en Map.
- ✅ `Function.prototype.name`/`length` (incluidas funciones `bind`eadas y
  arrows anónimas) y `toString` con representación estable (`function () {
  [native code] }`); la reconstrucción del source exacto queda fuera de alcance.

### D. Arrays y strings
- ✅ Holes/elisión, `thisArg`, métodos que mutan vs copian y métodos genéricos
  de solo lectura sobre array-likes/strings cubiertos por `builtins-arrays`.
  Species completo para subclases de `Array` (fixture `array-subclass`):
  `class X extends Array`, `X[Symbol.species]`, y `map`/`filter`/`slice`/
  `concat` construyen resultados con el constructor de la subclase; los
  métodos by-copy (`toReversed`, `toSorted`, `toSpliced`, `with`) devuelven
  `Array` como manda la spec.
- ✅ `String.prototype.toLocaleLowerCase/UpperCase` con ICU validados por
  locale (`tr`, `de`, `el`) en el fixture `string-icu`.
- ✅ `String.prototype.localeCompare` con locale, `sensitivity`, `numeric` e `ignorePunctuation` (fixture `locale-compare`).
- ✅ Tagged templates y template objects (segmentos `raw`), incluida la caché
  por sitio y los descriptores congelados (fixture `tagged-template-cache`).

### E. Typed arrays, ArrayBuffer y structuredClone
- ✅ `%TypedArray%.prototype`: `findLast`, `findLastIndex`, `lastIndexOf`,
  `toReversed`, `toSorted`, `with` y `toLocaleString` (separador por defecto).
- ✅ `toLocaleString` de typed arrays negocia locale con `Intl` (`en-US`, `de-DE`, `fr-FR`) y agrupa enteros con separadores del locale.
- ✅ `Uint8Array` `toHex`/`fromHex`/`setFromHex` y `toBase64`/`fromBase64`/`setFromBase64` (ES2025), con alfabetos, padding y `lastChunkHandling`.
- ✅ `Float16Array` (ES2025) y `DataView.prototype.getFloat16`/`setFloat16`, con `BYTES_PER_ELEMENT` en los prototipos.
- ✅ `ArrayBuffer.prototype.transfer`/`transferToFixedLength`, `detached`, `resizable` (false), `maxByteLength` y `resize` (TypeError en buffers fijos).
- ✅ `Atomics` (load/store/add/sub/and/or/xor/exchange/compareExchange/isLockFree/notify/pause, `wait` no bloqueante y soporte BigInt64/BigUint64) y `SharedArrayBuffer.prototype.slice` llamable. `wait` con timeout y `waitAsync` con timers reales del event loop. Sin workers, `wait` sin timeout devuelve `timed-out` en vez de colgarse.
- ✅ `ArrayBuffer` resizable real (`maxByteLength`, `resize`, vistas length-tracking y transferencia que preserva resizability) y `DataView` completo (todos los tipos, tracking y buffer detachado).
- ✅ `structuredClone`: transferencia de `ArrayBuffer`, detach de las vistas, duplicados, buffers detachados y errores de tipo.

## Estrategia

1. Un fixture por bloque, comparado con Node, no un test gigante.
2. Empezar por A (bajo riesgo), luego B, luego C con el modelo de objetos.
3. No declarar "soportado" un método si no respeta `length`/`name` y errores.
4. Medir con Test262 cuando el harness exista.

## Tests

- ✅ `tests/compat/es2025-builtins.js` / `.lou` cubre statics y `Set`.
- ✅ `tests/compat/builtins-arrays.js` / `.lou`.
- ✅ `tests/compat/builtins-typedarrays.js` / `.lou`.
- ✅ `tests/compat/typed-array-copy-methods.js` / `.lou` cubre `findLast`,
  `findLastIndex`, `lastIndexOf`, `toReversed`, `toSorted`, `with` y
  `toLocaleString`.
- ✅ `tests/compat/builtin-prototype-links.js` / `.lou` cubre la matriz de
  `Object.getPrototypeOf` para arrays, sets, maps, typed arrays, Date, RegExp,
  errores y promesas, métodos first-class vía `call`, y el efecto de
  `Object.setPrototypeOf` sobre arrays y funciones.
- Unit tests por builtin en `src/builtins/`.

## Criterio de aceptación

- Todos los probes del baseline devuelven `function`/comportamiento Node.
- Los fixtures nuevos pasan con `PASS=... FAIL=0 SKIP=0`.
- Sin regresiones en los fixtures existentes.

## Archivos de referencia

- `src/builtins/array/`, `object/`, `set/`, `map/`, `symbol/`, `promise/`.
- `src/builtins/typedarray.zig`, `src/builtins/structuredClone.zig`.
- `src/builtins/builtins.zig` — registro de globals.