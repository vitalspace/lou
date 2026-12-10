# Test262: built-ins de Array (prototype, from, of, fromAsync, length)

## status
🟡 PARCIAL — progreso: callbacks vía `callFunctionValue` (`09e2331`),
conversión saturante de índices, búsqueda sparse en longitudes enormes
y `valEq` por identidad (`caca3e4`). Medido `built-ins/Array`:
PASS 1.175→1.196 (neto incluye −61 falsos PASS de `fromAsync`
destapados por el gate `$DONE`; motor +44), CRASH 38→4→0 tras
`Array(NaN)`/reduce-mutación, TIMEOUT 34→21. Ver
`test262-crash-robustness.md`.

> Corrida fresca 2026-12-10: `built-ins/Array` 1.466 PASS / 1.622 FAIL / 1 CRASH; ver specs hijos por método.

## Baseline (2026-12-09)

- `built-ins/Array/prototype`: 1030 PASS / 1784 FAIL+CRASH de 2814 (crash=30). Top: `error: Thrown`×1622, `Uncaught exception`×38. Ej.: `built-ins/Array/prototype/Symbol.iterator/not-a-constructor.js` (`error: Thrown`).
- `built-ins/Array/from`: 8 PASS / 39 FAIL+CRASH de 47 (crash=6). Top: `error: Thrown`×32, `signal 6`×6. Ej.: `built-ins/Array/from/Array.from-descriptor.js` (`error: Thrown`).
- `built-ins/Array/of`: 1 PASS / 15 FAIL+CRASH de 16. Top: `error: Thrown`×14, `error: UnexpectedToken`×1. Ej.: `built-ins/Array/of/construct-this-with-the-number-of-arguments.js` (`error: Thrown`).
- `built-ins/Array/fromAsync`: 79 PASS / 16 FAIL+CRASH de 95. Top: `error: ExpectedRBrace`×9, `error: Thrown`×5. Ej.: `built-ins/Array/fromAsync/asyncitems-arraylike-promise.js` (`error: ExpectedRBrace`).
- `built-ins/Array/length`: 18 PASS / 16 FAIL+CRASH de 34 (crash=2). Top: `error: Thrown`×10, `timeout after 15.0s`×4. Ej.: `built-ins/Array/length/15.4.5.1-3.d-3.js` (`timeout after 15.0s`).
- `built-ins/Array/isArray`: 21 PASS / 8 FAIL+CRASH de 29. Top: `error: Thrown`×8. Ej.: `built-ins/Array/isArray/15.4.3.2-0-2.js` (`error: Thrown`).
- `built-ins/Array/Symbol.species`: 0 PASS / 4 FAIL+CRASH de 4. Top: `error: Thrown`×4. Ej.: `built-ins/Array/Symbol.species/length.js` (`error: Thrown`).
- `built-ins/Array`: 18 PASS / 32 FAIL+CRASH de 50. Top: `error: Thrown`×24, `timeout after 15.0s`×8. Ej.: `built-ins/Array/15.4.5.1-5-1.js` (`timeout after 15.0s`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Dominante: `error: Thrown` (1.622 en prototype): aserciones de la suite
que Lou no cumple. Muestra: `Array.prototype[Symbol.iterator]` debe no
ser constructor (`isConstructor(...) === false` y `new` lanza TypeError);
Lou no lo cumple. Es un frente amplio método a método (iteradores,
species, longitudes extremas), no una sola causa.

## Objetivo

- Partir por método (`prototype/<método>/…`): tabla PASS/FAIL por
  método desde los JSON del baseline, atacar por retorno.
- Prioridad: iteradores de Array, `Symbol.species`/constructores
  derivados, `from`/`of`/`fromAsync` (8/47 y 1/16: casi todo rojo),
  métodos con índices Infinity (ver crashes).

## Criterio de aceptación

- Re-correr `built-ins/Array`: % PASS sube medido por método atacado; crash/timeout en cero para lo cubierto aquí.
- Compat `array-*` (187 en total) verde.
