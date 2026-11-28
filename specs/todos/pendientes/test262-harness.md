# Test262 conformance harness

## status
❌ PENDIENTE

## Problema

No hay una suite de conformidad ECMAScript. Los 108 fixtures de `tests/compat/`
fueron elegidos a mano y no cubren la especificación. Sin Test262 no se puede
decir cuánto falta ni evitar regresiones semánticas.

## Baseline

- `tests/compat/`: 108 PASS, 0 FAIL, 0 SKIP.
- `zig test`: 1,143 tests.
- No existe `tests/test262/` ni un runner que entienda frontmatter de Test262.

## Quick verify (estado actual)

```bash
test -d tests/test262 && echo present || echo missing   # missing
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
- Los tests `module` necesitan un loader real; contarlos como SKIP con causa.
- `$DONOTEVALUATE` y tests negativos son parte del contrato; no ignorarlos.
- No "arreglar" el runner para que un test pase: el runner no debe tener
  semántica de JS.
- Los tests de `async` requieren event loop; al principio se pueden marcar como
  no soportados con una razón.

## Tests del harness

- Unit tests Python para parsear frontmatter, flags y negative phases.
- Smoke test con 5 tests conocidos (1 pass, 1 fail esperado, 1 negative,
  1 strict, 1 skip por feature).
- Verificar que el reporte JSON sea determinista (sin timestamps dentro del hash).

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