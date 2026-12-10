# Test262: Operadores: coerción, targets inválidos y BigInt

## status
🟡 PARCIAL — shifts/bitwise ya tienen ToInt32, pero quedan 277 FAIL por TypeMismatch (153), InvalidAssignmentTarget (56), InvalidIndex (40) y UnsupportedOperator (28), más crashes BigInt en `test262-crash-robustness.md`.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **277**
- Razones dominantes: `error: TypeMismatch`×153, `error: InvalidAssignmentTarget`×56, `error: InvalidIndex`×40, `error: UnsupportedOperator`×28
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

La nueva semántica numérica convive con coerciones legacy incorrectas: objetos con `valueOf`/`toString`/`Symbol.toPrimitive`, operaciones BigInt mezcladas con Number sin TypeError correcto, y targets de asignación/incremento inválidos que deben ser error temprano y no de runtime.

## Objetivo

- Alinear ToPrimitive/ToNumeric por operador, con precedencia y orden de efectos correctos.
- Convertir targets inválidos de `++/--` y asignaciones compuestas relacionados en errores de parseo cuando corresponda.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/expressions/bitwise-and/bigint.js` — `FAIL`: `error: UnsupportedOperator`
- `language/expressions/bitwise-not/S11.4.8_A2.2_T1.js` — `FAIL`: `error: TypeMismatch`
- `language/expressions/bitwise-not/S11.4.8_A3_T1.js` — `FAIL`: `error: TypeMismatch`
- `language/expressions/bitwise-not/S11.4.8_A3_T2.js` — `FAIL`: `error: TypeMismatch`
- `language/expressions/bitwise-not/S11.4.8_A3_T3.js` — `FAIL`: `error: TypeMismatch`
- `language/expressions/bitwise-not/S11.4.8_A3_T4.js` — `FAIL`: `error: TypeMismatch`
- `language/expressions/bitwise-not/S11.4.8_A3_T5.js` — `FAIL`: `error: TypeMismatch`
- `language/expressions/bitwise-not/S9.5_A3.1_T4.js` — `FAIL`: `error: TypeMismatch`

## Criterio de aceptación

- Re-correr las carpetas tocadas: TypeMismatch/Invalid* baja medido; crashes BigInt en cero o derivados a `test262-crash-robustness.md` con repro.
