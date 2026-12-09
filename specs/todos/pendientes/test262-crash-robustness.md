# Test262: crashes (señal 6) y timeouts

## status
🔴 ABIERTO — progreso: crashes de `Array/from` 6→0 (`09e2331`, registro
temprano + propagación), panics por `@intFromFloat(±Infinity)` y overflow
de `resolveIndex` corregidos con conversión saturante (copyWithin,
toSpliced, slice/splice/with/fill/at/flat/includes/indexOf): en la
re-medición de `built-ins/Array` los crashes bajaron 38→32.
Baseline 2026-12-09: 69 crashes (señal 6) y 72 timeouts de
15 s sobre 24.373 tests. Un crash del motor invalida todo el proceso;
prioridad sobre cualquier FAIL de contenido.
Datos: [`../test262-fail-report.md`](../test262-fail-report.md). Matriz subdirectorio→spec: [`../test262-coverage.md`](../test262-coverage.md).

## Baseline por área

Crashes (69):

- `built-ins/Array` — 38: `Array.from` (6, p. ej.
  `from/calling-from-valid-1-noStrict.js`, reproducible), `copyWithin`
  con índices fuera de rango, `findLast`/`flat`/`includes` con Infinity,
  tests viejos `15.4.4.x`.
- `language/expressions` — 30: `tco-*` (coalesce/comma/conditional/call),
  división BigInt, `left-shift` `S11.7.1_*`.
- `language/statements` — 1.

Timeouts (72): concentrados en `built-ins/Array` (34, clusters
`15.4.5.1-*`/`S15.4.5.2_*` de longitudes extremas) y en `tco-*` de
statements/expressions (31) — sospecha: recursión sin corte de pila o
bucle sin avance en rutas de longitud/índice extremos.

## Objetivo

- Reproducir cada grupo con la fuente ensamblada por el runner
  (`make_source` en `scripts/test262.py`) y fijar el `src/*.zig` que aborta.
- Arreglar por grupo (índices extremos en Array, límites BigInt/shift,
  guarda de profundidad para `tco-*`): el proceso nunca debe morir por
  input del lenguaje, ni colgarse más allá del timeout del runner.

## Criterio de aceptación

- Re-correr las 4 suites de adopción: **CRASH=0** y timeouts solo
  residuales explicados uno a uno.
- `zig build test` (compat 187, módulos, web, TS) sigue verde.
