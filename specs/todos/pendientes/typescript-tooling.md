# TypeScript tooling y source maps

## status
🟡 PARCIAL — type stripping, checker básico, imports `.ts`, `enum`,
`tsconfig.json` (JSONC, descubrimiento hacia arriba, `--tsconfig`/
`--no-tsconfig`, warnings, `checkJs`) y `Error.stack` con archivo/línea
listos; `.tsx`/JSX se rechaza con error explícito en P0. Quedan P1: JSX
real, source maps y debugger. El contrato P0 está en
[`specs/typescript/runtime-contract.md`](../../typescript/runtime-contract.md).

## Problema

Lou se presenta como JS/TS-compatible y tiene un type checker, pero no hay
paridad con `tsc` ni tooling de depuración. Si el objetivo incluye TS, hay que
definir el subconjunto y medirlo.

## Baseline

- `src/type_checker.zig` corre para `.lou`/`.ts` antes de evaluar y sale con
  código 1 ante un error.
- El parser borra anotaciones, `interface`, `type`, `declare`, `namespace`,
  genéricos básicos, `as`, `satisfies`, `!`, modificadores de clase e imports
  type-only.
- `src/ast.zig` guarda `type_annotation`, `param_types`, `return_type` y línea
  para el checker; no se emite JS.
- `tsconfig.json` se lee con parser JSONC propio; sin source maps ni
  debugger. `Error.stack` se captura en el evaluador (los frames del VM
  quedan con línea 0, brecha P0 documentada).
- `.ts` se ejecuta con el mismo parser/evaluador que `.js`.

## Decisión de alcance

No reimplementar `tsc` completo. Definir:

1. **Type stripping + chequeo parcial**: ejecutar TS sin emitir JS.
2. **Tipos soportados**: anotaciones, interfaces, type aliases, generics
   básicos, `as`, `satisfies` y `enum` (decisión P0: runtime con desviación
   para `const enum`); `namespace` y JSX quedan fuera.
3. **Errores**: el checker debe fallar con archivo/línea, no abortar el runtime.

## Implementación sugerida

- Leer `tsconfig.json` (subconjunto JSONC; `paths` no se aplica en P0).
- Resolver imports `.ts`; `.tsx` se rechaza explícitamente.
- No hay JS emitido: no hay source maps reales. El equivalente es `Error.stack`
  con archivo/línea del `.ts`; ver el contrato P0.
- Debugger: al menos stack traces legibles; protocolo DAP después.
- Agregar tests negativos del checker (errores esperados).

## Tests

- `tests/ts/` con casos válidos e inválidos.
- `tests/compat/ts-types.js` no aplica: el runner es JS. Usar un runner TS.
- Verificar que un error de tipo no ejecuta efectos secundarios.

## Progreso

- `tests/ts/run.sh`: fixtures válidos comparan stdout; inválidos exigen exit
  distinto de 0 y diagnóstico `archivo:línea`.
- Soportado: anotaciones de variables/parámetros/retorno, interfaces, type
  aliases, `Array<T>`/`T[]`, uniones, genéricos básicos en funciones/clases y
  llamadas, `as`, `satisfies`, non-null, clases con campos/métodos,
  `implements` y `enum` (incluido `const enum`, con la desviación P0 de que
  ambos tienen representación runtime; miembros numéricos generan reverse
  mapping).
- El checker valida literales asignados a anotaciones primitivas, retornos y
  reasignaciones. Tipos nombrados/estructurales se aceptan sin resolver.
- Resolución de imports `.ts`/`.mts`/`.cts` desde módulos (incluye
  `index.ts`); fixture `tests/ts/valid/module-types.ts` con `import type`.
- `tests/ts/run.sh`: **5 PASS / 0 FAIL** (4 válidos + 1 inválido).
- Pendiente: `tsconfig.json`, `.tsx`, stack traces y debugger. El contrato P0
  define el alcance y las desviaciones.

## Criterio de aceptación

- Un archivo `.ts` con anotaciones corre igual que su versión JS. ✅
- Un error de tipo reporta archivo/línea y exit code distinto de 0. ✅
- Los stack traces muestran la línea TS original. ❌ (prerrequisito de
  `Error.stack`; no hay source maps porque no se emite JS).

## Dependencias

- `object-model-and-functions.md` para clases/constructores.
- `modules-and-packages.md` para resolución de imports TS.