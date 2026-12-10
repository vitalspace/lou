# Test262: Compound assignment y actualización de referencias

## status
🔴 ABIERTO — 369 FAIL: mezcla TypeMismatch (142), Thrown (113) y UnexpectedToken (111); es un problema de referencias y de parser a la vez.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **369**
- Razones dominantes: `error: TypeMismatch`×142, `error: Thrown`×113, `error: UnexpectedToken`×111, `error: UnsupportedOperator`×2, `error: InvalidIndex`×1
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Las asignaciones compuestas sobre referencias no resolubles, propiedades con getters/setters, y targets inválidos deben comportarse como en spec (error correcto, en el momento correcto, con efectos laterales correctos). El bloque `UnexpectedToken` sugiere además formas de LHS/target que el parser aún no acepta.

## Objetivo

- Muestrear por familia de LHS (identificador no resoluble, miembro con accesor, destructuring, targets inválidos).
- Alinear lectura/escritura atómica de la referencia: evaluar base una sola vez y propagar el error correcto.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/expressions/compound-assignment/11.13.2-1-s.js` — `FAIL`: `error: Thrown`
- `language/expressions/compound-assignment/11.13.2-10-s.js` — `FAIL`: `error: Thrown`
- `language/expressions/compound-assignment/11.13.2-11-s.js` — `FAIL`: `error: Thrown`
- `language/expressions/compound-assignment/11.13.2-2-s.js` — `FAIL`: `error: Thrown`
- `language/expressions/compound-assignment/11.13.2-20-s.js` — `FAIL`: `error: UnexpectedToken`
- `language/expressions/compound-assignment/11.13.2-21-s.js` — `FAIL`: `error: UnexpectedToken`
- `language/expressions/compound-assignment/11.13.2-22-s.js` — `FAIL`: `error: UnexpectedToken`
- `language/expressions/compound-assignment/11.13.2-23-s.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr `compound-assignment`: FAIL baja medido; los `11.13.2-*` representativos pasan.
