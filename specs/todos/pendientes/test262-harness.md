# Test262 conformance harness

## status
🟡 PARCIAL — runner funcional con smoke test, agrupación por feature y
baseline de adopción completo. Corrida fresca 2026-12-10 (HEAD `c6401c5`):
**18.122 PASS / 24.382 (74,3%)**, 6.251 FAIL, 9 CRASH. Detalle en
[`../test262-fail-report.md`](../test262-fail-report.md) y matriz por
subdirectorio en [`../test262-coverage.md`](../test262-coverage.md); los
clusters de fallo viven en specs hijos `test262-*.md` por familia
(array callbacks/search/reduce/mutation, class semantics, compound
assignment, object literals, async generators, generators/yield, loops,
operators, dynamic import modules, super/function/switch, regexp,
timeouts y crashes signal 6).

## Problema

Los 143 fixtures de `tests/compat/` fueron elegidos a mano y no cubren la
especificación. Sin Test262 no se puede decir cuánto falta ni evitar
regresiones semánticas. El runner ya existe; falta convertirlo en una señal
de CI más amplia y estable.

## Baseline

- `tests/compat/`: 187 PASS, 0 FAIL (verificado 2026-12-09 con
  `zig build test`).
- Runner `scripts/test262.py` con self-test verde: `PASS=4 FAIL=0 SKIP=0 CRASH=0`.
- **Baseline de adopción completo (2026-12-09, binario `268d794`)**,
  consolidado (`postfix9`): **17.817 PASS / 24.373 (73,1%)**, crashes 69→27, y
  corrida fresca 2026-12-10 (`test262-fresh`, HEAD `c6401c5`):
  **18.122 PASS / 24.382 (74,3%)**, 6.251 FAIL, **9 CRASH**.
  Detalle en [`../test262-fail-report.md`](../test262-fail-report.md):

  | Suite | Total | PASS | FAIL | CRASH | % PASS |
  |---|---|---|---|---|---|
  | `language/expressions` | 11.293 | 5.615 | 5.648 | 30 | 49,7% |
  | `language/statements` | 9.455 | 3.874 | 5.580 | 1 | 41,0% |
  | `language/literals` | 536 | 491 | 45 | 0 | 91,6% |
  | `built-ins/Array` | 3.089 | 1.175 | 1.876 | 38 | 38,0% |
  | **Total (2026-12-09)** | **24.373** | **11.155** | **13.149** | **69** | **45,8%** |
  | **Total (consolidado)** | **24.373** | **17.817** | **6.529** | **27** | **73,1%** |
  | **Total (fresco 2026-12-10)** | **24.382** | **18.122** | **6.251** | **9** | **74,3%** |

  Por suite (fresco): `language/expressions` 8.405 PASS / 2.891 FAIL / 6 CRASH; `language/statements` 7.760 / 1.693 / 2; `language/literals` 491 / 45 / 0; `built-ins/Array` 1.466 / 1.622 / 1.

  SKIP=0. Generado con el runner por subdirectorios en paralelo (8
  workers); la partición no cambia resultados por test.
- Clusters derivados (specs nuevos, 2026-12-09):
  `test262-class-parser.md`, `test262-async-generators.md`,
  `test262-crash-robustness.md`, `test262-expression-semantics.md`.
- Cobertura completa por subdirectorio: ver
  [`../test262-coverage.md`](../test262-coverage.md) (93 subdirectorios,
  13.218 FAIL+CRASH asignados a un spec responsable; specs detallados
  `test262-computed-property-names`, `test262-loops-head`,
  `test262-try-catch-using`, `test262-dynamic-import`,
  `test262-array-builtins`, `test262-generators-yield`,
  `test262-async-functions`, `test262-operators`,
  `test262-literals-residual`, `test262-statements-residual`).
- Artefacto conocido del runner: `language/expressions/dynamic-import`
  no copia fixtures hermanos al tempdir (645 FAIL por módulo no
  encontrado, no atribuibles al motor sin más prueba); los tests `async`
  con `$DONE` tampoco tienen el helper en el prelude.

## Quick verify (estado actual)

```bash
python3 scripts/test262.py --self-test
python3 scripts/test262.py --test262-dir /tmp/test262-src \
  --suite language/expressions --limit 50 --allow-failures \
  --json /tmp/test262.json
```

## Implementación sugerida

1. Crear `scripts/test262.py` (Python, sin dependencias externas).
2. Aceptar `--test262-dir` o `TEST262_DIR`; no versionar el checkout completo.
3. Leer el frontmatter `/*--- ... ---*/`:
   - `flags: [onlyStrict]`, `[noStrict]`, `[module]`, `[async]`, `[raw]`.
   - `includes: [assert.js, sta.js, ...]`.
   - `features: [...]` para excluir features no soportadas explícitamente.
   - `negative: { phase: parse|resolution|runtime, type: SyntaxError|... }`.
4. Ejecutar cada test en modo sloppy y strict cuando corresponda.
5. Proveer el host object `$262` mínimo: `global`, `evalScript`, `createRealm`,
   `detachArrayBuffer`, `gc` (stubs explícitos si no se soportan).
6. Reportar por carpeta (`language/expressions`, `builtins/Array`, etc.) y por
   feature, con JSON estable y resumen de consola.
7. Cachear resultados por hash de archivo para iterar rápido.
8. Integrar un target opcional `zig build test262` o un comando documentado; no
   bloquear `zig build test` hasta que el baseline sea estable.

## Diseño del reporte

```json
{
  "total": 0,
  "pass": 0,
  "fail": 0,
  "skip": 0,
  "crash": 0,
  "by_category": {
    "language/expressions": { "pass": 0, "fail": 0, "skip": 0 },
    "builtins/Array": { "pass": 0, "fail": 0, "skip": 0 }
  }
}
```

## Orden de adopción

1. `language/expressions`, `language/statements`, `language/literals`.
2. `builtins/Array`, `builtins/Object`, `builtins/String`, `builtins/Number`.
3. `builtins/Promise`, `builtins/Symbol`, `builtins/Set`, `builtins/Map`.
4. `language/module-code` cuando exista el loader.
5. `intl402/` y tests de host al final.

## Gotchas

- Test262 espera prototipos y `Function`; el primer baseline va a fallar masivamente.
  Eso es esperado: sirve para ordenar el trabajo, no para bloquear el merge.
- Los tests `module` usan el loader real; los imports relativos que el runner
  no copia al directorio temporal pueden fallar y deben reportarse como FAIL.
- `$DONOTEVALUATE` y tests negativos son parte del contrato; no ignorarlos.
- No "arreglar" el runner para que un test pase: el runner no debe tener
  semántica de JS.
- Los tests de `async` requieren event loop (`src/event_loop.zig`); ya está
  disponible y se drenan microtasks/timers al terminar.

## Tests del harness

- Smoke test con 4 tests conocidos: pass, negative runtime, strict-only y
  negative parse; hoy `--self-test` da `PASS=4 FAIL=0 SKIP=0 CRASH=0`.
- Reporte JSON sin timings ni rutas absolutas.


## Progreso

- Runner Python autocontenido en `scripts/test262.py`, sin PyYAML.
- Parsea `flags`, `includes`, `features` y `negative.phase/type`.
- Ejecuta variantes sloppy/strict (`onlyStrict`, `noStrict`, default).
- Inyecta harness implícito (`sta.js` + `assert.js`) y los `includes` del test,
  más un `$262` mínimo.
- Verifica negativos de parse y runtime; detecta crashes por señal.
- Salida de consola por test y `--json` estable (sin timings).
- `async` y `module` se ejecutan; el runner solo marca SKIP por flags no
  soportadas o harness ausente.
- Baseline real documentado en README y en este spec.

## Criterio de aceptación

- `python3 scripts/test262.py --suite language --limit 100` produce un reporte
  con pass/fail/skip/crash.
- Los fallos se agrupan por categoría y se pueden reproducir individualmente.
- El baseline queda documentado en `specs/todos/living-tracker.md` o en un
  archivo generado aparte.

## Archivos de referencia

- `scripts/compat_tracker.py` — patrón de runner/reporte existente.
- `tests/compat/run.sh` — normalización y comparación.
- `src/main.zig` — punto de entrada para ejecutar un archivo.