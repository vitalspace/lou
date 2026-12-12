# Full JavaScript/Node parity roadmap

## status
🟡 EN PROGRESO — fases 0, 1 (parcial), 3 (parcial) y 4 (parcial) avanzadas;
ver el estado por spec al final.

## Objetivo

Llevar Lou desde el subconjunto actual a una paridad práctica con ECMAScript y,
después, con las APIs de Node que usan los programas reales. "Full parity" no es
un checkbox único: es un programa por fases con una suite de conformidad que
mida el progreso.

## Baseline actual

- **169** fixtures de compatibilidad (`tests/compat/`).
- **1,197** tests Zig, 0 skipped.
- Test262 runner operativo; baseline de 50 tests de
  `language/expressions`: **50 PASS / 0 FAIL / 0 CRASH**.
- Suite completa `language/expressions/array`: **52 PASS / 0 FAIL**.
- Suite completa `language/expressions/function`: **264 PASS / 0 FAIL**.
- Suite `language/expressions/assignment` (485 tests): **485 PASS / 0 FAIL**.
  IteratorClose y `yield` dentro de patrones de destructuring están cubiertos.
- Prototipos observables, descriptores, `instanceof` de usuario, `Function`,
  `new.target`, `Symbol`, `arguments` y los métodos de los prototipos de typed
  arrays implementados.
- `Array.of`, `String.raw`, `Promise.try` y los siete métodos de composición
  de `Set` (ES2025) implementados con `SameValueZero`.
- Template literals anidados y tagged templates implementados; la suite
  `language/expressions/template-literal` pasa 57/57 y tagged-template 18/27
  (faltan caché por sitio y congelado/descriptores del template object).
- `Date` y `Temporal` son UTC-only; no hay base IANA.
- Event loop, timers, `process`, `Buffer` y streams implementados; faltan
  `require`, `fs`, `path`, `os`, `events`, `http` y packages. El contrato del
  primer corte está en [`specs/node/p0-runtime.md`](../../node/p0-runtime.md).
- Loader de módulos con ciclos, `import()`, `import.meta` y top-level await;
  faltan packages de `node_modules`.
- Web APIs sin red (`URL`, texto, Abort, Blob/FormData) y TypeScript type
  stripping con checker básico; faltan `fetch`/`crypto`/`performance`, source
  maps y `enum`/`tsconfig`.

## Diagnóstico

El cuello de botella no es la cantidad de métodos sueltos: es el modelo de
objetos. Ya existen `Array.prototype`, `Object.getPrototypeOf`, descriptores,
cadena de prototipos, `Function` y `new.target`, pero las builtins aún se
despachan por `@@type` y faltan los prototipos del resto de constructores.
Sin completar eso, agregar métodos no alcanza para correr librerías reales.

## Fases

### Fase 0 — Medición
- `test262-harness.md`: runner, reporte y baseline reproducible.
- Criterio: saber cuántos tests pasan, fallan o crashean por categoría.

### Fase 1 — Fundaciones del lenguaje
- `object-model-and-functions.md`: prototipos, descriptores, `Object.*`,
  constructor `Function`, `new.target`.
- `language-semantics.md`: strict mode, ASI, `eval`, `with`, `debugger`,
  bordes de sintaxis y regexp.
- `modules-and-packages.md`: `import()` real, resolución, caché, ciclos,
  top-level await.

### Fase 2 — Builtins y datos
- `builtins-completion.md`: Array, Object, Symbol, Set, Promise, String, Number,
  typed arrays y structuredClone.
- `intl-and-timezones.md`: Intl completo, Date local, Temporal con IANA.
  Contrato P0: [`specs/intl/p0-contract.md`](../../intl/p0-contract.md).

### Fase 3 — Runtime Node
- `runtime-event-loop.md`: microtasks, macrotasks, timers, unhandled rejections.
- `node-platform-apis.md`: `process`, `Buffer`, `require`, `fs`, `path`,
  `os`, `events`, `stream`, `http`. Contrato ejecutable P0:
  [`specs/node/p0-runtime.md`](../../node/p0-runtime.md).

### Fase 4 — Web platform y tooling
- `web-platform-apis.md`: URL, TextEncoder, Blob, AbortController, fetch.
  Contrato de fetch: [`specs/web/fetch-contract.md`](../../web/fetch-contract.md).
- `typescript-tooling.md`: type checker, source maps y debugger. Contrato P0:
  [`specs/typescript/runtime-contract.md`](../../typescript/runtime-contract.md).

## Criterio de salida por fase

| Fase | Criterio medible |
|---|---|
| 0 | Runner Test262 reproducible y reporte JSON/HTML |
| 1 | Test262 `language/` y `built-ins/` seleccionados >= 90%, sin crashes |
| 2 | Builtins modernos cubiertos por fixtures y unit tests |
| 3 | Scripts Node comunes (fs, path, process, timers, Buffer) corren sin cambios |
| 4 | Fetch/URL/TextEncoder y type checking TS con cobertura documentada |

La meta final es **95%+ en el subset Test262 declarado**, **cero crashes** y una
lista explícita de APIs de plataforma soportadas. No prometemos 100% de Node
interno ni de todos los tests de host.

## Orden recomendado

1. Test262 harness (medir antes de tocar).
2. Modelo de objetos + `Function` + `new.target` + `Symbol` (hecho); métodos genéricos de typed arrays y `setPrototypeOf` restantes.
3. Módulos reales.
4. Builtins modernos.
5. Event loop + timers.
6. Node core APIs.
7. Intl/timezones y Web APIs.
8. TypeScript/tooling.

## Estado por spec (2026-11-29)

| Spec | Estado |
|---|---|
| test262-harness | 🟡 async/module ejecutan; falta baseline amplio |
| runtime-event-loop | ✅ timers, microtasks, `nextTick` |
| modules-and-packages | 🟡 loader listo; faltan packages |
| builtins-completion | 🟡 Float16, hex/base64, ArrayBuffer resizable, DataView, Atomics, structuredClone y toLocaleString listos; faltan detalles de Intl/GC |
| intl-and-timezones | 🟡 PluralRules/Segmenter; falta IANA |
| node-platform-apis | 🟡 `process`/`Buffer`/streams, fs, path, os, events y `require`; faltan http y exports condicionales |
| web-platform-apis | 🟡 P0; falta fetch/WebSocket/crypto/performance |
| typescript-tooling | 🟡 stripping + checker; faltan source maps/tsconfig |
| language-semantics | ✅ completado (ver `hechos/`); restos en `language-semantics-residual` |
| object-model-and-functions | 🟡 typed arrays genéricos y `setPrototypeOf` listos; falta ejecutar la migración `@@type` → prototypes (contrato en `specs/objects/`) |

## Specs

- [test262-harness.md](test262-harness.md)
- [object-model-and-functions.md](object-model-and-functions.md)
- [language-semantics.md](../hechos/language-semantics.md) ✅ (+ residual en [language-semantics-residual.md](language-semantics-residual.md))
- [modules-and-packages.md](modules-and-packages.md)
- [builtins-completion.md](builtins-completion.md)
- [intl-and-timezones.md](intl-and-timezones.md)
- [runtime-event-loop.md](runtime-event-loop.md)
- [node-platform-apis.md](node-platform-apis.md)
- [web-platform-apis.md](web-platform-apis.md)
- [typescript-tooling.md](typescript-tooling.md)
- [`specs/web/fetch-contract.md`](../../web/fetch-contract.md)
- [`specs/typescript/runtime-contract.md`](../../typescript/runtime-contract.md)
- [`specs/intl/p0-contract.md`](../../intl/p0-contract.md)

## No objetivos iniciales

- Reimplementar V8, su JIT o su GC generacional.
- Igualar todos los internals de Node (`async_hooks`, `inspector`, `vm`,
  `worker_threads`) desde el día uno.
- Soportar todos los tests de host de Test262 antes de tener prototipos.
- Compatibilidad binaria con addons nativos de Node.