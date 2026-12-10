# Test262: Super, function declarations/arguments y switch residual

## status
🟡 PARCIAL — 120 FAIL+CRASH, casi todos `Thrown`: `arguments` en funciones, params por defecto que referencian `arguments`, y `super` con bind/call/construct.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **120**
- Razones dominantes: `error: Thrown`×113, `no matching throw`×4, `error: NotAFunction`×1, `error: NotAConstructor`×1, `error: InvalidWithScope`×1
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Son tres familias chicas pero compartidas: (1) `arguments` mapeado/no mapeado y su captura desde defaults; (2) `super` como referencia (bind/call dos veces, constructores con errores); (3) `switch` con efectos laterales en tests de casos. Deben muestrearse por separado porque tienen causas distintas.

## Objetivo

- Fijar repros mínimos por familia; no tocar el dispatch general de llamadas sin evidencia.
- Verificar que `super` conserva receptor y new.target correctos en calls repetidas.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/expressions/function/arguments-with-arguments-fn.js` — `FAIL`: `error: Thrown`
- `language/expressions/function/arguments-with-arguments-lex.js` — `FAIL`: `error: Thrown`
- `language/expressions/function/params-dflt-ref-arguments.js` — `FAIL`: `error: Thrown`
- `language/expressions/super/call-bind-this-value-twice.js` — `FAIL`: `error: Thrown`
- `language/expressions/super/call-bind-this-value.js` — `FAIL`: `error: Thrown`
- `language/expressions/super/call-construct-error.js` — `FAIL`: `error: Thrown`
- `language/expressions/super/call-construct-invocation.js` — `FAIL`: `error: Thrown`
- `language/expressions/super/call-expr-value.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr las tres carpetas: FAIL baja medido; compat de function/super verde.
