# Test262: encabezados de bucles (for / for-of / for-in)

## status
🟡 PARCIAL — ver baseline. `for-await-of` va en `test262-async-generators.md`.

## Baseline (2026-12-09)

- `language/statements/for`: 99 PASS / 288 FAIL+CRASH de 387. Top: `error: ExpectedSemicolon`×172, `error: ExpectedAssign`×90. Ej.: `language/statements/for/12.6.3_2-3-a-ii-11.js` (`timeout after 15.0s`).
- `language/statements/for-of`: 350 PASS / 401 FAIL+CRASH de 751. Top: `error: ExpectedSemicolon`×235, `error: Thrown`×105. Ej.: `language/statements/for-of/arguments-mapped-aliasing.js` (`error: Thrown`).
- `language/statements/for-in`: 79 PASS / 40 FAIL+CRASH de 119. Top: `error: Thrown`×24, `error: ExpectedSemicolon`×11. Ej.: `language/statements/for-in/S12.6.4_A1.js` (`error: ExpectedSemicolon`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Muestra verificada: `for ([x.attr] of iterable) {}` →
`error: ExpectedSemicolon`: el LHS de `for-of` sin declaración puede ser
un target de destructuring (patrón array/objeto con miembros), y el
parser de encabezado lo rechaza. En `for` dominan `ExpectedSemicolon`
(172) y `ExpectedAssign` (90): inicializadores/declaraciones con let/const
en formas que el parser no cubre.

## Objetivo

- Muestrear por subdirectorio las formas de encabezado rechazadas
  (destructuring sin declaración en for-in/for-of, declaraciones
  múltiples, `let` especial en for-in/for-of, inits con expresiones).
- El evaluador ya itera; si una forma parsea pero evalúa mal, moverla a
  semántica residual, no a este spec de parser.

## Criterio de aceptación

- Re-correr `language/statements/{for,for-of,for-in}`: caídas medidas en `ExpectedSemicolon`/`ExpectedAssign` contra este baseline.
- Compat (187) verde.
