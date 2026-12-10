# Test262: async generators, for-await-of y reanudación de await

## status
🟡 PARCIAL — progreso: `await` drena timers hasta asentarse
(`9ec3af3`) medido: async-generator expr 102→434 PASS, stmt 38→205,
for-await-of 93→1.086 (+993). Residuales: `Thrown` semántico y
`$DONE reported failure` (117) de async-generators/suspensión real a
mitad de statement. Baseline 2026-12-09: `language/expressions/async-generator`
102 PASS / 529 FAIL de 631; `language/statements/async-generator` 38/267 de
305; `language/statements/for-await-of` 93 PASS / 1.141 FAIL de 1.234.
Datos: [`../test262-fail-report.md`](../test262-fail-report.md). Funciones async sin generators: `test262-async-functions.md`. Cobertura: [`../test262-coverage.md`](../test262-coverage.md).

> Corrida fresca 2026-12-10: residual en `test262-async-generators-resume.md`.

## Problema

Hay un bug preexistente (reproducible en `d4707fc`, anterior a esta
corrida) en la reanudación tras `await`: resoluciones vía timer pierden el
valor (`undefined`) y en HTTP el `await` sobre una promesa resuelta en
stream-end a veces no reanuda aunque el `.then` sí corre. Los async
generators y `for await…of` dependen exactamente de esa reanudación.

Artefacto del runner que hay que separar primero: tests `async` que usan
`$DONE()` fallan con `ReferenceError: $DONE is not defined` (15 en
expressions) porque el prelude del runner no lo define. Parte de este
cluster es harness, no motor.

## Objetivo

1. Agregar `$DONE` (y revisar `$262` completo) al prelude de
   `scripts/test262.py`; re-correr un subdirectorio async y separar
   fallos-harness de fallos-motor.
2. Root-cause de la reanudación de `await` (valor perdido / no reanuda)
   con un repro mínimo en callback-style (sin red): timer + async fn.
3. Async generators: `next()`/`return()`/`throw()` con reanudación
   correcta; `for await…of` sobre generadores async e iterables sync.

## Criterio de aceptación

- Repro mínimo de `await` con timer pasa y el fixture HTTP deja de
  necesitar estilo callback por el bug.
- Re-correr `async-generator` y `for-await-of`: mejora medida contra este
  baseline, sin SKIP nuevos que escondan fallos.
- Compat y web siguen verdes (`zig build test`, `tests/web/run.sh`).
