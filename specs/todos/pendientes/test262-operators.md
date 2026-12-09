# Test262: operadores aritméticos, lógicos, relacionales e igualdad

## status
🟡 PARCIAL — ver baseline. `compound-assignment` tiene muestra verificada en `test262-expression-semantics.md`.

## Baseline (2026-12-09)

- `language/expressions/exponentiation`: 11 PASS / 33 FAIL+CRASH de 44. Top: `error: UnsupportedOperator`×21, `error: Thrown`×8. Ej.: `language/expressions/exponentiation/applying-the-exp-operator_A1.js` (`error: UnsupportedOperator`).
- `language/expressions/left-shift`: 10 PASS / 35 FAIL+CRASH de 45 (crash=9). Top: `error: Thrown`×14, `Uncaught exception`×11. Ej.: `language/expressions/left-shift/S11.7.1_A2.2_T1.js` (`signal 6`).
- `language/expressions/right-shift`: 12 PASS / 25 FAIL+CRASH de 37 (crash=8). Top: `error: Thrown`×13, `signal 6`×8. Ej.: `language/expressions/right-shift/S11.7.2_A2.2_T1.js` (`signal 6`).
- `language/expressions/unsigned-right-shift`: 21 PASS / 24 FAIL+CRASH de 45 (crash=1). Top: `error: Thrown`×17, `Uncaught exception`×6. Ej.: `language/expressions/unsigned-right-shift/S11.7.3_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/bitwise-and`: 11 PASS / 19 FAIL+CRASH de 30. Top: `error: Thrown`×14, `Uncaught exception`×4. Ej.: `language/expressions/bitwise-and/S11.10.1_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/bitwise-or`: 8 PASS / 22 FAIL+CRASH de 30. Top: `error: Thrown`×17, `Uncaught exception`×4. Ej.: `language/expressions/bitwise-or/S11.10.3_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/bitwise-xor`: 9 PASS / 21 FAIL+CRASH de 30. Top: `error: Thrown`×17, `Uncaught exception`×3. Ej.: `language/expressions/bitwise-xor/S11.10.2_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/bitwise-not`: 4 PASS / 12 FAIL+CRASH de 16. Top: `error: TypeMismatch`×9, `Uncaught exception`×3. Ej.: `language/expressions/bitwise-not/S11.4.8_A2.2_T1.js` (`error: TypeMismatch`).
- `language/expressions/division`: 25 PASS / 20 FAIL+CRASH de 45 (crash=3). Top: `error: Thrown`×13, `signal 6`×3. Ej.: `language/expressions/division/S11.5.2_A2.2_T1.js` (`error: ExpectedRParen`).
- `language/expressions/multiplication`: 25 PASS / 15 FAIL+CRASH de 40. Top: `error: Thrown`×13, `Uncaught exception`×2. Ej.: `language/expressions/multiplication/S11.5.1_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/subtraction`: 23 PASS / 15 FAIL+CRASH de 38. Top: `error: Thrown`×13, `Uncaught exception`×2. Ej.: `language/expressions/subtraction/S11.6.2_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/modulus`: 19 PASS / 21 FAIL+CRASH de 40 (crash=2). Top: `error: Thrown`×11, `Uncaught exception`×8. Ej.: `language/expressions/modulus/S11.5.3_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/less-than`: 30 PASS / 15 FAIL+CRASH de 45. Top: `Uncaught exception`×9, `error: Thrown`×6. Ej.: `language/expressions/less-than/S11.8.1_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/less-than-or-equal`: 24 PASS / 23 FAIL+CRASH de 47. Top: `error: Thrown`×14, `Uncaught exception`×9. Ej.: `language/expressions/less-than-or-equal/11.8.3-1.js` (`error: Thrown`).
- `language/expressions/greater-than`: 29 PASS / 20 FAIL+CRASH de 49. Top: `error: Thrown`×13, `Uncaught exception`×6. Ej.: `language/expressions/greater-than/11.8.2-1.js` (`error: Thrown`).
- `language/expressions/greater-than-or-equal`: 24 PASS / 19 FAIL+CRASH de 43. Top: `error: Thrown`×13, `Uncaught exception`×6. Ej.: `language/expressions/greater-than-or-equal/S11.8.4_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/equals`: 31 PASS / 16 FAIL+CRASH de 47. Top: `error: Thrown`×14, `Uncaught exception`×2. Ej.: `language/expressions/equals/S11.9.1_A7.2.js` (`error: Thrown`).
- `language/expressions/does-not-equals`: 26 PASS / 12 FAIL+CRASH de 38. Top: `error: Thrown`×8, `Uncaught exception`×4. Ej.: `language/expressions/does-not-equals/S11.9.2_A3.2.js` (`Uncaught exception`).
- `language/expressions/postfix-increment`: 17 PASS / 21 FAIL+CRASH de 38. Top: `error: InvalidAssignmentTarget`×14, `error: Thrown`×4. Ej.: `language/expressions/postfix-increment/S11.3.1_A2.1_T2.js` (`Uncaught exception`).
- `language/expressions/postfix-decrement`: 16 PASS / 21 FAIL+CRASH de 37. Top: `error: InvalidAssignmentTarget`×14, `error: Thrown`×4. Ej.: `language/expressions/postfix-decrement/S11.3.2_A2.1_T2.js` (`Uncaught exception`).
- `language/expressions/prefix-increment`: 12 PASS / 21 FAIL+CRASH de 33. Top: `error: InvalidAssignmentTarget`×14, `error: Thrown`×4. Ej.: `language/expressions/prefix-increment/S11.4.4_A2.1_T2.js` (`Uncaught exception`).
- `language/expressions/prefix-decrement`: 13 PASS / 21 FAIL+CRASH de 34. Top: `error: InvalidAssignmentTarget`×14, `error: Thrown`×4. Ej.: `language/expressions/prefix-decrement/S11.4.5_A2.1_T2.js` (`Uncaught exception`).
- `language/expressions/unary-minus`: 7 PASS / 7 FAIL+CRASH de 14. Top: `Uncaught exception`×5, `error: Thrown`×2. Ej.: `language/expressions/unary-minus/11.4.7-4-1.js` (`error: Thrown`).
- `language/expressions/unary-plus`: 12 PASS / 5 FAIL+CRASH de 17. Top: `Uncaught exception`×3, `error: Thrown`×2. Ej.: `language/expressions/unary-plus/S11.4.6_A2.2_T1.js` (`Uncaught exception`).
- `language/expressions/logical-not`: 14 PASS / 5 FAIL+CRASH de 19. Top: `Uncaught exception`×3, `error: Thrown`×2. Ej.: `language/expressions/logical-not/S11.4.9_A3_T2.js` (`error: Thrown`).
- `language/expressions/in`: 18 PASS / 18 FAIL+CRASH de 36. Top: `error: UnexpectedToken`×10, `Uncaught exception`×5. Ej.: `language/expressions/in/S11.8.7_A1.js` (`error: Thrown`).
- `language/expressions/instanceof`: 26 PASS / 17 FAIL+CRASH de 43. Top: `error: Thrown`×9, `Uncaught exception`×8. Ej.: `language/expressions/instanceof/S11.8.6_A3.js` (`Uncaught exception`).
- `language/expressions/compound-assignment`: 94 PASS / 361 FAIL+CRASH de 455. Top: `error: TypeMismatch`×134, `error: UnexpectedToken`×111. Ej.: `language/expressions/compound-assignment/11.13.2-1-s.js` (`error: Thrown`).
- `language/expressions/logical-assignment`: 49 PASS / 32 FAIL+CRASH de 81. Top: `error: Thrown`×29, `error: InvalidIndex`×3. Ej.: `language/expressions/logical-assignment/left-hand-side-private-reference-accessor-property-and.js` (`error: Thrown`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Cola larga de subdirectorios de operador (20–45 FAIL c/u) con `Thrown`
y `Uncaught exception` dominantes: coerciones ToPrimitive/valueOf,
orden de evaluación de operandos y casos viejos `S11.*_A*` de ES3/ES5
(probablemente varios artefactos de época del runner, p. ej. helpers
`$MAXINT`/`$MININT` de harness ES5 que Lou no define).
`exponentiation` muestra además `UnsupportedOperator`×21: el operador
`**` no está cubierto en alguna forma (tipos/operandos).
Post/prefix increment/decrement concentran `InvalidAssignmentTarget`×14
c/u: targets inválidos deben ser error temprano (parse), no runtime.

## Objetivo

- Primero: definir los helpers ES5 del harness si faltan en el prelude
  del runner (`$MAXINT`, `$MININT`, `$NUMBER`, etc. en `sta.js` real) y
  re-medir; separar artefacto de motor.
- Después: `**` en todas las formas de operandos; targets inválidos de
  `++/--` como error de parseo; coerciones por operador muestreado.

## Criterio de aceptación

- Re-correr los subdirectorios de operadores: mejora medida por operador; residuo ES5 explicado como artefacto o cerrado.
- Compat (187) verde.
