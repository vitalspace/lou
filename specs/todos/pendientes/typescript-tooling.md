# TypeScript tooling y source maps

## status
❌ PENDIENTE

## Problema

Lou se presenta como JS/TS-compatible y tiene un type checker, pero no hay
paridad con `tsc` ni tooling de depuración. Si el objetivo incluye TS, hay que
definir el subconjunto y medirlo.

## Baseline

- `src/type_checker.zig` corre para `.lou`/`.ts` antes de evaluar.
- No hay `tsconfig.json`, source maps ni debugger.
- `.ts` se ejecuta con el mismo parser/evaluador que `.js`.

## Decisión de alcance

No reimplementar `tsc` completo. Definir:

1. **Type stripping + chequeo parcial**: ejecutar TS sin emitir JS.
2. **Tipos soportados**: anotaciones, interfaces, type aliases, generics
   básicos, `as`, `satisfies`, `enum` (si se decide), `namespace` (no).
3. **Errores**: el checker debe fallar con archivo/línea, no abortar el runtime.

## Implementación sugerida

- Leer `tsconfig.json` (`target`, `strict`, `paths`, `module`) o un subconjunto.
- Resolver imports `.ts`/`.tsx` (JSX fuera de alcance inicial).
- Source maps: mapear bytecode/AST a archivo/línea para stack traces.
- Debugger: al menos stack traces legibles; protocolo DAP después.
- Agregar tests negativos del checker (errores esperados).

## Tests

- `tests/ts/` con casos válidos e inválidos.
- `tests/compat/ts-types.js` no aplica: el runner es JS. Usar un runner TS.
- Verificar que un error de tipo no ejecuta efectos secundarios.

## Criterio de aceptación

- Un archivo `.ts` con anotaciones corre igual que su versión JS.
- Un error de tipo reporta archivo/línea y exit code distinto de 0.
- Los stack traces muestran la línea TS original (source map).

## Dependencias

- `object-model-and-functions.md` para clases/constructores.
- `modules-and-packages.md` para resolución de imports TS.