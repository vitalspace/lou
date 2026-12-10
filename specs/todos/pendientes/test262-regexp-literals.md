# Test262: Literales regexp residuales

## status
🟡 PARCIAL — `language/literals` está al 91,6%; los 45 FAIL son enteramente `Thrown` en regexp (flags, clases unicode, duplicados ES5).

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **45**
- Razones dominantes: `error: Thrown`×45
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

El motor RegExp ya cubre el grueso; el residual son casos ES5 viejos y detalles de flags/clases. Este spec no debe abrir un motor nuevo: si la causa es de motor, derivar a `specs/01-regex-engine.md` con el repro exacto.

## Objetivo

- Clasificar cada FAIL vivo (flag, clase, duplicado, harness ES5) antes de tocar el motor.
- Subir el porcentaje de literals sin bajar el 91,6% actual.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `language/literals/regexp/7.8.5-1.js` — `FAIL`: `error: Thrown`
- `language/literals/regexp/S7.8.5_A1.1_T2.js` — `FAIL`: `error: Thrown`
- `language/literals/regexp/S7.8.5_A1.3_T2.js` — `FAIL`: `error: Thrown`
- `language/literals/regexp/S7.8.5_A1.3_T4.js` — `FAIL`: `error: Thrown`
- `language/literals/regexp/S7.8.5_A1.3_T5.js` — `FAIL`: `error: Thrown`
- `language/literals/regexp/S7.8.5_A1.3_T6.js` — `FAIL`: `error: Thrown`
- `language/literals/regexp/S7.8.5_A1.4_T2.js` — `FAIL`: `error: Thrown`
- `language/literals/regexp/S7.8.5_A1.5_T2.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr `language/literals/regexp`: FAIL baja medido o queda reclasificado con evidencia por familia.
