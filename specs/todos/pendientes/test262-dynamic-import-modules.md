# Test262: Dynamic import y semántica de módulos

## status
🟡 PARCIAL — `import(expr)` básico funciona; el residual es semántica de módulos completa (resolución, namespaces, errores abruptos como rechazos, `import.source`/`import.defer` stage-3).

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **543**
- Razones dominantes: `async $DONE reported failure`×265, `error: ExpectedIdentifier`×92, `error: UnexpectedToken`×90, `error: Thrown`×48, `error: ExpectedRParen`×21
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

`$DONE reported failure` (265) domina: importaciones que deben resolver, rechazar o ejecutar módulos con efectos laterales no lo hacen con la semántica correcta. A eso se suman `ExpectedIdentifier` (92) y `UnexpectedToken` (90), en gran parte de la superficie stage-3 (`import.defer`, `import.source`) y de formas sintácticas de módulos.

## Objetivo

- Separar en tres carriles: (1) resolución/ejecución de módulos importados; (2) propagación de abrupt completions como rechazos; (3) superficie sintáctica stage-3, explícitamente fuera de alcance hasta decisión contraria.
- El runner ya copia fixtures; no reabrir artefactos de harness sin evidencia.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/expressions/dynamic-import/assignment-expression/additive-expr.js` — `FAIL`: `async $DONE reported failure`
- `language/expressions/dynamic-import/assignment-expression/array-literal.js` — `FAIL`: `async $DONE reported failure`
- `language/expressions/dynamic-import/assignment-expression/arrow-function.js` — `FAIL`: `async $DONE reported failure`
- `language/expressions/dynamic-import/assignment-expression/await-expr.js` — `FAIL`: `async $DONE reported failure`
- `language/expressions/dynamic-import/assignment-expression/await-identifier.js` — `FAIL`: `async $DONE reported failure`
- `language/expressions/dynamic-import/assignment-expression/call-expr-arguments.js` — `FAIL`: `async $DONE reported failure`
- `language/expressions/dynamic-import/assignment-expression/call-expr-expr.js` — `FAIL`: `error: ExpectedRBracket`
- `language/expressions/dynamic-import/assignment-expression/call-expr-identifier.js` — `FAIL`: `async $DONE reported failure`

## Criterio de aceptación

- Re-correr `language/expressions/dynamic-import`: FAIL baja medido; cada familia stage-3 o queda implementada o queda documentada como fuera de alcance con su lista exacta.
