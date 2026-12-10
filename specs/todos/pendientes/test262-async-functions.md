# Test262: funciones async (no generators)

## status
🟡 PARCIAL — progreso: drenado de timers en `await` (`9ec3af3`):
async-function +32/+32, async-arrow +20, `await` −2 (orden de eventos
en casos extremos). Reanudación: `test262-async-generators.md`.

## Baseline (2026-12-09)

- `language/expressions/async-function`: 52 PASS / 49 FAIL+CRASH de 101. Top: `error: Thrown`×49. Ej.: `language/expressions/async-function/forbidden-ext/b1/async-func-expr-named-forbidden-ext-direct-access-prop-arguments.js` (`error: Thrown`).
- `language/statements/async-function`: 33 PASS / 45 FAIL+CRASH de 78. Top: `error: Thrown`×41, `UnhandledPromiseRejection: ReferenceError: $DONE is not`×3. Ej.: `language/statements/async-function/cptn-decl.js` (`error: Thrown`).
- `language/expressions/async-arrow-function`: 35 PASS / 29 FAIL+CRASH de 64. Top: `error: Thrown`×29. Ej.: `language/expressions/async-arrow-function/arrow-returns-promise.js` (`error: Thrown`).
- `language/expressions/await`: 12 PASS / 10 FAIL+CRASH de 22. Top: `error: Thrown`×5, `error: UnexpectedToken`×4. Ej.: `language/expressions/await/async-await-interleaved.js` (`error: Thrown`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Casi todo `Thrown` (49+41+29): aserciones sobre promesas devueltas,
ejecución hasta el primer await, `arguments` prohibido en async,
identificadores await/yield reservados en módulos. Una parte es
artefacto `$DONE` del runner (mismo frente que async-generators).

## Objetivo

- Separar artefacto `$DONE` (runner) de semántica async/maxima.
- Muestrear: named function expressions async con acceso a `arguments`,
  await como identificador en strict/module, orden de microtasks.

## Criterio de aceptación

- Re-correr `async-function`/`async-arrow-function`/`await` con mejora medida post-$DONE.
- `tests/web/run.sh` y compat verdes.
