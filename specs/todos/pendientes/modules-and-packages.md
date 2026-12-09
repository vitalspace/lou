# Módulos reales: import/export y packages

## status
🟡 PARCIAL (2026-12-02) — loader relativo/absoluto con caché, ciclos,
re-exports, `import()`, `import.meta` y top-level await; `package.json`
`main`/`exports` con subpaths, wildcards, condiciones `import`/`require`/`node`/
`default` y scoped packages funcionan tanto en ESM como en CommonJS; también
JSON modules con import attributes. Falta `types`/`browser` y otras condiciones
menos comunes, y resultados estables de Test262 `language/module-code`.

## Problema

El loader resuelve módulos relativos/absolutos, cachea por ruta canónica y
soporta ciclos. También busca bare specifiers dentro de `node_modules` y
reconoce extensiones `.ts`; lo que falta es interpretar `package.json`
(`main`/`exports`), subpaths y condiciones.

## Baseline

- `src/ast.zig` tiene `DynamicImportExpression`.
- `src/evaluator.zig` implementa el Module Record: enlace de imports, exports
  vivos, namespace, re-exports, ciclos y `import()` como promesa.
- `src/parser.zig` tiene `parseImportStatement` y `parseExportStatement`.
- `tests/modules/` cubre `basic`, `cycle` y `reexport`; `tests/modules/run.sh`
  compara Lou contra Node.
- Implementado: búsqueda en `node_modules`, extensiones `.ts`/`.mts`/`.cts` y
  `index.ts`, `package.json#main` y `exports` (string, mapa de subpaths,
  wildcards, condiciones `import`/`require`/`node`/`default`) y scoped packages.
- Tests: `tests/modules/package-exports` (ESM: exports, subpath, wildcard,
  main legacy, scoped) y `tests/modules/package-exports-cjs` (require).
- JSON modules ESM (`import data from "./data.json" with { type: "json" }` y
  `await import("./data.json", { with: { type: "json" } })`): el namespace
  expone el valor parseado como `default`; los import attributes se aceptan y
  consumen en el parser. Fixture `tests/modules/json-module`. `require()` de
  JSON ya estaba soportado.

## Objetivo

Un Module Record mínimo pero correcto:

- Resolver especificadores relativos (`./`, `../`) y absolutos.
- Caché por ruta canónica y evaluación única.
- Enlazar imports antes de evaluar; detectar ciclos sin colgarse.
- Soportar `export default`, `export { x as y }`, `export * from`,
  `export * as ns from`.
- `import()` dinámico que devuelve una promesa con el namespace.
- `import.meta` (mínimo `url`).
- Top-level await cuando exista event loop.

## Diseño sugerido

### Module Record

```text
ModuleRecord {
  path,
  ast,
  environment,
  status: unlinked | linking | linked | evaluating | evaluated | errored,
  imports: [specifier, resolved_path, binding],
  exports: [exported_name, local_name_or_reexport],
}
```

### Resolución

1. Relativo/absoluto: resolver contra el directorio del módulo y canonicalizar.
2. Extensiones: `.js`, `.lou`, `.mjs`, `.cjs`; después `index.js`.
3. Paquetes: buscar `node_modules/<pkg>/package.json`, leer `exports`/`main`;
   empezar con `main` y agregar `exports` después.
4. JSON modules solo si se decide explícitamente (no en la primera etapa).

### Evaluación

- DFS con estado `linking` para ciclos; no re-evaluar un módulo `evaluated`.
- Los imports viven en el `Environment` del módulo, no en el global.
- `export` publica bindings vivos; no copiar valores al namespace.
- `import()` debe encolar la carga como job del event loop y resolver/rechazar.

## Tests

- `tests/modules/basic/` con `main.js` + `dep.js`, ejecutado por un runner
  dedicado (el compat runner actual evalúa un solo archivo).
- Casos: default, named, namespace, re-export, ciclo, import dinámico,
  import faltante, error de sintaxis en dependencia.
- Tests unitarios de resolución de paths y del Module Record.

## Criterio de aceptación

- `import { x } from "./dep.js"` funciona con rutas relativas. ✅
- Un ciclo A↔B termina y expone los bindings esperados. ✅
- `const m = await import("./dep.js")` devuelve el namespace. ✅
- `import "./missing.js"` produce un error capturable con ruta. ✅
- Test262 `language/module-code` seleccionados pasan. 🟡 (runner ya no los
  marca SKIP; faltan resultados estables).
- Pendiente: condiciones adicionales (`types`, `browser`) y `exports` con
  patrones más complejos.

## Dependencias

- `runtime-event-loop.md` para top-level await e `import()` async.
- `node-platform-apis.md` para resolución de paquetes/`require`.

## Gotchas

- No implementar `import()` como carga síncrona disfrazada: rompe el orden de
  microtasks.
- El namespace debe ser inmutable y tener `Symbol.toStringTag = "Module"`.
- Los errores de link ocurren antes de ejecutar el módulo.

## Archivos de referencia

- `src/parser.zig` — import/export.
- `src/evaluator.zig` — `DynamicImportExpression`.
- `src/main.zig` — carga del archivo de entrada.