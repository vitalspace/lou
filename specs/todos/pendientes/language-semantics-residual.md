# Language semantics: residuales tras el cierre

## status
🟡 ABIERTO (2026-12-11) — restos de
[`language-semantics.md`](../hechos/language-semantics.md) que quedaron
documentados como diferencias aceptadas al cerrarla. Nada de esto
bloquea los criterios de aceptación originales (strict mode, ASI,
`eval`, `with`/`debugger`, bordes RegExp principales).

## Restos

### Desync VM/evaluator en programas grandes (preexistente)
- Un condicional con efectos en la condición puede evaluarse dos veces
  en chunks compilados.
- Asignaciones tras llamadas se desincronizan en programas grandes
  (tests `exec/S15.10.6.2_A5_*` y `failure-lastindex-set` pasan
  aislados pero fallan con el harness completo; el último daba
  `OutOfMemory` en el runner).
- `RegExp.hasOwnProperty('prototype')` desde un chunk VM compilado
  termina el programa en silencio con rc 0 (ruta `.builtin` sobre
  receptores `.object`); vía `.call` devuelve `false`. Tests Sputnik
  `prototype/S15.10.5.1_A*` afectados.

### Modelo de strings UTF-8 y mitades surrogate
- Buscar desde un `lastIndex` a mitad de un par surrogate redondea al
  final del par (`byteOffsetForCodeUnit` en
  `src/builtins/regex/regexp.zig`): patrones que solo casan la mitad
  baja (`\udf06` con `unicode` inferido por `@@match`/`@@replace`)
  difieren de Node (`Symbol.match/builtin-infer-unicode`,
  `Symbol.replace/coerce-unicode`). El slicing de matches sí
  transcodifica mitades a CESU-8 (`matchSlice`).
- Indexación/slicing de caracteres no-BMP en modo no-unicode sigue
  siendo aproximado (`.length` cuenta code units UTF-16 y `exec`
  convierte índices en la frontera).

### `with` strict TypedArray (1 test)
Espera ReferenceError del paso 3 de SetMutableBinding
(stillExists=false en strict); V8 y Lou lanzan TypeError por la vía
del binding global `NaN` no-escribible
(`set-mutable-binding-binding-deleted-with-typed-array-in-proto-chain-strict-mode`).

### RegExp: modo `v`, propiedades y cross-realm
- Modo `v` (unicodeSets): semántica de property-of-strings en clases
  (`\p{...}` como strings, diferencias/subtracciones de clases) sin
  implementar; `Script_Extensions`/`scx` se trata como `Script`.
- `Emoji`/`Emoji_Presentation`/`Extended_Pictographic` aproximados
  por rangos, no por la tabla exacta de DerivedCoreProperties.
- Cross-realm: 1 test por accessor de `RegExp.prototype`
  (`prototype/*/cross-realm.js`).

### Rendimiento
- Suites generadas de Test262 a timeout de 15s: fallan por lentitud
  (con 300s los muestreos pasan); no es diferencia semántica.
  Sensible a la carga de la máquina (loops `S7.8.5_*` de
  `language/literals/regexp` con 65536 `eval`).

## Referencias
- `specs/todos/hechos/language-semantics.md` — spec cerrada con el
  detalle de implementación y resultados Test262 de cada sesión.
- `src/builtins/regex/regexp.zig`, `src/vm.zig`, `src/evaluator.zig`.
