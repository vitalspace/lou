# Language semantics: strict mode, ASI, eval and edges

## status
✅ COMPLETADO (movido a hechos 2026-12-11) — criterios de aceptación
cumplidos y verificados; los restos abiertos viven en
[`language-semantics-residual.md`](../pendientes/language-semantics-residual.md).
🟢 CRITERIOS DE ACEPTACIÓN CUMPLIDOS (verificados 2026-12-10) — strict mode
real en el parser, `with`/`debugger`, ASI restringido en `break`/`continue`,
eval directo vs. indirecto con scope estricto aislado y bordes de RegExp
(unicode, `source`, `lastIndex`, grupos nombrados duplicados, clearing de
capturas por iteración). Test262 corrido con checkout sparse local
(`/tmp/opencode/test262`); ver "Resultados Test262" y "Diferencias aceptadas".
Las tablas Unicode (General_Category, Scripts, case folding y binarias
Alphabetic/Uppercase/Lowercase) se regeneraron con Unicode 17.0.0, la versión
que usan los tests generados de Test262.

Sesión 2026-12-11 (continuación): cerrados `match-indices` (14/14),
`regexp-modifiers` (70/70), `named-groups` (36/36), `lookBehind`
(17/17, con matching reverso real: compilación en forma reversa
`compileNodeRev` + opcodes `_rev` que consumen hacia atrás y
resolución de assertions anidadas dentro del segmento reverso),
`Symbol.matchAll` (26/26: orden de la spec actual sin `IsRegExp`
previo, `fullUnicode` desde el string de flags, construcción vía el
constructor RegExp real para receptores no-RegExp) y
`language/statements/with` 180/181 (Object Environment Record
completo: traps has/get/set de Proxy con secuencias exactas,
`@@unscopables` con [[Get]] real y propagación de errores vía
`throw_hit`, doble HasProperty en Get/SetMutableBinding, claves
Symbol reales en traps, ops `[[GetOwnProperty]]`/`[[DefineOwnProperty]]`
de Proxy y OrdinarySet con receiver de Reflect.set). Queda 1 test de
`with` (variante strict del caso TypedArray: la spec espera
ReferenceError del paso 3 de SetMutableBinding; V8 y Lou lanzan
TypeError por la vía global — divergencia compartida con V8).
Fixes: `let match` no se reconocía como declaración en sloppy (token
`.Match` ausente en `letStatementStartsDeclaration`); las closures sobre
`let` en bloques/flechas capturaban una copia snapshot (`captureEnv`)
— ahora los block envs son heap (`initBlockHeap`) y `captureEnv`
registra la cadena heap ancestro completa (con teardown en orden
inverso de creación y drain con `pop`, más captura del root antes de
cortar `outer` en `deinit`); `for...in`/`delete`/
`propertyIsEnumerable`/`Object.keys` sobre extras de arrays;
`Object.keys` filtra no-enumerables; escapes `\uXXXX`/`\u{...}` en
nombres de grupo y `\k<...>` (ambos modos) con validación ID_Start/
ID_Continue real (tablas generadas por `scripts/gen_id_tables.py`);
prototipo de instancias de subclases de RegExp (`prototype`/
`prototype_set` en `RegExpValue`, dispatch de métodos con precedencia
de la cadena de la subclase sobre el intrinsic en evaluator y VM);
doble `deinit` de extras de arrays registrados en `env.objects`
(`writeIndexed`, `setPropGeneric`); lookbehind con objetivo de fin y
backtracking dentro de la posición de prueba; `.` no-unicode consume
un code unit BMP completo; `^`/`$` multiline con todos los
terminadores de línea y `$` sin `/m` solo al final (sin regla de
terminador final ajena a ES); `\b` con Canonicalize bajo `(?i)` en
modo unicode; clases con ignoreCase prueban candidatos raw/fold/upper
más endpoint-fold (semántica de expansión de `\P{...}` bajo `(?i)`,
con rangos complementados en el parser). Fixture:
`tests/compat/language-semantics-edges.{js,lou}`. Compat total:
206 PASS / 0 FAIL / 1 SKIP (weak-gc por diseño).

## Implementado

- `src/lexer.zig`: token `debugger`.
- `src/parser.zig`: `debugger;` se parsea como no-op; prólogo de directivas
  activa `strict_mode` en script y cuerpos de función; errores tempranos para
  `with`, `delete x`, octales legacy, parámetros duplicados, `eval`/`arguments`
  como binding, parámetro, `catch` o destino de asignación/update; ASI
  restringido en `break`/`continue`.
- `src/evaluator.zig` / `src/vm.zig`: `this` es `undefined` en funciones strict
  (global en sloppy), incluidas llamadas simples; asignación a propiedades no
  escribibles/no extensibles lanza `TypeError` en strict; eval estricto usa su
  propio environment (los `var` no escapan).
- `src/environment.zig`: los `RegExp` creados en scopes internos sobreviven a
  la desaparición del scope.
- `src/types/runtime.zig` y `src/builtins/regex/`: `source` escapado,
  `.`/clases/literales unicode por code point y `String.prototype.split` con
  capturas y casos de cadena vacía.
- `src/evaluator.zig`: coerción a string de `null`/`undefined` (y holes como
  `undefined`) en `+` y `+=`; antes caían en `[object]`.
- Tests: `tests/compat/{strict-mode,strict-assign,asi,eval-scope,with-sem,
  regexp-unicode-edges,regexp-split,string-coercion-null}.{js,lou}` y casos
  unitarios en `src/lexer.zig`/`src/parser.zig`.

## Problema

Lou acepta una parte amplia de la sintaxis y ya cubre strict mode, ASI,
labels y `debugger`; quedan bordes de `with`, `eval` directo/indirecto y
regexp. Test262 los expone.

## Baseline

```js
"use strict";
try { x = 1; } catch (e) { console.log(e.name); } // ReferenceError
const f = () => { return 1 }
console.log(f()); // 1 (ASI)
```

```js
// Node: `with` es keyword; Lou no lo reconoce.
try { eval("with ({ x: 1 }) { x }"); } catch (e) { console.log(e.name); }

// `debugger` debe ser un no-op válido, no una variable indefinida.
debugger;
```

`src/lexer.zig` reconoce `import`, `export`, `await`, `yield`, `static`, pero no
`with` ni `debugger`. Las directivas de string se parsean como expresiones.

## Alcance

### Strict mode
- Directiva `"use strict"` a nivel script/función.
- Errores tempranos: asignación a no declarado, `delete` de variable, parámetros
  duplicados, `with` en strict, octal legacy.
- `this` global debe ser `undefined` en funciones strict.

### ASI y sintaxis
- Casos de `return`/`throw`/`break`/`continue` con salto de línea.
- `++`/`--` antes/después de línea.
- Etiquetas, bloques, `do...while`, `for` con múltiples declaraciones.
- Coma final, elisión, destructuring y parámetros por defecto en todos los bordes.

### eval
- `eval` directo vs indirecto.
- Scope léxico de `var` en eval directo.
- Código inválido debe ser SyntaxError capturable.
- No implementar `eval` como acceso mágico al parser sin aislar el scope.

### with y debugger
- `with` es Annex B/strict-prohibido; si se implementa, respetar la cadena de
  objetos y el modo estricto.
- `debugger` debe ser un no-op válido (sin debugger real en esta fase).

### RegExp
- Cerrar diferencias de la spec: Unicode, lookbehind, backreferences, clases,
  flags y `lastIndex` en operaciones globales/sticky.
- Coordinar con Test262 `language/literals/regexp` y `builtins/RegExp`.

## Estrategia

1. Agregar un modo strict real en `Environment`/evaluator, no solo un flag.
2. Implementar `with` y `debugger` en lexer/parser/evaluator/VM.
3. Usar Test262 para priorizar: no adivinar qué borde falta.
4. Documentar cada diferencia aceptada con un test y una entrada en el spec.

## Tests

- `tests/compat/strict-mode.js` / `.lou` (con `try/catch` para errores).
- `tests/compat/asi.js` / `.lou`.
- `tests/compat/eval-scope.js` / `.lou`.
- Unit tests de lexer/parser para tokens y errores tempranos.
- Tests Test262 de `language/directive-prologue`, `language/statements/with`,
  `language/statements/debugger`, `language/expressions/assignment`.

## Criterio de aceptación

- `"use strict"; x = 1` lanza `ReferenceError` capturable.
- `with` funciona en sloppy y lanza `SyntaxError` en strict.
- `debugger;` no rompe el parser ni la ejecución.
- Los casos ASI acordados coinciden con Node.

## Dependencias

- `test262-harness.md` para medir.
- `object-model-and-functions.md` para `this`, constructores y `this` global.

## Archivos de referencia

- `src/lexer.zig`, `src/parser.zig`, `src/evaluator.zig`, `src/vm.zig`.
- `src/environment.zig` — scopes y modo strict.
- `src/builtins/regex/` — motor RegExp.

## Resultados Test262 (2026-12-10, re-verificado 2026-12-11)

Runner: `scripts/test262.py` contra checkout sparse en `/tmp/opencode/test262`.
Binario ReleaseFast para las suites (el Debug agota el timeout de 15s en loops
largos; son timeouts de rendimiento, no fallos semánticos — verificado
muestreando con timeout de 300s).

- `language/directive-prologue`: 62/62.
- `language/statements/debugger`: 2/2.
- `language/expressions/assignment`: 485/485.
- `language/statements/return`: 16/16 · `throw`: 14/14 · `break`: 20/20 ·
  `continue`: 26/26.
- `language/statements/with`: 180/181 (resta la variante strict del
  caso TypedArray, divergencia compartida con V8; ver diferencias).
- `language/literals/regexp`: 240/240.
- `built-ins/RegExp/named-groups`: 36/36, `match-indices`: 14/14,
  `regexp-modifiers`: 70/70, `lookBehind`: 17/17,
  `Symbol.matchAll`: 26/26 (sesión 2026-12-11).
- `built-ins/RegExp` (sin los directorios `generated`): 1171/1300.
  Por suite: `Symbol.search` 23/23, `test` 45/45, `Symbol.species` 4/4,
  `Symbol.match` 52/53, `Symbol.replace` 69/70, `Symbol.split` 43/44,
  `exec` 73/79, `Symbol.matchAll` 26/26. Clusters restantes: Sputnik raíz
  15, `CharacterClassEscapes` 5 (timeouts), `exec` 6 (desync VM/evaluator
  en programas grandes + modelo surrogate), cross-realm 1 por accessor.
- Generados (`property-escapes/generated`, `unicodeSets/generated`): no se
  corrieron completos (cada test tarda 30–180s en Lou). Muestreo con timeout
  300s y tablas Unicode 17: `Script_-_Arabic`, `Script_-_Greek`,
  `General_Category_-_Letter`, `Alphabetic` pasan; los de property-of-strings
  de `unicodeSets` (modo `v`) fallan (ver diferencias aceptadas).

Suite compat vs Node (`tests/compat/*.js`, salida y exit idénticos):
206 PASS / 0 FAIL / 1 SKIP (`weak-gc`, por diseño sin GC) vía
`zig build test` exit 0 (sesión 2026-12-11; antes 196/202 con fallos
preexistentes en `collections`, `console-inspection`,
`disposable-stack`, `json-parse`, `json-stringify`, `temporal`).

Correcciones del motor RegExp de esta sesión, con probes idénticos a Node:
clearing de capturas internas al inicio de cada iteración (RepeatMatcher);
las iteraciones opcionales que matchean vacío se descartan restaurando las
capturas previas (`/()*/` → grupo `undefined`); `\k<name>` con grupos
nombrados duplicados matchea el grupo que participó; el lexer ya no se
cuelga ante un regex inválido sin terminar (devolvía `InvalidRegex` sin
avanzar y el parser entraba en loop de sincronización).

Implementado además (2026-12-11): almacenamiento de propiedades propias en
valores RegExp (`extras`, con `lastIndex` como valor crudo + `writable`
separado); métodos genéricos completos `@@match`/`@@search`/`@@replace`/
`@@split`/`@@matchAll` con el orden de coerción de la spec (ToString,
`flags`, reads de `global`/`unicode`, Sets de `lastIndex`, RegExpExec,
assembly con length/capturas→index→groups, GetSubstitution completo);
SpeciesConstructor + `Construct` con `this`/`new.target` correctos;
`RegExp[Symbol.species]` (descriptor, name, length, retorno); constructor
desde objetos regexp-like (IsRegExp, short-circuit, source/flags);
`String.prototype.{match,search,replace,replaceAll,split,matchAll}` despachan
por GetMethod al @@ correspondiente; `Object.defineProperty` sobre funciones.
Correcciones destapadas por la auditoría, todas con probes vs Node: flechas
strict no marcaban `env.strict` en el evaluator; dispatch de métodos en
receptores boolean/bigint/símbolo devolvía `undefined` en la ruta evaluator;
`this` perdido en llamadas computadas con receptor literal
(`(/a/)[Symbol.match](s)`); `**` entre enteros devolvía BigInt en el evaluator;
formato de floats grandes desbordaba buffers fijos de 64 bytes en varias rutas
(Number::toString estilo ECMAScript centralizado en `coercion.appendNumber`).

## Diferencias aceptadas

- Bugs preexistentes del compilador VM ajenos a RegExp, visibles en tests
  con harness grande: un condicional con efectos en la condición puede
  evaluarse dos veces en chunks compilados, y la desincronización
  VM/evaluator en programas grandes afecta asignaciones tras llamadas
  (tests `exec/S15.10.6.2_A5_*` y `failure-lastindex-set` pasan aislados).
- `with` strict TypedArray (1 test): espera ReferenceError del paso 3
  de SetMutableBinding (stillExists=false en strict); V8 y Lou lanzan
  TypeError por la vía del binding global `NaN` no-escribible.
- Modelo de strings en bytes UTF-8, mitades surrogate: buscar desde un
  `lastIndex` a mitad de un par surrogate redondea al final del par
  (`byteOffsetForCodeUnit`), así que patrones que solo casan la mitad
  baja (`\udf06` con `unicode` inferido por `@@match`/`@@replace`)
  difieren de Node en 2 tests (`builtin-infer-unicode`,
  `coerce-unicode`); antes de la corrección el segundo colgaba en
  bucle infinito vía AdvanceStringIndex.
- `unscopables-inc-dec` coincide con V8 (2 resoluciones del getter)
  y no con la expectativa del test (1 resolución); Lou sigue la
  semántica de referencia única de la spec en update expressions, por
  lo que el test pasa en Lou aunque difiera de V8.
- Modo `v` (unicodeSets): semántica de property-of-strings en clases
  (`\p{...}` como strings, diferencias de clases) sin implementar;
  `Script_Extensions`/`scx` se trata como `Script`.
- `Emoji`/`Emoji_Presentation`/`Extended_Pictographic` aproximados por
  rangos, no por la tabla exacta de DerivedCoreProperties.
- Cross-realm: 1 test por accessor de `RegExp.prototype`.
- Modelo de strings en bytes UTF-8: `.length` cuenta code units UTF-16 y
  exec convierte índices en la frontera, pero indexación/slicing de
  caracteres no-BMP en modo no-unicode sigue siendo aproximado.
- Suites generadas de Test262 a timeout de 15s: fallan por lentitud
  (con 300s los muestreos pasan); no es diferencia semántica.