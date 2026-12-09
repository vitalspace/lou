# Language semantics: strict mode, ASI, eval and edges

## status
🟢 CRITERIOS DE ACEPTACIÓN CUMPLIDOS (2026-12-02) — strict mode real en el
parser, `with`/`debugger`, ASI restringido en `break`/`continue`, eval directo
vs. indirecto con scope estricto aislado y bordes de RegExp (unicode, `source`,
`split`). Queda pendiente correr Test262 completo (no hay checkout local) y
pulir casos unicode avanzados del motor RegExp (word boundaries y case folding
no-ASCII).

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