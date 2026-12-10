# Test262: Array iteration callbacks: filter/map/every/some/forEach/find/flatMap

## status
🔴 ABIERTO — cluster más grande de `built-ins/Array/prototype` junto a mutación; todos son `error: Thrown` (516) o InvalidAssignment en la corrida fresca.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **531**
- Razones dominantes: `error: Thrown`×516, `error: InvalidAssignment`×15
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Los métodos con callback comparten la misma superficie de fallos: validación IsCallable, lectura de elementos a través de getters/extras, presencia viva de índices, `thisArg`, y orden de visitas cuando el callback muta el array. `find*` además debe visitar holes como `undefined`, mientras que el resto los salta. La implementación actual mezcla rutas densas y genéricas; hay que unificar la semántica observable método a método sin romper los holes correctos ya verificados en compat.

## Objetivo

- Unificar la lectura de elementos (Get vivo por índice) y la detección de presencia para esta familia, respetando la diferencia find-vs-resto frente a holes.
- Validar IsCallable antes de tocar elementos y propagar throws del callback sin convertirlos en resultado vacío.
- Verificar `thisArg`, índice y tercer argumento (objeto original) con mutaciones durante la iteración.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `built-ins/Array/prototype/every/15.4.4.16-1-1.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/every/15.4.4.16-1-10.js` — `FAIL`: `error: InvalidAssignment`
- `built-ins/Array/prototype/every/15.4.4.16-1-12.js` — `FAIL`: `error: InvalidAssignment`
- `built-ins/Array/prototype/every/15.4.4.16-1-13.js` — `FAIL`: `error: InvalidAssignment`
- `built-ins/Array/prototype/every/15.4.4.16-1-15.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/every/15.4.4.16-1-2.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/every/15.4.4.16-1-3.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/every/15.4.4.16-1-4.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr `built-ins/Array/prototype/{filter,map,every,some,forEach,find,findIndex,findLast,findLastIndex,flatMap}`: FAIL+CRASH baja de forma medida contra este baseline.
- Sin regresión en `zig build test` ni en compat de arrays.
