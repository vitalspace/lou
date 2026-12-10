# Test262: generadores sync y yield

## status
🟡 PARCIAL — ver baseline. Async generators: `test262-async-generators.md`.

> Corrida fresca 2026-12-10: ver Baseline fresco en el cuerpo del spec.

## Baseline (2026-12-09)

- `language/expressions/generators`: 200 PASS / 94 FAIL+CRASH de 294. Top: `error: Thrown`×93, `error: ExpectedLParen`×1. Ej.: `language/expressions/generators/arguments-with-arguments-fn.js` (`error: Thrown`).
- `language/statements/generators`: 188 PASS / 82 FAIL+CRASH de 270. Top: `error: Thrown`×80, `error: ExpectedLParen`×2. Ej.: `language/statements/generators/arguments-with-arguments-fn.js` (`error: Thrown`).
- `language/expressions/yield`: 19 PASS / 44 FAIL+CRASH de 63. Top: `error: Thrown`×30, `error: ExceptionThrown`×13. Ej.: `language/expressions/yield/formal-parameters-after-reassignment-non-strict.js` (`error: Thrown`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

`Thrown` domina (93+80): semántica de generadores que no coincide
( cruce con `arguments` en funciones generadoras, cierre con
`return()`/`throw()`, orden de evaluación). El yield como expresión
también arrastra `ExceptionThrown` (13).

## Objetivo

- Muestrear por sub-forma: `arguments` dentro de generadores, cierre
  anticipado del iterador, `yield` en posiciones (operandos, parámetros
  por defecto, destructuring).
- Iteración de cierre (IteratorClose) ya cubierta en assignment según
  notas previas: verificar que no regresa.

## Criterio de aceptación

- Re-correr `generators` (ambas suites) y `yield` con mejora medida.
- Compat de generadores/async existente verde.
