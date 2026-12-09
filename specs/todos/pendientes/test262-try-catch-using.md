# Test262: try/catch con patrones, with y declaraciones using

## status
🟡 PARCIAL — progreso: patrones en `catch` (`ea76021`) 73→91 PASS (+18)
en `try`; `using`/`await using` implementados (`9a4b709`): binding,
registro por bloque y dispose en todos los exits (sync/async con
await), raíz dispuesto en `main`. Limitación: en funciones nombradas
compiladas al VM con return/throw dentro del bloque con `using`, el
dispose ocurre al final del programa y no al salir del bloque.
Residual `try`: `Thrown` 61, `InvalidAssignment` 16. Pendiente
re-medición de `using`/`await-using`/`with`.

## Baseline (2026-12-09)

- `language/statements/try`: 73 PASS / 128 FAIL+CRASH de 201. Top: `error: UnexpectedToken`×91, `error: Thrown`×15. Ej.: `language/statements/try/12.14-7.js` (`error: Thrown`).
- `language/statements/with`: 108 PASS / 73 FAIL+CRASH de 181. Top: `Uncaught exception`×41, `error: Thrown`×23. Ej.: `language/statements/with/12.10-0-10.js` (`error: Thrown`).
- `language/statements/using`: 28 PASS / 53 FAIL+CRASH de 81. Top: `error: UnexpectedToken`×45, `error: ExpectedPropertyName`×2. Ej.: `language/statements/using/Symbol.dispose-getter.js` (`error: ExpectedPropertyName`).
- `language/statements/await-using`: 27 PASS / 73 FAIL+CRASH de 100. Top: `error: UnexpectedToken`×63, `error: ExpectedPropertyName`×7. Ej.: `language/statements/await-using/Symbol.asyncDispose-getter.js` (`error: ExpectedPropertyName`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Muestra verificada: `catch ([x]) {}` → `error: UnexpectedToken` (91 en
`try`): el parámetro de catch no acepta patrones de destructuring.
`using`/`await-using` (126 FAIL combinados) fallan con `UnexpectedToken`
en la declaración misma y con nombres computados
(`[Symbol.dispose]()`, ver `test262-computed-property-names.md`).
`with` (73) concentra `Uncaught exception`/`Thrown`: semántica strict
del runner (variante strict vuelve `with` SyntaxError) contra lo que
Lou acepta/evalúa.

## Objetivo

- Catch: aceptar patrones (array/objeto) como CatchParameter y ligarlos
  en el entorno del catch.
- `using`/`await-using`: parsear la declaración y ejecutar el protocolo
  dispose/asyncDispose al salir del bloque (si el parser ya existe,
  atacar semántica; muestrear primero).
- `with`: verificar comportamiento por variante (sloppy ejecuta, strict
  es error de parseo) contra el runner.

## Criterio de aceptación

- Re-correr `language/statements/{try,with,using,await-using}` con mejora medida por subdirectorio.
- Compat (187) verde.
