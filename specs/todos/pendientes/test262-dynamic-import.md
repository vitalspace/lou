# Test262: dynamic import() — runner y argumento-expresión

## status
🟡 PARCIAL — progreso: fixtures copiados (`03263df`) 421→434 PASS;
`import(expr)` con specifier general implementado (`9a4b709`:
evaluación síncrona abrupta, ToString rechazado, resolución vía
scope chain) pendiente de re-medición completa. Residual previo:
`async $DONE reported failure`×109 (semántica de módulos/async).

> Corrida fresca 2026-12-10: residual de módulos en `test262-dynamic-import-modules.md`.

## Baseline (2026-12-09)

- `language/expressions/dynamic-import`: 421 PASS / 645 FAIL+CRASH de 1066. Top: `error: ExpectedIdentifier`×335, `error: Thrown`×148. Ej.: `language/expressions/dynamic-import/always-create-new-promise.js` (`UnhandledPromiseRejection: Error: Cannot find module '/`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

1. Artefacto del runner (645 FAIL/`total`): el runner escribe solo la
fuente del test en un tempdir; los fixtures hermanos
(`dynamic-import-module_FIXTURE.js`) no se copian →
`Cannot find module '/tmp/lou-t262-…/…_FIXTURE.js'`.
2. Gap real de parser: `import(obj.err)` →
`error: ExpectedIdentifier` (335): el argumento de ImportCall solo se
acepta como literal/identificador simple, no como expresión general.

## Objetivo

- Runner: copiar el árbol del test (o al menos los `*_FIXTURE.js`
  hermanos y relativos referenciados) al tempdir, o ejecutar el test
  in-place con un archivo ensamblado equivalente.
- Parser/evaluador: aceptar cualquier AssignmentExpression como
  argumento de `import(...)`, con la evaluación y coerción
  ToString de la spec.

## Criterio de aceptación

- Con fixtures copiados, los FAIL por `Cannot find module` desaparecen del subdirectorio.
- Re-correr `language/expressions/dynamic-import`: mejora medida; `ExpectedIdentifier` residual explicado.
- Runner self-test sigue `PASS=4`.
