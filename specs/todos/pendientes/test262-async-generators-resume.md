# Test262: Async generators: suspensión/reanudación real y for-await-of

## status
🟡 PARCIAL — progreso medido: async-generator expr 102→434, stmt 38→205, for-await-of 93→1.086. Residual: suspensión a mitad de statement y semántica de `next/return/throw`.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **349**
- Razones dominantes: `error: Thrown`×176, `async $DONE reported failure`×153, `error: UnexpectedToken`×5, `timeout after 15.0s`×5, `__TEST262_DONE_ERROR__ Test262Error: Expected SameValue(«undefined», «43») to be true`×3
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

`await` hoy drena el event loop sin suspender la función de verdad. Eso alcanza para promesas simples, pero no para reanudar en medio de una expresión/statement, ni para la coreografía exacta de `yield*`, errores de iteración y cierre en async generators y `for await…of`.

## Objetivo

- Implementar suspensión real reutilizando ordinales por statement (mismo principio que pattern-yield), o documentar con evidencia el techo del drenado síncrono.
- Cubrir `return()`/`throw()` del iterador y propagación de rechazos sin resolver promesas incorrectamente.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/expressions/async-generator/default-proto.js` — `FAIL`: `error: Thrown`
- `language/expressions/async-generator/dflt-params-abrupt.js` — `FAIL`: `error: Thrown`
- `language/expressions/async-generator/dflt-params-ref-later.js` — `FAIL`: `error: Thrown`
- `language/expressions/async-generator/dflt-params-ref-self.js` — `FAIL`: `error: Thrown`
- `language/expressions/async-generator/dstr/ary-init-iter-get-err-array-prototype.js` — `FAIL`: `error: Thrown`
- `language/expressions/async-generator/dstr/ary-init-iter-get-err.js` — `FAIL`: `error: Thrown`
- `language/expressions/async-generator/dstr/ary-ptrn-elem-ary-val-null.js` — `FAIL`: `error: Thrown`
- `language/expressions/async-generator/dstr/ary-ptrn-elem-id-init-throws.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr async-generator (ambas suites) y for-await-of: FAIL baja medido contra 349; sin regresión en async functions.
