# Informe Test262 — baseline de adopción (2026-12-09)

Generado desde los JSON de la corrida con `scripts/test262.py` contra el
binario de `268d794`. Suites de adopción (orden del spec
`pendientes/test262-harness.md`): `language/expressions`,
`language/statements`, `language/literals`, `built-ins/Array`.
SKIP=0 en todo: el runner ejecuta variantes sloppy/strict, `module` y
`async` sin SKIP automático; solo salta por harness ausente (no ocurrió).

## Totales

- Tests: 24373
- PASS: 11155 (45.8%)
- FAIL: 13149 (53.9%)
- CRASH: 69 (0.3%)
- SKIP: 0

## Por suite

| Suite | Total | PASS | FAIL | CRASH | % PASS |
|---|---|---|---|---|---|
| `language/expressions` | 11293 | 5615 | 5648 | 30 | 49.7% |
| `language/statements` | 9455 | 3874 | 5580 | 1 | 41.0% |
| `language/literals` | 536 | 491 | 45 | 0 | 91.6% |
| `built-ins/Array` | 3089 | 1175 | 1876 | 38 | 38.0% |

## Subdirectorios con más FAIL+CRASH

| Subdirectorio | Total | PASS | FAIL+CRASH |
|---|---|---|---|
| `language/statements/class` | 4451 | 1606 | 2845 |
| `language/expressions/class` | 4141 | 1465 | 2676 |
| `built-ins/Array/prototype` | 2814 | 1030 | 1784 |
| `language/statements/for-await-of` | 1234 | 93 | 1141 |
| `language/expressions/dynamic-import` | 1066 | 421 | 645 |
| `language/expressions/object` | 1177 | 590 | 587 |
| `language/expressions/async-generator` | 631 | 102 | 529 |
| `language/statements/for-of` | 751 | 350 | 401 |
| `language/expressions/compound-assignment` | 455 | 94 | 361 |
| `language/statements/for` | 387 | 99 | 288 |
| `language/statements/async-generator` | 305 | 38 | 267 |
| `language/statements/try` | 201 | 73 | 128 |
| `language/expressions/generators` | 294 | 200 | 94 |
| `language/statements/generators` | 270 | 188 | 82 |
| `language/statements/with` | 181 | 108 | 73 |
| `language/statements/await-using` | 100 | 27 | 73 |
| `language/statements/using` | 81 | 28 | 53 |
| `language/expressions/async-function` | 101 | 52 | 49 |
| `language/statements/function` | 456 | 411 | 45 |
| `language/statements/async-function` | 78 | 33 | 45 |
| `language/expressions/yield` | 63 | 19 | 44 |
| `language/statements/for-in` | 119 | 79 | 40 |
| `language/expressions/super` | 94 | 54 | 40 |
| `built-ins/Array/from` | 47 | 8 | 39 |
| `language/expressions/left-shift` | 45 | 10 | 35 |

## Clusters por razón de fallo (top 20)

| FAILs | Suite | Razón (primera línea, normalizada) |
|---|---|---|
| 2250 | `language/expressions` | `error: ExpectedIdentifier` |
| 2140 | `language/statements` | `error: Thrown` |
| 1955 | `language/statements` | `error: ExpectedIdentifier` |
| 1847 | `language/expressions` | `error: Thrown` |
| 1719 | `built-ins/Array` | `error: Thrown` |
| 755 | `language/expressions` | `error: ExpectedPropertyName` |
| 492 | `language/statements` | `error: UnexpectedToken` |
| 426 | `language/statements` | `error: ExpectedSemicolon` |
| 235 | `language/expressions` | `error: UnexpectedToken` |
| 209 | `language/statements` | `error: ExpectedPropertyName` |
| 144 | `language/expressions` | `error: TypeMismatch` |
| 131 | `language/expressions` | `Uncaught exception` |
| 97 | `language/statements` | `error: ExpectedAssign` |
| 77 | `language/statements` | `Uncaught exception` |
| 69 | `CRASH` | `signal 6` |
| 67 | `language/statements` | `error: ExpectedLParen` |
| 66 | `language/expressions` | `error: ExpectedLParen` |
| 56 | `language/expressions` | `error: InvalidAssignmentTarget` |
| 44 | `language/expressions` | `error: ExpectedString` |
| 39 | `built-ins/Array` | `error: UnexpectedToken` |

## Crashes (signal 6): 69

- `built-ins/Array/prototype`: 30
- `language/expressions/left-shift`: 9
- `language/expressions/right-shift`: 8
- `built-ins/Array/from`: 6
- `language/expressions/division`: 3
- `built-ins/Array/length`: 2
- `language/expressions/coalesce`: 2
- `language/expressions/conditional`: 2
- `language/expressions/modulus`: 2
- `language/expressions/comma`: 1
- `language/expressions/logical-and`: 1
- `language/expressions/logical-or`: 1
- `language/expressions/unsigned-right-shift`: 1
- `language/statements/class`: 1

- `built-ins/Array/from/calling-from-valid-1-noStrict.js` (signal 6)
- `built-ins/Array/from/calling-from-valid-1-onlyStrict.js` (signal 6)
- `built-ins/Array/from/calling-from-valid-2.js` (signal 6)
- `built-ins/Array/from/elements-deleted-after.js` (signal 6)
- `built-ins/Array/from/elements-updated-after.js` (signal 6)
- `built-ins/Array/from/mapfn-throws-exception.js` (signal 6)
- `built-ins/Array/length/S15.4.2.2_A2.2_T2.js` (signal 6)
- `built-ins/Array/length/S15.4.2.2_A2.2_T3.js` (signal 6)
- `built-ins/Array/prototype/copyWithin/negative-out-of-bounds-end.js` (signal 6)
- `built-ins/Array/prototype/copyWithin/negative-out-of-bounds-start.js` (signal 6)
- `built-ins/Array/prototype/copyWithin/negative-out-of-bounds-target.js` (signal 6)
- `built-ins/Array/prototype/copyWithin/non-negative-out-of-bounds-end.js` (signal 6)
- `built-ins/Array/prototype/copyWithin/non-negative-out-of-bounds-target-and-start.js` (signal 6)
- `built-ins/Array/prototype/every/15.4.4.16-3-8.js` (signal 6)
- `built-ins/Array/prototype/findLast/maximum-index.js` (signal 6)
- `built-ins/Array/prototype/findLastIndex/maximum-index.js` (signal 6)
- `built-ins/Array/prototype/flat/positive-infinity.js` (signal 6)
- `built-ins/Array/prototype/includes/fromIndex-infinity.js` (signal 6)
- `built-ins/Array/prototype/indexOf/15.4.4.14-3-8.js` (signal 6)
- `built-ins/Array/prototype/indexOf/15.4.4.14-5-13.js` (signal 6)
- `built-ins/Array/prototype/lastIndexOf/15.4.4.15-5-13.js` (signal 6)
- `built-ins/Array/prototype/map/15.4.4.19-3-8.js` (signal 6)
- `built-ins/Array/prototype/reduce/15.4.4.21-9-4.js` (signal 6)
- `built-ins/Array/prototype/reduceRight/15.4.4.22-9-4.js` (signal 6)
- `built-ins/Array/prototype/slice/S15.4.4.10_A2.1_T2.js` (signal 6)
- `built-ins/Array/prototype/slice/S15.4.4.10_A2.1_T3.js` (signal 6)
- `built-ins/Array/prototype/slice/S15.4.4.10_A2.1_T4.js` (signal 6)
- `built-ins/Array/prototype/slice/S15.4.4.10_A2.2_T2.js` (signal 6)
- `built-ins/Array/prototype/slice/S15.4.4.10_A2.2_T3.js` (signal 6)
- `built-ins/Array/prototype/slice/S15.4.4.10_A2.2_T4.js` (signal 6)
- `built-ins/Array/prototype/some/15.4.4.17-3-8.js` (signal 6)
- `built-ins/Array/prototype/splice/S15.4.4.12_A2.1_T2.js` (signal 6)
- `built-ins/Array/prototype/splice/S15.4.4.12_A2.1_T3.js` (signal 6)
- `built-ins/Array/prototype/splice/S15.4.4.12_A2.1_T4.js` (signal 6)
- `built-ins/Array/prototype/splice/S15.4.4.12_A2.2_T3.js` (signal 6)
- `built-ins/Array/prototype/splice/S15.4.4.12_A2.2_T4.js` (signal 6)
- `built-ins/Array/prototype/toSorted/comparefn-called-after-get-elements.js` (signal 6)
- `built-ins/Array/prototype/toSpliced/start-neg-infinity-is-zero.js` (signal 6)
- `language/expressions/coalesce/tco-pos-null.js` (signal 6)
- `language/expressions/coalesce/tco-pos-undefined.js` (signal 6)
- `language/expressions/comma/tco-final.js` (signal 6)
- `language/expressions/conditional/tco-cond.js` (signal 6)
- `language/expressions/conditional/tco-pos.js` (signal 6)
- `language/expressions/division/bigint-complex-infinity.js` (signal 6)
- `language/expressions/division/bigint-toprimitive.js` (signal 6)
- `language/expressions/division/bigint-wrapped-values.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A2.2_T1.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A2.3_T1.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A3_T1.4.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A3_T1.5.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A3_T2.4.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A3_T2.6.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A3_T2.8.js` (signal 6)
- `language/expressions/left-shift/S11.7.1_A5.2_T1.js` (signal 6)
- `language/expressions/left-shift/order-of-evaluation.js` (signal 6)
- `language/expressions/logical-and/tco-right.js` (signal 6)
- `language/expressions/logical-or/tco-right.js` (signal 6)
- `language/expressions/modulus/S11.5.3_A4_T4.js` (signal 6)
- `language/expressions/modulus/bigint-modulo-zero.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A2.2_T1.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A2.3_T1.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A3_T1.4.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A3_T1.5.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A3_T2.4.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A3_T2.6.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A3_T2.8.js` (signal 6)
- `language/expressions/right-shift/S11.7.2_A5.2_T1.js` (signal 6)
- `language/expressions/unsigned-right-shift/S9.6_A1.js` (signal 6)
- `language/statements/class/subclass/builtin-objects/RegExp/regular-subclassing.js` (signal 6)

## Timeouts (15 s): 72

- `built-ins/Array/prototype`: 22
- `language/statements/for`: 9
- `language/statements/for-await-of`: 5
- `built-ins/Array/length`: 4
- `language/expressions/call`: 3
- `language/statements/for-of`: 3
- `language/statements/switch`: 3
- `language/statements/try`: 3
- `language/expressions/tagged-template`: 2
- `language/statements/block`: 2
- `language/statements/if`: 2
- `language/statements/while`: 2
- `built-ins/Array/15.4.5.1-5-1.js`: 1
- `built-ins/Array/15.4.5.1-5-2.js`: 1
- `built-ins/Array/S15.4.5.1_A2.1_T1.js`: 1
- `built-ins/Array/S15.4.5.2_A1_T1.js`: 1
- `built-ins/Array/S15.4.5.2_A1_T2.js`: 1
- `built-ins/Array/S15.4.5.2_A3_T3.js`: 1
- `built-ins/Array/S15.4_A1.1_T10.js`: 1
- `built-ins/Array/property-cast-number.js`: 1
- `language/expressions/optional-chaining`: 1
- `language/expressions/tco-pos.js`: 1
- `language/statements/do-while`: 1
- `language/statements/return`: 1

- `built-ins/Array/15.4.5.1-5-1.js`
- `built-ins/Array/15.4.5.1-5-2.js`
- `built-ins/Array/S15.4.5.1_A2.1_T1.js`
- `built-ins/Array/S15.4.5.2_A1_T1.js`
- `built-ins/Array/S15.4.5.2_A1_T2.js`
- `built-ins/Array/S15.4.5.2_A3_T3.js`
- `built-ins/Array/S15.4_A1.1_T10.js`
- `built-ins/Array/length/15.4.5.1-3.d-3.js`
- `built-ins/Array/length/S15.4.2.2_A2.1_T1.js`
- `built-ins/Array/length/S15.4.2.2_A2.2_T1.js`
- `built-ins/Array/length/S15.4.5.2_A3_T4.js`
- `built-ins/Array/property-cast-number.js`
- `built-ins/Array/prototype/every/15.4.4.16-3-29.js`
- `built-ins/Array/prototype/includes/length-boundaries.js`
- `built-ins/Array/prototype/indexOf/15.4.4.14-3-28.js`
- `built-ins/Array/prototype/indexOf/15.4.4.14-3-29.js`
- `built-ins/Array/prototype/indexOf/15.4.4.14-5-12.js`
- `built-ins/Array/prototype/indexOf/15.4.4.14-5-16.js`
- `built-ins/Array/prototype/indexOf/15.4.4.14-9-9.js`
- `built-ins/Array/prototype/indexOf/length-near-integer-limit.js`
- `built-ins/Array/prototype/lastIndexOf/15.4.4.15-3-28.js`
- `built-ins/Array/prototype/lastIndexOf/15.4.4.15-5-12.js`
- `built-ins/Array/prototype/lastIndexOf/15.4.4.15-5-16.js`
- `built-ins/Array/prototype/lastIndexOf/15.4.4.15-8-9.js`
- `built-ins/Array/prototype/lastIndexOf/length-near-integer-limit.js`
- `built-ins/Array/prototype/map/15.4.4.19-3-28.js`
- `built-ins/Array/prototype/map/15.4.4.19-3-29.js`
- `built-ins/Array/prototype/map/create-non-array-invalid-len.js`
- `built-ins/Array/prototype/push/S15.4.4.7_A3.js`
- `built-ins/Array/prototype/reduceRight/length-near-integer-limit.js`
- `built-ins/Array/prototype/slice/S15.4.4.10_A3_T1.js`
- `built-ins/Array/prototype/slice/S15.4.4.10_A3_T2.js`
- `built-ins/Array/prototype/some/15.4.4.17-3-28.js`
- `built-ins/Array/prototype/some/15.4.4.17-3-29.js`
- `language/expressions/call/tco-call-args.js`
- `language/expressions/call/tco-member-args.js`
- `language/expressions/call/tco-non-eval-function-dynamic.js`
- `language/expressions/optional-chaining/iteration-statement-for.js`
- `language/expressions/tagged-template/tco-call.js`
- `language/expressions/tagged-template/tco-member.js`
- `language/expressions/tco-pos.js`
- `language/statements/block/tco-stmt-list.js`
- `language/statements/block/tco-stmt.js`
- `language/statements/do-while/tco-body.js`
- `language/statements/for-await-of/iterator-close-non-throw-get-method-abrupt.js`
- `language/statements/for-await-of/iterator-close-non-throw-get-method-is-null.js`
- `language/statements/for-await-of/iterator-close-non-throw-get-method-non-callable.js`
- `language/statements/for-await-of/iterator-close-throw-get-method-abrupt.js`
- `language/statements/for-await-of/iterator-close-throw-get-method-non-callable.js`
- `language/statements/for-of/iterator-close-throw-get-method-abrupt.js`
- `language/statements/for-of/iterator-close-throw-get-method-non-callable.js`
- `language/statements/for-of/iterator-next-result-value-attr-error.js`
- `language/statements/for/12.6.3_2-3-a-ii-11.js`
- `language/statements/for/12.6.3_2-3-a-ii-12.js`
- `language/statements/for/12.6.3_2-3-a-ii-14.js`
- `language/statements/for/12.6.3_2-3-a-ii-18.js`
- `language/statements/for/S12.6.3_A1.js`
- `language/statements/for/tco-const-body.js`
- `language/statements/for/tco-let-body.js`
- `language/statements/for/tco-lhs-body.js`
- `language/statements/for/tco-var-body.js`
- `language/statements/if/tco-else-body.js`
- `language/statements/if/tco-if-body.js`
- `language/statements/return/tco.js`
- `language/statements/switch/tco-case-body-dflt.js`
- `language/statements/switch/tco-case-body.js`
- `language/statements/switch/tco-dftl-body.js`
- `language/statements/try/tco-catch-finally.js`
- `language/statements/try/tco-catch.js`
- `language/statements/try/tco-finally.js`
- `language/statements/while/S12.6.2_A1.js`
- `language/statements/while/tco-body.js`

## Muestras verificadas manualmente (2026-12-09)

- `language/expressions/dynamic-import/always-create-new-promise.js`:
  `Cannot find module '/tmp/lou-t262-…/dynamic-import-module_FIXTURE.js'` —
  artefacto del runner (no copia fixtures hermanos al tempdir), no bug
  atribuible al motor sin más prueba.
- `language/expressions/class/accessor-name-inst/computed-err-evaluation.js`:
  `get [thrower()]() {}` → `error: ExpectedIdentifier` en `parseClass`
  (`src/parser.zig`). Gap real de parser: nombres computados en accessors.
- `language/expressions/compound-assignment/11.13.2-1-s.js`:
  `eval('_11_13_2_1 *= 1;')` debe dar `ReferenceError`; Lou sale con
  `error: Thrown` genérico. Muestra del cluster de compound-assignment.
- `built-ins/Array/from/calling-from-valid-1-noStrict.js`: crash reproducible
  (señal 6) ejecutando la fuente ensamblada por el runner.

## Specs derivados

- `pendientes/test262-class-parser.md` (`ExpectedIdentifier` en class)
- `pendientes/test262-async-generators.md` (async generators, for-await-of, `$DONE`)
- `pendientes/test262-crash-robustness.md` (crashes + timeouts)
- `pendientes/test262-expression-semantics.md` (compound-assignment, for/for-of, object, try)
- Detalle por subdirectorio: `pendientes/test262-computed-property-names.md`,
  `test262-loops-head.md`, `test262-try-catch-using.md`,
  `test262-dynamic-import.md`, `test262-array-builtins.md`,
  `test262-generators-yield.md`, `test262-async-functions.md`,
  `test262-operators.md`, `test262-literals-residual.md`,
  `test262-statements-residual.md`; matriz completa en
  `specs/todos/test262-coverage.md`.
