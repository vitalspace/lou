# Test262: semántica de expresiones y statements (residual)

## status
🟡 PARCIAL — baseline 2026-12-09 sobre 24.373 tests (45,8% PASS global).
Este spec junta los clusters semánticos que no son parser de clase
(`test262-class-parser.md`), async (`test262-async-generators.md`) ni
crashes (`test262-crash-robustness.md`).
Datos: [`../test262-fail-report.md`](../test262-fail-report.md).
Cobertura por subdirectorio: [`../test262-coverage.md`](../test262-coverage.md);
specs hijos: `test262-loops-head.md`, `test262-try-catch-using.md`,
`test262-dynamic-import.md`, `test262-array-builtins.md`,
`test262-generators-yield.md`, `test262-operators.md`.

## Baseline por subdirectorio

| Subdirectorio | PASS | FAIL+CRASH | Total |
|---|---|---|---|
| `built-ins/Array/prototype` | 1.030 | 1.784 | 2.814 |
| `language/expressions/object` | 590 | 587 | 1.177 |
| `language/expressions/compound-assignment` | 94 | 361 | 455 |
| `language/statements/for-of` | 350 | 401 | 751 |
| `language/statements/for` | 99 | 288 | 387 |
| `language/statements/try` | 73 | 128 | 201 |
| `language/expressions/generators` | 200 | 94 | 294 |
| `language/statements/with` | 108 | 73 | 181 |
| `language/statements/await-using` / `using` | 55 | 126 | 181 |
| `built-ins/Array/from` | 8 | 39 | 47 |

Razones dominantes fuera de class: `error: Thrown` (1.847 expressions,
2.140 statements, 1.719 Array — aserciones que lanzan: semántica que no
coincide) y errores de parser `UnexpectedToken`/`ExpectedSemicolon`/
`ExpectedAssign`.

Muestra verificada: `compound-assignment/11.13.2-1-s.js` —
`eval('_11_13_2_1 *= 1;')` debe lanzar `ReferenceError`; Lou sale con
`error: Thrown` genérico. El cluster puede tener varias causas
(asignación compuesta sobre referencia no resoluble, `eval` directo,
orden de evaluación de la base); muestrear antes de atribuir.

Artefacto del runner a separar: `language/expressions/dynamic-import`
(421 PASS / 645 FAIL) falla con
`Cannot find module '/tmp/lou-t262-…/dynamic-import-module_FIXTURE.js'`
porque el runner no copia fixtures hermanos al tempdir. Antes de
specgear `import()` hay que copiar el árbol del test o marcar esos tests.

## Objetivo

- Muestrear cada subdirectorio (3–5 tests) y partir en sub-clusters con
  causa raíz; no un mega-fix.
- Orden sugerido por retorno: `compound-assignment` → `for`/`for-of` →
  `Array/prototype` → `object` → residuales (`try`, `with`, `using`).
- Corregir el runner para `dynamic-import` (copiar fixtures) y recién
  entonces medir el motor.

## Criterio de aceptación

- Cada sub-clúster cerrado con mejora medida al re-correr su
  subdirectorio contra este baseline.
- Sin regresión: `language/literals` (491/536) y compat (187) estables.
