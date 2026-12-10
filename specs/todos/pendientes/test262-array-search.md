# Test262: Array search: indexOf/lastIndexOf/includes

## status
🔴 ABIERTO — búsqueda con coerciones de `length`/`fromIndex`, getters y redimensionamiento durante la búsqueda.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **204**
- Razones dominantes: `error: Thrown`×192, `error: InvalidAssignment`×6, `timeout after 15.0s`×6
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Quedan fallos por coerción de `length` y `fromIndex` (incluidos objetos con getters que lanzan), lectura de elementos con accesorios, y comportamiento cuando el array cambia entre la captura de longitud y la búsqueda. Los paths densos y sparse deben coincidir observablemente.

## Objetivo

- Normalizar ToLength/ToIntegerOrInfinity para estos métodos (NaN, negativos, >2^53, strings con valueOf/toString que lanzan).
- Leer elementos solo tras HasProperty vivo y propagar correctamente los abrupt completions de getters.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `built-ins/Array/prototype/includes/coerced-searchelement-fromindex-resize.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/includes/get-prop.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/includes/length-boundaries.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/includes/length.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/includes/name.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/includes/no-arg.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/includes/not-a-constructor.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/includes/prop-desc.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr `indexOf`, `lastIndexOf` e `includes`: FAIL baja medido; los casos de longitud frontera y getters pasan o quedan clasificados con repro mínimo.
