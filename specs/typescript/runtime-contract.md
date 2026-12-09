# TypeScript: enum, tsconfig y diagnósticos — contrato P0

## status
🟡 PARCIAL — Lou borra anotaciones y ejecuta `.ts` directamente. El checker
es superficial; `enum`, `tsconfig.json` (JSONC + descubrimiento + warnings +
`checkJs`), el rechazo explícito de `.tsx` y `Error.stack` (evaluador) están
implementados. Quedan P1: JSX real, `extends`/`paths` aplicados, VM con
call-site para stacks (hoy línea 0 en frames del VM).

## Objetivo

Que un proyecto TypeScript pequeño pueda ejecutarse con `lou run archivo.ts`
sin sorpresas: enums con semántica de runtime, configuración de proyecto
razonable y errores que apunten al `.ts` original.

## Baseline real

| Caso | Lou | Node/tsc |
|---|---|---|
| anotaciones `: string` | se borran y ejecuta | se borran |
| `enum Color { Red }` | objeto runtime | objeto runtime |
| `tsconfig.json` | se lee (JSONC, descubrimiento, warnings) | configura el proyecto |
| `Error.stack` | string con frames (evaluador; VM línea 0) | string con frames |
| `.tsx` | error explícito, sin parsear JSX | transforma JSX |
| checker | literales y anotaciones simples | type system completo |

El parser reconoce `: tipo`, `as`, `interface`, `type` y los borra. El
`TypeChecker` solo compara literales obvios contra anotaciones primitivas;
los tipos nombrados, genéricos y estructurales se aceptan sin resolver.

## Decisiones de alcance

1. **P0 no implementa un type checker completo**. Se mantiene el checker
   superficial; se documenta qué comprueba y qué no. No se agregan errores
   nuevos que produzcan falsos positivos.
2. **`enum` se ejecuta, no solo se borra**. El parser lo convierte en una
   declaración de runtime; el evaluador la materializa como objeto JS.
3. **`const enum` se comporta como `enum` en P0**. Sin inlineado ni constant
   folding. Es una desviación visible y se documenta.
4. **`tsconfig.json` es configuración de ejecución**, no un proyecto de
   emisión. Lou no genera JS, así que `noEmit`, `sourceMap` y `outDir` no
   producen archivos.
5. **No hay source maps reales**. Como se ejecuta el `.ts` original, el
   requisito equivalente es que `Error.stack` tenga archivo/línea correctos.
   Se implementa esa captura; no se inventa un `.map`.
6. **`.tsx`/JSX queda fuera de P0**. Se rechaza con un error explícito, sin
   parsear a medias. `namespace`, decorators y `const enum` inlineado quedan
   P1/P2.

## Arquitectura

### 1. `enum` en parser, AST y runtime

Se agrega al AST:

```zig
EnumDeclaration: struct {
    name: []const u8,
    members: []EnumMember,
    is_const: bool,
    is_declare: bool,
    line: usize,
},
EnumMember: struct {
    name: []const u8,
    initializer: ?*Node, // null = auto
},
```

El parser acepta `enum`, `const enum` y `declare enum`. No acepta nombres de
miembro computados (`["A"]`), namespaces ni decorators.

El evaluador construye un objeto plano:

```js
// enum Color { Red, Green = 5, Blue }
const Color = {};
Color[Color["Red"] = 0] = "Red";
Color[Color["Green"] = 5] = "Green";
Color[Color["Blue"] = 6] = "Blue";
```

Reglas P0:

- Miembro sin inicializador: 0 si es el primero; si el anterior es numérico,
  anterior + 1; si el anterior es string, error de compilación.
- Inicializador numérico: literal, unario `-`/`+` o referencia a un miembro
  anterior (`E.A` o `A` dentro del mismo enum).
- Inicializador string: literal string. No se aceptan templates con
  interpolación.
- Miembros numéricos tienen mapeo inverso `E[0] === "Red"`; los string no.
- Nombres duplicados: error de compilación antes de ejecutar.
- `declare enum`: no genera objeto runtime; solo se registra el nombre para el
  checker.
- `export enum`: se exporta el objeto con el nombre del enum.
- El parser marca `uses_enum` en el programa; `main.zig` lo enruta al evaluador
  hasta que el VM tenga la operación equivalente. No se busca el substring
  `enum` (falso positivo en strings/comentarios).

El objeto enum usa propiedades writables/enumerables/configurables como el
objeto que genera TypeScript, y `Object.keys` debe incluir los nombres
numéricos invertidos y los nombres de miembro.

### 2. `tsconfig.json`

Archivo nuevo `src/tsconfig.zig` con un parser **JSONC** propio (comentarios
`//`/`/* */` y trailing commas). No se usa `JSON.parse` porque Lou debe leer el
archivo antes de crear el entorno JS.

Descubrimiento:

- `lou run archivo.ts` busca `tsconfig.json` desde el directorio del archivo
  hacia arriba hasta la raíz; gana el más cercano.
- `--tsconfig <ruta>` lo fuerza (relativo al cwd); `--no-tsconfig` lo desactiva.
- Sin archivo se usan defaults.
- `extends` no se sigue en P0: se emite un warning y se ignoran sus claves.

`compilerOptions` soportadas:

| Clave | Efecto P0 |
|---|---|
| `target` | se acepta y se guarda; no hay emisión |
| `module`, `moduleResolution` | se aceptan; la resolución sigue el loader actual |
| `strict` | se guarda; el checker sigue siendo superficial |
| `noEmit` | se acepta; Lou nunca emite |
| `allowJs`, `checkJs` | `checkJs: true` ejecuta el checker también en `.js` |
| `resolveJsonModule` | se acepta; no cambia el loader en P0 |
| `sourceMap`, `inlineSourceMap` | no-op; no hay JS emitido |
| `jsx` | se acepta, pero no transforma nada; `.tsx`/`.jsx` se rechazan |
| `types`, `lib`, `skipLibCheck` | se aceptan y se ignoran |

`baseUrl`/`paths` no se aplican en P0. Si aparecen, warning explícito y la
resolución de imports sigue como hoy; no se finge que funcionan.
`noEmit: false` también emite un warning: Lou nunca escribe JS.

`include`, `exclude` y `files` se aceptan pero `lou run` ejecuta el archivo
indicado; no se usa el glob del proyecto. Se documenta.

Opciones desconocidas: warning, no error. JSON inválido: error con archivo y
línea, exit 1, sin ejecutar código.

### 3. Checker

El checker no se reescribe. Se agrega:

- registro de nombres de `enum` y `declare enum` para que las anotaciones
  `Color` no se traten como error;
- comprobación de inicializadores de enum (numérico/string, autoincremento,
  duplicados);
- `checkJs` opcional para `.js`;
- ningún chequeo de `strictNullChecks`, genéricos, uniones discriminadas ni
  tipos estructurales. La documentación debe decirlo.

Un error de tipo o de enum detiene la ejecución antes de crear el entorno,
igual que hoy.

### 4. Diagnósticos

Formato estable:

```text
archivo.ts:12:1: error: Type 'string' is not assignable to type 'number'.
Type checking failed for: archivo.ts
```

- La columna es `1` en P0: el lexer no guarda columnas. No se inventa una
  columna incorrecta.
- Los errores de parser mantienen su formato actual; se unifican en P1.
- No se promete paridad numérica con los códigos `TSxxxx` de `tsc`.
- Código de salida 1 si hay cualquier error de parseo, config o tipos.

### 5. `Error.stack` y “source maps”

Lou ejecuta el AST del `.ts`, así que el archivo y la línea ya son los
originales. Lo que falta es capturar la pila:

- agregar `line` a `FunctionCall`, `MethodCall`, `NewExpression`, `DirectCall`
  y `ThrowStatement`;
- guardar el call site en el frame de evaluador (`pushTraceFrame(name, line)`);
- al construir `new Error(...)`, capturar la pila actual y guardarla en
  `error.stack`;
- formato P0:

```text
Error: boom
    at boom (archivo.ts:1:1)
    at archivo.ts:2:1
```

- no incluir frames internos de Zig ni de `node:internal`;
- frames anónimos usan `<anonymous>`;
- `Error.captureStackTrace` y `Error.prepareStackTrace` quedan P1;
- el VM puede seguir sin `stack` en P0 si el evaluador lo cubre; se documenta
  como brecha hasta que el VM tenga call-site.

No se genera `.js` ni `.js.map`; por lo tanto no hay source maps que emitir.
Si en el futuro se agrega emisión, el contrato de mapas se define aparte.

## Tests

`tests/ts/run.sh` se amplía:

- `enum-basic.ts`, `enum-string.ts`, `enum-export.ts`, `enum-errors.ts`;
- comparación con `node --experimental-transform-types --no-warnings` para
  los válidos;
- `tsconfig/` con `tsconfig.json` bueno, con comentarios/trailing commas, con
  `jsx` (warning), con JSON roto y con `paths` (warning);
- `stack.ts` compara nombre de función, archivo y línea del primer frame, no
  el texto completo de Node;
- `tsx.tsx` debe fallar con un mensaje explícito.

Casos obligatorios de enum:

| Caso | Esperado |
|---|---|
| `enum E { A, B, C }` | `0,1,2`; `E[0] === "A"` |
| `enum E { A = 5, B }` | `5,6` |
| `enum E { A = "a", B = "b" }` | sin reverse mapping |
| `enum E { A = 1, B = A + 2 }` | `3` |
| `export enum` | export nombrado |
| `declare enum` | no existe en runtime |
| duplicado | error antes de ejecutar |
| string seguido de auto | error |

## Etapas de implementación

1. **tsconfig**: parser JSONC, descubrimiento, `--tsconfig`/`--no-tsconfig`,
   warnings y tests. No tocar el checker todavía.
2. **enum AST/parser**: declaración, errores sintácticos, `freeAst`, ruteo al
   evaluador.
3. **enum runtime**: objeto, autoincremento, reverse mapping, export, tests
   contra Node.
4. **call-site + `Error.stack`**: líneas en AST, frames, formato, tests.
5. **checker/config**: `checkJs`, registro de enums, diagnóstico de
   inicializadores, `.tsx` explícito.
6. **P1**: `const enum` inlineado, `extends`, `paths`, JSX, `namespace`,
   source maps reales si se agrega emisión.

## Criterio de salida

- `enum` válidos coinciden con Node transform-types.
- `tsconfig.json` con comentarios y trailing commas se lee sin error.
- `.tsx` falla con un mensaje claro, no con un parser roto; `jsx` en config
  solo produce warning.
- `Error.stack` incluye archivo y línea del `.ts`.
- Un `tsconfig` inválido no ejecuta código y devuelve 1.
- No se agregan chequeos que rechacen programas válidos que hoy corren.

## Riesgos y preguntas abiertas

- **AST compartido**: agregar `EnumDeclaration` obliga a tocar parser,
  evaluador, VM, `freeAst` y serialización. El ruteo al evaluador reduce el
  riesgo inicial.
- **Columnas**: sin columnas reales, los stacks serán `:1`; no se debe
  presentar como paridad exacta con tsc.
- **`const enum`**: tratarlo como enum normal cambia el tamaño/semántica de
  objetos, pero mantiene el comportamiento observable.
- **tsconfig**: aceptar opciones que no se aplican puede confundir. Cada
  opción ignorada debe imprimir un warning visible.
- **Node transform-types** es experimental; los tests deben fijar la versión
  de Node o comparar solo lo estable.

## Archivos de referencia

- `src/parser.zig`, `src/lexer.zig`, `src/ast.zig` — enum y call sites.
- `src/type_checker.zig` — checker superficial.
- `src/main.zig` — selección de motor y flags.
- `src/evaluator.zig` — frames, `Error`, ejecución.
- `specs/todos/pendientes/typescript-tooling.md` — roadmap general.