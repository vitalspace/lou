# Test262: Loops con destructuring, try/catch/with y using residual

## status
🟡 PARCIAL — IteratorClose y propagación de throws del loop-env ya están; quedan 411 FAIL+CRASH entre for-of/for-in/try/with/using/await-using, concentrados en destructuring y en semántica de `with`.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **411**
- Razones dominantes: `error: Thrown`×292, `error: UnexpectedToken`×27, `async $DONE reported failure`×22, `error: ExpectedSemicolon`×19, `error: InvalidAssignment`×16
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

El destructuring en encabezados de bucle y en `catch` sigue divergiendo en inicializadores que lanzan, referencias no resolubles y orden de `next()`/`return()`. En `using` persisten casos de nombre de función y de `Symbol.dispose`/`asyncDispose` con getters hostiles; en `with` hay que verificar sloppy/strict por variante del runner.

## Objetivo

- Cerrar destructuring en for-of/for-in/catch por subfamilia, sin tocar lo ya verde de IteratorClose.
- Para `using`: muestrear fn-name y getters de `Symbol.dispose` antes de ajustar el registro/dispose existente.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/statements/await-using/await-using-implies-await-if-evaluated.js` — `FAIL`: `async $DONE reported failure`
- `language/statements/await-using/fn-name-arrow.js` — `FAIL`: `async $DONE reported failure`
- `language/statements/await-using/fn-name-class.js` — `FAIL`: `async $DONE reported failure`
- `language/statements/await-using/fn-name-cover.js` — `FAIL`: `async $DONE reported failure`
- `language/statements/await-using/fn-name-fn.js` — `FAIL`: `async $DONE reported failure`
- `language/statements/await-using/fn-name-gen.js` — `FAIL`: `async $DONE reported failure`
- `language/statements/await-using/gets-initializer-Symbol.dispose-after-Symbol.asyncDispose-is-null.js` — `FAIL`: `async $DONE reported failure`
- `language/statements/await-using/gets-initializer-Symbol.dispose-after-Symbol.asyncDispose-is-undefined.js` — `FAIL`: `async $DONE reported failure`

## Criterio de aceptación

- Re-correr las subcarpetas tocadas con delta medido por subdirectorio.
