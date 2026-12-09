# Test262: parser de class (nombres computados y sintaxis de clase)

## status
🟡 PARCIAL — progreso: nombres computados (`ea76021`) +152 PASS en
statements/class (1.606→1.758) y +146 en expressions/class
(1.465→1.611); métodos generadores implementados en `edb08b7` (pendiente
re-medición). Residual `ExpectedIdentifier` todavía ~1.900 por suite.
Baseline 2026-12-09: `language/statements/class` 1.606 PASS /
2.845 FAIL+CRASH de 4.451; `language/expressions/class` 1.465 PASS /
2.676 FAIL de 4.141. Clusters dominantes: `error: ExpectedIdentifier`
(2.250 en expressions + 1.955 en statements) y `ExpectedPropertyName`.
Datos: [`../test262-fail-report.md`](../test262-fail-report.md). Mismo frente en object literals: `test262-computed-property-names.md`. Cobertura: [`../test262-coverage.md`](../test262-coverage.md).

## Problema

Gran parte de la sintaxis de clase válida se rechaza en el parser antes de
llegar al evaluador. Muestra verificada 2026-12-09:

```js
0, class {
  get [thrower()]() {}
};
```
→ `error: ExpectedIdentifier` en `parseClass` (`src/parser.zig`): los
nombres computados en accessors no se parsean.

No todo el cluster es esta única causa: hay que muestrear sub-clusters
(private names `#x` en posiciones nuevas, métodos estáticos, campos
`static {}`, accessors computados, nombres `#private` como llave, etc.)
antes de atribuir cada grupo.

## Objetivo

- Muestrear 3–5 tests por subdirectorio de `class` y agrupar por forma
  sintáctica rechazada, con la línea del parser que falla.
- Aceptar en el parser: nombres computados en métodos/accessors
  (instancia y estáticos), y las demás formas que el muestreo confirme.
- El evaluador ya materializa clases; si una forma parsea pero evalúa mal,
  sacarla de este spec a semántica (no mezclar).

## Criterio de aceptación

- Re-correr `language/expressions/class` y `language/statements/class` con
  `scripts/test262.py`: `ExpectedIdentifier`/`ExpectedPropertyName` en
  tests positivos baja de forma medida contra este baseline.
- Sin regresión en `zig build test` (compat 187) ni en las suites ya
  verdes (`language/literals` 91,6% PASS).
