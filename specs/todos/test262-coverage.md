# Test262 — matriz de cobertura de specs (actualizada 2026-12-10)

Cada subdirectorio con FAIL o CRASH en la corrida fresca apunta al spec
responsable de cubrirlo. Los crashes/timeouts además se siguen en
`pendientes/test262-crash-robustness.md` y `pendientes/test262-crashes-signal6.md`
(CRASH=0 transversal).
Fuente: JSON de la corrida fresca `test262-fresh` (HEAD `c6401c5`:
18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

- FAIL+CRASH abiertos: 6.260 (detalle por subdirectorio abajo; la tabla
  histórica completa sigue en `specs/todos/test262-fail-report.md`)

| Subdirectorio | Total | PASS | FAIL+CRASH | CRASH | Spec |
|---|---|---|---|---|---|
| `language/statements/class` | 4451 | 1606 | 2845 | 1 | `test262-class-parser.md` |
| `language/expressions/class` | 4141 | 1465 | 2676 | 0 | `test262-class-parser.md` |
| `built-ins/Array/prototype` | 2814 | 1030 | 1784 | 30 | `test262-array-builtins.md` |
| `language/statements/for-await-of` | 1234 | 93 | 1141 | 0 | `test262-async-generators.md` |
| `language/expressions/dynamic-import` | 1066 | 421 | 645 | 0 | `test262-dynamic-import.md` |
| `language/expressions/object` | 1177 | 590 | 587 | 0 | `test262-computed-property-names.md` |
| `language/expressions/async-generator` | 631 | 102 | 529 | 0 | `test262-async-generators.md` |
| `language/statements/for-of` | 751 | 350 | 401 | 0 | `test262-loops-head.md` |
| `language/expressions/compound-assignment` | 455 | 94 | 361 | 0 | `test262-operators.md` |
| `language/statements/for` | 387 | 99 | 288 | 0 | `test262-loops-head.md` |
| `language/statements/async-generator` | 305 | 38 | 267 | 0 | `test262-async-generators.md` |
| `language/statements/try` | 201 | 73 | 128 | 0 | `test262-try-catch-using.md` |
| `language/expressions/generators` | 294 | 200 | 94 | 0 | `test262-generators-yield.md` |
| `language/statements/generators` | 270 | 188 | 82 | 0 | `test262-generators-yield.md` |
| `language/statements/await-using` | 100 | 27 | 73 | 0 | `test262-try-catch-using.md` |
| `language/statements/with` | 181 | 108 | 73 | 0 | `test262-try-catch-using.md` |
| `language/statements/using` | 81 | 28 | 53 | 0 | `test262-try-catch-using.md` |
| `language/expressions/async-function` | 101 | 52 | 49 | 0 | `test262-async-functions.md` |
| `language/statements/async-function` | 78 | 33 | 45 | 0 | `test262-async-functions.md` |
| `language/statements/function` | 456 | 411 | 45 | 0 | `test262-statements-residual.md` |
| `language/expressions/yield` | 63 | 19 | 44 | 0 | `test262-generators-yield.md` |
| `language/expressions/super` | 94 | 54 | 40 | 0 | `test262-statements-residual.md` |
| `language/statements/for-in` | 119 | 79 | 40 | 0 | `test262-loops-head.md` |
| `built-ins/Array/from` | 47 | 8 | 39 | 6 | `test262-array-builtins.md` |
| `language/expressions/left-shift` | 45 | 10 | 35 | 9 | `test262-operators.md` |
| `language/expressions/exponentiation` | 44 | 11 | 33 | 0 | `test262-operators.md` |
| `built-ins/Array` | 50 | 18 | 32 | 0 | `test262-array-builtins.md` |
| `language/expressions/logical-assignment` | 81 | 49 | 32 | 0 | `test262-operators.md` |
| `language/literals/regexp` | 240 | 208 | 32 | 0 | `test262-literals-residual.md` |
| `language/statements/switch` | 111 | 80 | 31 | 0 | `test262-statements-residual.md` |
| `language/expressions/async-arrow-function` | 64 | 35 | 29 | 0 | `test262-async-functions.md` |
| `language/expressions/right-shift` | 37 | 12 | 25 | 8 | `test262-operators.md` |
| `language/expressions/unsigned-right-shift` | 45 | 21 | 24 | 1 | `test262-operators.md` |
| `language/expressions/less-than-or-equal` | 47 | 24 | 23 | 0 | `test262-operators.md` |
| `language/expressions/bitwise-or` | 30 | 8 | 22 | 0 | `test262-operators.md` |
| `language/expressions/bitwise-xor` | 30 | 9 | 21 | 0 | `test262-operators.md` |
| `language/expressions/modulus` | 40 | 19 | 21 | 2 | `test262-operators.md` |
| `language/expressions/postfix-decrement` | 37 | 16 | 21 | 0 | `test262-operators.md` |
| `language/expressions/postfix-increment` | 38 | 17 | 21 | 0 | `test262-operators.md` |
| `language/expressions/prefix-decrement` | 34 | 13 | 21 | 0 | `test262-operators.md` |
| `language/expressions/prefix-increment` | 33 | 12 | 21 | 0 | `test262-operators.md` |
| `language/expressions/division` | 45 | 25 | 20 | 3 | `test262-operators.md` |
| `language/expressions/greater-than` | 49 | 29 | 20 | 0 | `test262-operators.md` |
| `language/expressions/bitwise-and` | 30 | 11 | 19 | 0 | `test262-operators.md` |
| `language/expressions/greater-than-or-equal` | 43 | 24 | 19 | 0 | `test262-operators.md` |
| `language/expressions/in` | 36 | 18 | 18 | 0 | `test262-operators.md` |
| `language/expressions/instanceof` | 43 | 26 | 17 | 0 | `test262-operators.md` |
| `built-ins/Array/fromAsync` | 95 | 79 | 16 | 0 | `test262-array-builtins.md` |
| `built-ins/Array/length` | 34 | 18 | 16 | 2 | `test262-array-builtins.md` |
| `language/expressions/equals` | 47 | 31 | 16 | 0 | `test262-operators.md` |
| `language/statements/if` | 69 | 53 | 16 | 0 | `test262-statements-residual.md` |
| `built-ins/Array/of` | 16 | 1 | 15 | 0 | `test262-array-builtins.md` |
| `language/expressions/less-than` | 45 | 30 | 15 | 0 | `test262-operators.md` |
| `language/expressions/multiplication` | 40 | 25 | 15 | 0 | `test262-operators.md` |
| `language/expressions/subtraction` | 38 | 23 | 15 | 0 | `test262-operators.md` |
| `language/expressions/optional-chaining` | 38 | 24 | 14 | 0 | `test262-statements-residual.md` |
| `language/literals/string` | 73 | 60 | 13 | 0 | `test262-literals-residual.md` |
| `language/expressions/arrow-function` | 348 | 336 | 12 | 0 | `test262-statements-residual.md` |
| `language/expressions/bitwise-not` | 16 | 4 | 12 | 0 | `test262-operators.md` |
| `language/expressions/does-not-equals` | 38 | 26 | 12 | 0 | `test262-operators.md` |
| `language/expressions/await` | 22 | 12 | 10 | 0 | `test262-async-functions.md` |
| `language/expressions/property-accessors` | 21 | 11 | 10 | 0 | `test262-statements-residual.md` |
| `language/statements/while` | 38 | 28 | 10 | 0 | `test262-statements-residual.md` |
| `language/expressions/import.meta` | 23 | 14 | 9 | 0 | `test262-statements-residual.md` |
| `language/statements/do-while` | 36 | 27 | 9 | 0 | `test262-statements-residual.md` |
| `built-ins/Array/isArray` | 29 | 21 | 8 | 0 | `test262-array-builtins.md` |
| `language/statements/variable` | 178 | 170 | 8 | 0 | `test262-statements-residual.md` |
| `language/expressions/call` | 92 | 85 | 7 | 0 | `test262-statements-residual.md` |
| `language/expressions/unary-minus` | 14 | 7 | 7 | 0 | `test262-operators.md` |
| `language/statements/labeled` | 24 | 18 | 6 | 0 | `test262-statements-residual.md` |
| `language/expressions/logical-not` | 19 | 14 | 5 | 0 | `test262-operators.md` |
| `language/expressions/tagged-template` | 27 | 22 | 5 | 0 | `test262-statements-residual.md` |
| `language/expressions/unary-plus` | 17 | 12 | 5 | 0 | `test262-operators.md` |
| `built-ins/Array/Symbol.species` | 4 | 0 | 4 | 0 | `test262-array-builtins.md` |
| `language/expressions/new.target` | 14 | 10 | 4 | 0 | `test262-statements-residual.md` |
| `language/statements/block` | 21 | 17 | 4 | 0 | `test262-statements-residual.md` |
| `language/statements/const` | 136 | 132 | 4 | 0 | `test262-statements-residual.md` |
| `language/statements/continue` | 26 | 22 | 4 | 0 | `test262-statements-residual.md` |
| `language/statements/let` | 145 | 141 | 4 | 0 | `test262-statements-residual.md` |
| `language/expressions/typeof` | 16 | 13 | 3 | 0 | `test262-statements-residual.md` |
| `language/expressions/coalesce` | 24 | 22 | 2 | 2 | `test262-statements-residual.md` |
| `language/expressions/conditional` | 22 | 20 | 2 | 2 | `test262-statements-residual.md` |
| `language/expressions/delete` | 69 | 67 | 2 | 0 | `test262-statements-residual.md` |
| `language/expressions/logical-and` | 18 | 16 | 2 | 1 | `test262-statements-residual.md` |
| `language/expressions/logical-or` | 18 | 16 | 2 | 1 | `test262-statements-residual.md` |
| `language/expressions/this` | 6 | 4 | 2 | 0 | `test262-statements-residual.md` |
| `language/expressions` | 1 | 0 | 1 | 0 | `test262-statements-residual.md` |
| `language/expressions/assignmenttargettype` | 324 | 323 | 1 | 0 | `test262-statements-residual.md` |
| `language/expressions/comma` | 6 | 5 | 1 | 1 | `test262-statements-residual.md` |
| `language/statements/break` | 20 | 19 | 1 | 0 | `test262-statements-residual.md` |
| `language/statements/empty` | 2 | 1 | 1 | 0 | `test262-statements-residual.md` |
| `language/statements/expression` | 3 | 2 | 1 | 0 | `test262-statements-residual.md` |
| `language/statements/return` | 16 | 15 | 1 | 0 | `test262-statements-residual.md` |
