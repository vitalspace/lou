# Test262: Array.from/of/length/isArray y timeouts de longitud extrema

## status
🟡 PARCIAL — persisten timeouts por longitudes enormes y fallos ES5 de construcción/longitud; VER también `test262-crash-robustness.md` para timeouts/crashes transversales.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **188**
- Razones dominantes: `error: Thrown`×103, `async $DONE reported failure`×63, `timeout after 15.0s`×10, `error: ExpectedRBrace`×9, `error: UnexpectedToken`×2
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Hay dos frentes mezclados: (a) semántica de `Array.from/of`, `length` e `isArray` en casos ES5 y con objetos exóticos; (b) timeouts por materialización o iteración sobre rangos abusivos (`15.4.5.1-*`, `S15.4.5.2_*`). No deben mezclarse los arreglos: primero eliminar cuelgues, después pulir semántica.

## Objetivo

- Eliminar toda iteración densa sobre rangos no presentes en estos paths (saltos seguros o rechazo correcto).
- Alinear construcción y descriptor de `length` con los casos corpus restantes.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `built-ins/Array/15.4.5.1-5-1.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/15.4.5.1-5-2.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/S15.4.1_A1.1_T2.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/S15.4.1_A1.1_T3.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/S15.4.1_A1.2_T1.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/S15.4.2.1_A1.1_T2.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/S15.4.2.1_A1.1_T3.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/S15.4.2.1_A1.2_T1.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Sin timeouts en `built-ins/Array`; re-correr la suite y registrar el delta por archivo.
