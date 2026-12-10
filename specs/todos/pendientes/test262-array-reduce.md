# Test262: Array reduce/reduceRight genérico

## status
🔴 ABIERTO — `reduce`/`reduceRight` ya iteran genérico, pero persisten fallos de presencia heredada, propiedades agregadas en vivo y callbacks con efectos laterales.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **157**
- Razones dominantes: `error: Thrown`×151, `error: InvalidAssignment`×6
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

La semántica exige capturar `length` una sola vez, pero visitar solo índices presentes en el momento de la visita, incluidos los heredados y los agregados durante iteraciones previas. También deben distinguirse array-likes, objetos String y arrays densos sin materializar snapshots.

## Objetivo

- Mantener una sola ruta genérica para ambas direcciones, con HasProperty/Get vivos por índice.
- Cubrir inicial ausente con holes iniciales/finales, callback que muta longitud/elementos y errores de getters.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `built-ins/Array/prototype/reduce/15.4.4.21-1-1.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/reduce/15.4.4.21-1-10.js` — `FAIL`: `error: InvalidAssignment`
- `built-ins/Array/prototype/reduce/15.4.4.21-1-12.js` — `FAIL`: `error: InvalidAssignment`
- `built-ins/Array/prototype/reduce/15.4.4.21-1-13.js` — `FAIL`: `error: InvalidAssignment`
- `built-ins/Array/prototype/reduce/15.4.4.21-1-15.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/reduce/15.4.4.21-1-2.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/reduce/15.4.4.21-1-3.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/reduce/15.4.4.21-1-4.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr `reduce` y `reduceRight`: FAIL baja medido desde este baseline; casos `15.4.4.21-*` representativos pasan.
