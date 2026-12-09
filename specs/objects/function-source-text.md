# Function.prototype.toString y texto fuente

## status

COMPLETADO (2026-12-03) — `Token` lleva `start`/`end` y los nodos de
función/clase registran su span y el source. `Function.prototype.toString`
devuelve el source exacto para `FunctionDeclaration`, arrows, métodos y
accessors de object literals, clases y funciones creadas con `new Function`
(fixture `function-to-string`), y la coerción a string en `+` usa la misma
representación. Para builtins, bound functions, proxies y receptores no
invocables devuelve la forma nativa o lanza `TypeError` (fixture
`function-to-string-native`). Los placeholders de métodos builtin heredan de
`Function.prototype`, así `Array.prototype.map.toString ===
Function.prototype.toString`.

## Problema

ECMAScript exige que `Function.prototype.toString` devuelva el texto fuente
exacto de las funciones definidas en ECMAScript (con reglas de normalización) y
una forma nativa para las implementadas por el host. Lou no conserva el texto
fuente en el AST: los nodos guardan nombres, parámetros y body, pero no el span
original, así que no puede reconstruirlo sin un printer completo (y aun así
perdería comentarios y formato).

## Baseline actual

| Caso | Lou | Node |
|---|---|---|
| `function f(a, b) { return a + b; }.toString()` equivalente | `function () { [native code] }` | el source exacto |
| `(() => 1).toString()` | `function () { [native code] }` | `() => 1` |
| `Array.prototype.map.toString()` | `function () { [native code] }` | `function map() { [native code] }` |
| `Function.prototype.toString.call(1)` | no aplica | lanza `TypeError` |
| `f.bind(null).toString()` | nativo | `function () { [native code] }` |

## Invariantes

- Para funciones de usuario, el resultado es el slice de source desde el inicio
  de la construcción de la función hasta su final, sin ejecutar el código.
- Para builtins del host, `function <name>() { [native code] }` (con el nombre
  cuando existe).
- Las funciones `bind`eadas y los proxies devuelven la forma nativa.
- Llamado sobre un no-callable lanza `TypeError`.
- El valor es un string nuevo (no una vista mutable del source).
- Funciones creadas por `new Function(...)` usan el texto del body armado, no
  un span del archivo.

## Diseño propuesto

### 1. Spans en lexer y parser

- Añadir `start: usize` y `end: usize` (byte offsets en el input) a `Token`.
  Hoy `Token` solo tiene `type`, `literal`, `regex_flags` y `line`; el `literal`
  suele ser un slice del input, pero no cubre whitespace/comentarios.
- El parser registra en los nodos de función/clase el span completo:
  `FunctionDeclaration`, `ArrowFunction`, `GeneratorDeclaration`,
  `ClassDeclaration`/`ClassExpression` y los métodos de clase.
- Los nodos sintéticos (desugaring, `new Function`) llevan `source_text` propio
  o un span `null`.

### 2. Representación

- `Environment` (o el módulo cargado) mantiene el source del archivo; los nodos
  guardan offsets, no copias, para no duplicar memoria.
- `Function.prototype.toString` resuelve el nodo callable, recorta el source y
  devuelve una copia owned registrada en `env.owned_strings`.
- Para `bind`/proxy/stubs builtin: forma nativa.

### 3. Normalización

- Preservar el texto tal cual (incluidos comentarios y saltos) salvo las
  normalizaciones que la spec permite; no reformatear.
- Para métodos de clase, incluir desde el nombre del método hasta el cierre.
- Para funciones declaradas en `eval`/módulos, usar el source de ese programa.

## Fases

1. Añadir offsets a `Token` y span a los nodos de función; sin cambiar output.
2. Implementar `toString` para `FunctionDeclaration` y arrows; fixtures.
3. Clases y métodos; `new Function`.
4. Bound/proxy/builtins nativos; errores con no-callables.
5. Casos de source con comentarios, template literals y regex.

## Matriz de aceptación

| Caso | Resultado |
|---|---|
| `function f(a, b) {}` | source exacto |
| `const g = (x) => x + 1` | `(x) => x + 1` |
| `class C { m() {} }` | source de la clase/método |
| `Array.prototype.map` | `function map() { [native code] }` |
| `f.bind(null)` | forma nativa |
| `new Function("a", "return a + 1")` | `function anonymous(a\n) {\nreturn a + 1\n}` (según spec) |
| `Function.prototype.toString.call(1)` | lanza `TypeError` |
| `toString` de un getter de accessor | source del getter |

## Riesgos

| Riesgo | Mitigación |
|---|---|
| Retener el source de cada módulo para siempre | Offsets sobre el source ya cargado; no duplicar |
| Nodos desugarizados sin span | Fallback nativo documentado |
| Diferencias de normalización | Fixture contra Node por caso |
| Romper `toString` de objetos no-función | Mantener el path actual de `Object.prototype.toString` |
| Performance | Solo se recorta al invocar `toString` |

## Archivos de referencia

- `src/lexer.zig` (`Token`)
- `src/parser.zig` (nodos de función y clase)
- `src/ast.zig` (`FunctionDeclaration`, `ArrowFunction`, `ClassDeclaration`)
- `src/evaluator.zig` (`Function.prototype.toString` en method call y stubs)
- `src/builtins/object/prototype.zig` (stubs de `Function.prototype`)
- `tests/compat/function-constructor.{js,lou}`
