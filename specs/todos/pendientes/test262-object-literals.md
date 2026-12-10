# Test262: Object literals: __proto__, accessors computados y method definitions

## status
🟡 PARCIAL — el frente histórico era sintaxis (computed names), hoy dominan los `Thrown` (176): `__proto__` duplicado/poisoned, errores de ToPropertyKey y definiciones de métodos.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **238**
- Razones dominantes: `error: Thrown`×176, `async $DONE reported failure`×37, `error: InvalidIndex`×8, `error: UnexpectedToken`×6, `error: NotAFunction`×3
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

En literales objeto, la semántica especial de `__proto__` (duplicado, computado, valor no-objeto, prototipo envenenado), los nombres computados con errores abruptos y la definición de métodos/accessors con literales numéricos escapados siguen divergiendo.

## Objetivo

- Cubrir `__proto__` completo (incluido computado y duplicado) sin romper objetos normales.
- Unificar ToPropertyKey para llaves computadas en objetos y clases (compartido con `test262-class-semantics.md`).

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/expressions/object/__proto__-duplicate-computed.js` — `FAIL`: `error: Thrown`
- `language/expressions/object/__proto__-poisoned-object-prototype.js` — `FAIL`: `error: Thrown`
- `language/expressions/object/__proto__-value-non-object.js` — `FAIL`: `error: Thrown`
- `language/expressions/object/__proto__-value-null.js` — `FAIL`: `error: Thrown`
- `language/expressions/object/__proto__-value-obj.js` — `FAIL`: `error: Thrown`
- `language/expressions/object/accessor-name-computed-err-to-prop-key.js` — `FAIL`: `error: Thrown`
- `language/expressions/object/accessor-name-computed-yield-expr.js` — `FAIL`: `error: Thrown`
- `language/expressions/object/accessor-name-computed.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr `language/expressions/object`: FAIL baja medido desde 238; familia `__proto__-*` verde.
