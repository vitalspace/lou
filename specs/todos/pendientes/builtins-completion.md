# Builtins completion (modern ECMAScript)

## status
🟡 PARCIAL (2026-12-11) — auditoría completa de `length`/`name` contra Node
cerrada (tabla central `builtinMethodLength`/`builtinFunctionLength` en
`src/types/types.zig`, cableada en los tres sitios de creación de stubs;
`Object.prototype` stubs con metadatos, helpers `call`/`apply`/`bind` con
`name`/`length`, funciones globales host (`parseInt`, `structuredClone`, …)
con `name`/`length`, `Symbol` y `Function.prototype` con metadatos;
fixture `builtin-lengths`). Métodos que faltaban implementados:
`String.prototype` HTML wrappers (Annex B) y alias `trimLeft`/`trimRight`,
`Date.prototype.toUTCString`/`toGMTString` (mismo objeto de función),
`getYear`/`setYear`, `Object.prototype.isPrototypeOf`/`__defineGetter__`/
`__defineSetter__`/`__lookupGetter__`/`__lookupSetter__`/`toLocaleString`
y accesor `__proto__`, `Array.prototype.toLocaleString` (locales reenviados
a cada elemento), `@@isConcatSpreadable` en `concat` (con props-símbolo en
extras de arrays), `Proxy.revocable` (con guarda de revocación en traps),
`JSON.rawJSON`/`isRawJSON`, `Math.f16round`, `SharedArrayBuffer.prototype.grow`
(+ opciones `maxByteLength` en su constructor), `RegExp.prototype.compile`,
`Error.captureStackTrace`/`stackTraceLimit`, `Intl.*.supportedLocalesOf`
con canonicalización y filtro por idioma soportado, getters de datos de
`Intl.Locale` (`getCollations`/`getHourCycles`/`getNumberingSystems`/
`getTimeZones`/`getTextInfo`), `Intl.DurationFormat` completo
(format/formatToParts/resolvedOptions, estilos long/short/narrow en `en`
y `de`, signos, `numberingSystem`), `SuppressedError` y
`AsyncDisposableStack` (con `@@asyncDispose`, `@@dispose` en
`DisposableStack` y accesores `disposed`; fixtures `object-proto-legacy`,
`intl-duration-format`, `suppressed-error`, `missing-statics`). La sonda
directa de autorreferencias (typeof/name/length de ~670 rutas) solo difiere
de Node en artefactos internos de Node (`Error.prepareStackTrace`,
`structuredClone.prototype`), en `Temporal` (extra de Lou, Node lo exige
tras flag) y en la sintaxis permisiva `RegExp.$``/`$'` (Node la rechaza al
parsear; el acceso por corchetes funciona vía las props legacy existentes).

Bloque anterior (2026-12-10): `Array.fromAsync`, `Intl.PluralRules`/`Segmenter`,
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
por tag.

Cierre del bloque Intl/Error (2026-12-10): los constructores Intl
(`NumberFormat`, `DateTimeFormat`, `Collator`, `PluralRules`, `Segmenter`,
`RelativeTimeFormat`, `ListFormat`, `DisplayNames`, `Locale`) tienen
`.prototype` explícito enlazado a las instancias, `name`/`length` correctos
en stubs (tabla `builtinConstructorLength` para constructores `.object`) y
`name` en todos los stubs de métodos. `Intl` expone `@@toStringTag` y las
instancias Intl reportan `[object Intl.*]`. Los slots internos de
Set/Map/Date/Intl/Error (`values`, `entries`, `timestamp_ms`, opciones
resueltas, `name`/`message`/`stack`) ya no son enumerables:
`Object.keys`/`JSON.stringify` no los filtran. `Object.prototype.toString`
resuelve primitivos (`Symbol`/`String`/`Number`/`Boolean`/`BigInt`),
subtipos de typed array y namespaces (`Math`/`JSON`/`Intl`).
`NumberFormat`/`DateTimeFormat.formatRange(+ToParts)` y
`PluralRules.selectRange` están implementados (fixtures
`intl-format-range`, `intl-prototype-links`); `roundingIncrement` se valida
como Node (mantisa {1,2,5,25}×10^k ≤ 5000, solo con `maximumFractionDigits`
0) y se aplica al formatear. `Intl.Collator.resolvedOptions`,
`Intl.Locale` con extensión `-u-ca-/-nu-/-hc-` (propiedades, `toString`,
`getCalendars`, `getWeekInfo` con tabla CLDR verificada),
`String.fromCharCode/fromCodePoint`, `Error` cause/`isError` y
`AggregateError` completos (fixture `error-cause`). Queda un pendiente con
spec propio: la semántica GC real de WeakMap/WeakSet/WeakRef/FinalizationRegistry
(Opción A cerrada: contrato documentado, fixtures no-GC verdes y casos de
recolección marcados `@skip-if-no-gc` en el runner, fixture `weak-gc`
contado `SKIP`; el GC trazador sería un cambio de arquitectura aparte,
[`weak-collections-gc.md`](../../objects/weak-collections-gc.md)). Los
patrones CLDR de rango de fechas y los getters de `format` Intl están
cerrados (`UDateIntervalFormat` de ICU, getters bound de
`format`/`compare`, tabla `pluralranges`, `formatToParts` de
RelativeTimeFormat; fixtures `intl-date-range`, `intl-format-getters`;
[`format-range-patterns.md`](../../intl/format-range-patterns.md)). Los
slots internos migraron a claves `@@`-prefijadas (Set/Map/Weak*/Headers,
Date, opciones Intl con getters de `Intl.Locale`, `Error.name` por
prototipo; fixture `internal-slots`) y la fase 5 los movió a un mapa
`slots` separado de `properties`: primero Set/Map/Weak*/Headers/Date/Intl
y después tags `@@type`/`@@subtype`, maquinaria de stubs, `@@primitive`
de wrappers, Promise, Temporal, iteradores y datos de host
(`structuredClone` clona slots; asignar `set["@@setValues"]` o
`set["@@type"]` ya es propiedad de usuario independiente, verificado
contra Node). Solo quedan en `properties` las claves-símbolo well-known
(`@@iterator`, `@@species`, …) hasta que exista un namespace de símbolos
separado; `@@toStringTag` ya vive en slots y solo se alcanza vía el
símbolo well-known (fallback por origen en el lookup, `in` y Reflect)
([`internal-slots.md`](../../objects/internal-slots.md)). El global
`Iterator` como constructor abstracto quedó cerrado (fixture
`iterator-constructor`): prototipo explícito con `@@toStringTag`,
rechazo en `new`/llamada con los mensajes de Node, subclases
constructibles vía `super()`, `length`/`name` de helpers fijos e
`instanceof Iterator` por cadena de prototipos
([`iterator-global.md`](../../objects/iterator-global.md)).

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
- ✅ `Number.prototype.toLocaleString` (delega en la negociación de locale de `Intl`), con validación de locale (`RangeError` como Node).
- ✅ `Proxy.revocable` con `revoke()` idempotente y traps bloqueados tras revocar.
- ✅ `JSON.rawJSON`/`JSON.isRawJSON` (texto JSON escalar validado como Node; `stringify` emite el texto crudo).
- ✅ `Math.f16round` (round-to-nearest binary16).
- ✅ `Error.captureStackTrace` y `Error.stackTraceLimit` (API Node).
- ✅ Metadatos `name`/`length` de todas las builtins verificados contra Node con la tabla central `builtinMethodLength` (fixture `builtin-lengths`).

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
- ✅ `Object.prototype.isPrototypeOf`, `__defineGetter__`/`__defineSetter__`,
  `__lookupGetter__`/`__lookupSetter__`, `toLocaleString` (delega en el
  `toString` del receptor) y el accesor Annex B `__proto__` (get/set con
  chequeo de ciclos); stubs del prototipo con `name`/`length` (fixture
  `object-proto-legacy`).
- ✅ `Error.prototype.message` (`""` en cada prototipo de error) y
  `SuppressedError` (ES2025: `error`/`suppressed` no enumerables, cadena a
  `Error.prototype`; fixture `suppressed-error`).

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
- ✅ `String.prototype` HTML wrappers Annex B (`anchor`, `big`, `blink`,
  `bold`, `fixed`, `fontcolor`, `fontsize`, `italics`, `link`, `small`,
  `strike`, `sub`, `sup`) con escape de comillas y `RequireObjectCoercible`;
  alias `trimLeft`/`trimRight` (mismo `name` que `trimStart`/`trimEnd`).
- ✅ `Date.prototype.toUTCString`/`toGMTString` (idéntico objeto de función),
  `getYear`/`setYear` legacy (años 0–99 → 1900+).
- ✅ `Array.prototype.toLocaleString(locales, options)` reenviando los
  argumentos a cada elemento y uniendo con `,`; `@@isConcatSpreadable`
  honrado por `concat` (arrays y objetos array-like), con props-símbolo de
  arrays en `extras` (fixture `object-proto-legacy`).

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
- ✅ `SharedArrayBuffer.prototype.grow` y opciones `{maxByteLength}` en el
  constructor (buffers fijos rechazan con el `TypeError` de Node).
- ✅ `RegExp.prototype.compile(pattern, flags)` Annex B (reparseo en sitio,
  `lastIndex` a 0, errores de sintaxis como `SyntaxError`).
- ✅ `Intl.DurationFormat` (format/formatToParts/resolvedOptions;
  long/short/narrow en `en` y `de`, signo único, `numberingSystem` vía ICU),
  `Intl.*.supportedLocalesOf` y getters de `Intl.Locale`
  (`getCollations`/`getHourCycles`/`getNumberingSystems`/`getTimeZones`/
  `getTextInfo`); fixture `intl-duration-format`.
- ✅ `AsyncDisposableStack` (`disposeAsync`/`@@asyncDispose`/`move`/
  `disposed`, promesa rechazada con el primer error o `SuppressedError`
  encadenado) y entradas `@@dispose`/`disposed` de `DisposableStack`;
  fixture `suppressed-error`.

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
- ✅ `tests/compat/intl-prototype-links.js` / `.lou` cubre `.prototype`,
  `name`/`length` y tags de los constructores Intl, slots no enumerables,
  `Collator.resolvedOptions`, extensión `-u-` de `Intl.Locale`
  (`getCalendars`/`getWeekInfo`), errores de canonicalización, lengths de
  constructores y `String.fromCharCode/fromCodePoint`.
- ✅ `tests/compat/intl-format-range.js` / `.lou` cubre
  `formatRange(+ToParts)` de Number/DateTimeFormat, `selectRange` y
  `roundingIncrement`.
- ✅ `tests/compat/error-cause.js` / `.lou` cubre `cause`, `Error.isError` y
  `AggregateError`.
- ✅ `tests/compat/internal-slots.js` / `.lou` cubre slots `@@`-prefijados
  de Set/Map/Date/Intl/Weak*/Headers, `Error.name` por prototipo, getters
  de `Intl.Locale`, el mapa `slots` separado (sin colisión string/slot,
  `structuredClone` con slots) y los tags/`@@primitive`/Promise migrados
  a slots con los protocolos-símbolo intactos.
- ✅ `tests/compat/iterator-constructor.js` / `.lou` cubre el global
  `Iterator` abstracto (prototipo, rechazos, subclases).
- ✅ `tests/compat/intl-date-range.js` / `.lou` cubre rangos de fechas
  CLDR (patterns compartidos, partes `shared`/`startRange`/`endRange`).
- ✅ `tests/compat/intl-format-getters.js` / `.lou` cubre los getters
  bound de `format`/`compare` y `formatRange` como método plano.
- ✅ `tests/compat/builtin-lengths.js` / `.lou` — matriz `typeof`/`name`/
  `length` de statics, métodos de prototipo, métodos de `Object.prototype`,
  helpers `call`/`apply`/`bind` y globales host, verificada contra Node.
- ✅ `tests/compat/object-proto-legacy.js` / `.lou` — `isPrototypeOf`,
  accessors `__define*`/`__lookup*`, `__proto__`, delegación
  `toLocaleString`, `Array.prototype.toLocaleString`, `@@isConcatSpreadable`.
- ✅ `tests/compat/intl-duration-format.js` / `.lou` — `DurationFormat`
  (format/parts/resolvedOptions en `en`/`de`), `supportedLocalesOf` y
  getters de datos de `Intl.Locale`.
- ✅ `tests/compat/suppressed-error.js` / `.lou` — `SuppressedError`,
  `DisposableStack` (`disposed`, `@@dispose`) y `AsyncDisposableStack`.
- ✅ `tests/compat/missing-statics.js` / `.lou` — `Proxy.revocable`,
  `JSON.rawJSON`/`isRawJSON`, `Math.f16round`, `SharedArrayBuffer.grow`,
  `RegExp.prototype.compile`, `Error.captureStackTrace`, wrappers HTML de
  `String` y legados de `Date`.
- ⏭️ `tests/compat/weak-gc.js` / `.lou` — casos de recolección reales,
  declarados `@skip-if-no-gc` (SKIP=1 por diseño hasta que haya GC).
- Unit tests por builtin en `src/builtins/`.

## Criterio de aceptación

- Todos los probes del baseline devuelven `function`/comportamiento Node.
- Los fixtures nuevos pasan con `FAIL=0` y `SKIP=0` salvo el SKIP
  declarado de `weak-gc` (`SKIP=1` por diseño, ver arriba).
- Sin regresiones en los fixtures existentes.

## Archivos de referencia

- `src/builtins/array/`, `object/`, `set/`, `map/`, `symbol/`, `promise/`.
- `src/builtins/typedarray.zig`, `src/builtins/structuredClone.zig`.
- `src/builtins/builtins.zig` — registro de globals.