# Test262: Crashes restantes (signal 6): BigInt, comma TCO, await-using y RegExp subclass

## status
🔴 ABIERTO — 9 crashes en la corrida fresca: 6 BigInt (division/modulus), 1 comma TCO, 1 Array length y 1 await-using/RegExp-subclass. Prioridad sobre cualquier FAIL de contenido.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **9**
- Razones dominantes: `signal 6`×9
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Cada crash es un panic del proceso en input válido del lenguaje: aritmética BigInt con Infinity/cero, un tail-call por coma, longitud de array extrema en el constructor, y dos casos de semántica de clases/dispose. Hay que reproducirlos aislados, fijar el sitio del panic y endurecer ese camino sin tapar con catch-alls.

## Objetivo

- Reproducir los 9 con fuente ensamblada por el runner y registrar archivo:línea del panic.
- Endurecer conversiones BigInt (ToPrimitive, división/módulo por cero e Infinity) y el guard de profundidad TCO.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `built-ins/Array/length/S15.4.2.2_A2.1_T1.js` — `CRASH`: `signal 6`
- `language/expressions/comma/tco-final.js` — `CRASH`: `signal 6`
- `language/expressions/division/bigint-complex-infinity.js` — `CRASH`: `signal 6`
- `language/expressions/division/bigint-toprimitive.js` — `CRASH`: `signal 6`
- `language/expressions/division/bigint-wrapped-values.js` — `CRASH`: `signal 6`
- `language/expressions/modulus/S11.5.3_A4_T4.js` — `CRASH`: `signal 6`
- `language/expressions/modulus/bigint-modulo-zero.js` — `CRASH`: `signal 6`
- `language/statements/await-using/gets-initializer-does-not-read-Symbol.dispose-if-Symbol.asyncDispose-exists.js` — `CRASH`: `signal 6`

## Criterio de aceptación

- Re-correr estas carpetas: CRASH=0. Es criterio transversal de salida, junto a `test262-crash-robustness.md`.
