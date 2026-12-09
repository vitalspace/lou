# Test262: statements y expresiones residuales (cola bajo 50 FAIL)

## status
🟡 PARCIAL — ver baseline. Cola larga tras los clusters grandes; ningún subdirectorio supera 50 FAIL.

## Baseline (2026-12-09)

- `language/expressions/super`: 54 PASS / 40 FAIL+CRASH de 94. Top: `error: Thrown`×39, `error: NotAFunction`×1. Ej.: `language/expressions/super/call-bind-this-value-twice.js` (`error: Thrown`).
- `language/statements/function`: 411 PASS / 45 FAIL+CRASH de 456. Top: `error: Thrown`×31, `Uncaught exception`×9. Ej.: `language/statements/function/13.0-12-s.js` (`error: Thrown`).
- `language/statements/switch`: 80 PASS / 31 FAIL+CRASH de 111. Top: `error: Thrown`×23, `no matching throw`×4. Ej.: `language/statements/switch/S12.11_A1_T4.js` (`Uncaught exception`).
- `language/statements/if`: 53 PASS / 16 FAIL+CRASH de 69. Top: `error: UnexpectedToken`×7, `error: Thrown`×5. Ej.: `language/statements/if/S12.5_A1.1_T1.js` (`Uncaught exception`).
- `language/statements/while`: 28 PASS / 10 FAIL+CRASH de 38. Top: `Uncaught exception`×4, `error: Thrown`×3. Ej.: `language/statements/while/S12.6.2_A1.js` (`timeout after 15.0s`).
- `language/statements/do-while`: 27 PASS / 9 FAIL+CRASH de 36. Top: `error: Thrown`×4, `error: ExpectedWhile`×2. Ej.: `language/statements/do-while/S12.6.1_A1.js` (`error: ExpectedWhile`).
- `language/statements/variable`: 170 PASS / 8 FAIL+CRASH de 178. Top: `error: Thrown`×7, `error: ExpectedWhile`×1. Ej.: `language/statements/variable/12.2.1-10-s.js` (`error: Thrown`).
- `language/statements/let`: 141 PASS / 4 FAIL+CRASH de 145. Top: `error: Thrown`×4. Ej.: `language/statements/let/block-local-closure-set-before-initialization.js` (`error: Thrown`).
- `language/statements/const`: 132 PASS / 4 FAIL+CRASH de 136. Top: `error: Thrown`×3, `error: ConstantReassignment`×1. Ej.: `language/statements/const/cptn-value.js` (`error: Thrown`).
- `language/statements/labeled`: 18 PASS / 6 FAIL+CRASH de 24. Top: `error: UnexpectedToken`×4, `error: Thrown`×1. Ej.: `language/statements/labeled/cptn-break.js` (`error: Thrown`).
- `language/statements/block`: 17 PASS / 4 FAIL+CRASH de 21. Top: `Uncaught exception`×2, `timeout after 15.0s`×2. Ej.: `language/statements/block/S12.1_A2.js` (`Uncaught exception`).
- `language/statements/break`: 19 PASS / 1 FAIL+CRASH de 20. Top: `Uncaught exception`×1. Ej.: `language/statements/break/S12.8_A7.js` (`Uncaught exception`).
- `language/statements/continue`: 22 PASS / 4 FAIL+CRASH de 26. Top: `error: InvalidContinueTarget`×2, `error: UnexpectedToken`×1. Ej.: `language/statements/continue/12.7-1.js` (`error: UnexpectedToken`).
- `language/statements/return`: 15 PASS / 1 FAIL+CRASH de 16. Top: `timeout after 15.0s`×1. Ej.: `language/statements/return/tco.js` (`timeout after 15.0s`).
- `language/statements/expression`: 2 PASS / 1 FAIL+CRASH de 3. Top: `error: Thrown`×1. Ej.: `language/statements/expression/S12.4_A2_T2.js` (`error: Thrown`).
- `language/statements/empty`: 1 PASS / 1 FAIL+CRASH de 2. Top: `error: Thrown`×1. Ej.: `language/statements/empty/cptn-value.js` (`error: Thrown`).
- `language/expressions/arrow-function`: 336 PASS / 12 FAIL+CRASH de 348. Top: `error: Thrown`×9, `error: NotAFunction`×1. Ej.: `language/expressions/arrow-function/ArrowFunction_restricted-properties.js` (`error: Thrown`).
- `language/expressions/call`: 85 PASS / 7 FAIL+CRASH de 92. Top: `error: Thrown`×3, `timeout after 15.0s`×3. Ej.: `language/expressions/call/11.2.3-3_4.js` (`error: Thrown`).
- `language/expressions/tagged-template`: 22 PASS / 5 FAIL+CRASH de 27. Top: `error: Thrown`×3, `timeout after 15.0s`×2. Ej.: `language/expressions/tagged-template/tco-call.js` (`timeout after 15.0s`).
- `language/expressions/optional-chaining`: 24 PASS / 14 FAIL+CRASH de 38. Top: `error: Thrown`×9, `error: NotAConstructor`×1. Ej.: `language/expressions/optional-chaining/call-expression.js` (`error: NotAConstructor`).
- `language/expressions/property-accessors`: 11 PASS / 10 FAIL+CRASH de 21. Top: `Uncaught exception`×7, `error: NotAFunction`×2. Ej.: `language/expressions/property-accessors/S11.2.1_A3_T1.js` (`error: Thrown`).
- `language/expressions/import.meta`: 14 PASS / 9 FAIL+CRASH de 23. Top: `error: Thrown`×6, `error: ExpectedIdentifier`×3. Ej.: `language/expressions/import.meta/distinct-for-each-module.js` (`error: Thrown`).
- `language/expressions/new.target`: 10 PASS / 4 FAIL+CRASH de 14. Top: `error: Thrown`×3, `error: NotAConstructor`×1. Ej.: `language/expressions/new.target/unary-expr.js` (`error: Thrown`).
- `language/expressions/delete`: 67 PASS / 2 FAIL+CRASH de 69. Top: `error: Thrown`×1, `error: TypeMismatch`×1. Ej.: `language/expressions/delete/11.4.1-4.a-15.js` (`error: Thrown`).
- `language/expressions/typeof`: 13 PASS / 3 FAIL+CRASH de 16. Top: `error: Thrown`×3. Ej.: `language/expressions/typeof/get-value.js` (`error: Thrown`).
- `language/expressions/this`: 4 PASS / 2 FAIL+CRASH de 6. Top: `error: Thrown`×2. Ej.: `language/expressions/this/S11.1.1_A4.1.js` (`error: Thrown`).
- `language/expressions/assignmenttargettype`: 323 PASS / 1 FAIL+CRASH de 324. Top: `error: UnexpectedToken`×1. Ej.: `language/expressions/assignmenttargettype/simple-basic-identifierreference-await.js` (`error: UnexpectedToken`).
- `language/expressions/coalesce`: 22 PASS / 2 FAIL+CRASH de 24 (crash=2). Top: `signal 6`×2. Ej.: `language/expressions/coalesce/tco-pos-null.js` (`signal 6`).
- `language/expressions/conditional`: 20 PASS / 2 FAIL+CRASH de 22 (crash=2). Top: `signal 6`×2. Ej.: `language/expressions/conditional/tco-cond.js` (`signal 6`).
- `language/expressions/logical-or`: 16 PASS / 2 FAIL+CRASH de 18 (crash=1). Top: `Uncaught exception`×1, `signal 6`×1. Ej.: `language/expressions/logical-or/S11.11.2_A3_T2.js` (`Uncaught exception`).
- `language/expressions/logical-and`: 16 PASS / 2 FAIL+CRASH de 18 (crash=1). Top: `Uncaught exception`×1, `signal 6`×1. Ej.: `language/expressions/logical-and/S11.11.1_A3_T2.js` (`Uncaught exception`).
- `language/expressions/comma`: 5 PASS / 1 FAIL+CRASH de 6 (crash=1). Top: `signal 6`×1. Ej.: `language/expressions/comma/tco-final.js` (`signal 6`).
- `language/expressions`: 0 PASS / 1 FAIL+CRASH de 1. Top: `timeout after 15.0s`×1. Ej.: `language/expressions/tco-pos.js` (`timeout after 15.0s`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Subdirectorios sueltos con `Thrown`/`Uncaught exception` dominantes y
casos `tco-*` puntuales (ver crash-robustness): semántica fina de
`super`, funciones, `switch`, `if`/bucles chicos, `import.meta`,
`optional-chaining`, `call`, `delete`, `typeof`, `this`. El volumen
individual es bajo; el valor está en muestrear y agrupar causas
repetidas (p. ej. `arguments` en funciones, propiedades restringidas
de arrow functions, `new.target` fuera de constructor).

## Objetivo

- Muestreo único por subdirectorio (1–2 tests) y reclasificación:
  lo que sea causa repetida sube a su spec de cluster; lo específico
  queda aquí con repro mínimo.

## Criterio de aceptación

- Cada subdirectorio cerrado con re-corrida medida o reclasificado con evidencia.
- Compat (187) verde.
