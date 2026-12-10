# Test262: Class semantics residual: elements, dstr, async-gen methods y subclassing

## status
🔴 ABIERTO — tras los fixes de parser/descriptores/privados, quedan 1.637 FAIL+CRASH en `/class/`; la mayoría es `Thrown` semántico (1.180), no sintaxis.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **1637**
- Razones dominantes: `error: Thrown`×1180, `async $DONE reported failure`×300, `error: InvalidIndex`×56, `error: ExpectedIdentifier`×40, `error: UnexpectedToken`×23
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

El residual se concentra en `elements` (678 entre ambas suites) y `dstr` (416), más async-gen methods y subclassing. Son problemas de evaluación: orden de definición, inicializadores, brand checks en contextos anidados, `super`, y errores que deben surgir en el momento exacto de la definición/llamada. `InvalidIndex` (56) en llaves computadas no-string y los `ExpectedIdentifier` restantes (40) son sub-bloques menores dentro del mismo spec.

## Objetivo

- Muestrear por subfamilia (elements, dstr, async-gen-method*, subclass) y fijar la primera divergencia observable de cada una antes de tocar código.
- Mantener lo ya verde: computed names, campos sin `;`, keywords como nombres, descriptores y privados.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/expressions/class/accessor-name-inst-computed-in.js` — `FAIL`: `error: UnexpectedToken`
- `language/expressions/class/accessor-name-inst-computed-yield-expr.js` — `FAIL`: `error: Thrown`
- `language/expressions/class/accessor-name-inst/computed-err-evaluation.js` — `FAIL`: `error: Thrown`
- `language/expressions/class/accessor-name-inst/computed-err-to-prop-key.js` — `FAIL`: `error: Thrown`
- `language/expressions/class/accessor-name-inst/computed-err-unresolvable.js` — `FAIL`: `error: Thrown`
- `language/expressions/class/accessor-name-inst/literal-numeric-binary.js` — `FAIL`: `error: Thrown`
- `language/expressions/class/accessor-name-inst/literal-numeric-octal.js` — `FAIL`: `error: Thrown`
- `language/expressions/class/accessor-name-inst/literal-string-char-escape.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr `language/{expressions,statements}/class`: FAIL medido baja contra 1.637, sin bajar los PASS actuales de ninguna subcarpeta.
