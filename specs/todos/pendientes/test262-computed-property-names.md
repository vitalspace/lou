# Test262: nombres computados en literales objeto

## status
🟡 PARCIAL — progreso: accessors computados (`ea76021`) + métodos
generadores y llaves numéricas canónicas (`edb08b7`): `object`
590→945 PASS (+355) medido. Residual `ExpectedPropertyName` en
re-medición pendiente (era 495 tras el lote 1).
Mismo frente de parser que `test262-class-parser.md` (allí class; aquí
object literals y métodos).

## Baseline (2026-12-09)

- `language/expressions/object`: 590 PASS / 587 FAIL+CRASH de 1177. Top: `error: ExpectedPropertyName`×521, `error: Thrown`×50. Ej.: `language/expressions/object/accessor-name-computed-err-evaluation.js` (`error: ExpectedPropertyName`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Muestra verificada: `({ get [thrower()]() {} })` →
`error: ExpectedPropertyName` (521 en `object`). El parser de propiedades
de objeto no acepta nombres computados en accessors/métodos, y la misma
familia aparece con métodos computados tipo `[Symbol.dispose]() {}` en
los tests de `using` (`UnexpectedToken`).

## Objetivo

- Aceptar property names computados (`[expr]`) en métodos y accessors
  de object literals, compartiendo código con el parser de clase cuando
  aplique (no duplicar lógica en dos lugares).
- Muestrear sub-formas: get/set con nombre computado, métodos con
  `*` generator/async y nombre computado, llaves string/numéricas.

## Criterio de aceptación

- Re-correr `language/expressions/object`: `ExpectedPropertyName` en tests positivos baja medido contra 521.
- Sin regresión en compat (187) ni en `language/literals` (491/536).
