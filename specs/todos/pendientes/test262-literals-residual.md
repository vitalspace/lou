# Test262: literales residuales (regexp, string)

## status
🟡 PARCIAL — ver baseline. `language/literals` ya es la suite más verde (91,6%).

## Baseline (2026-12-09)

- `language/literals/regexp`: 208 PASS / 32 FAIL+CRASH de 240. Top: `error: Thrown`×16, `Uncaught exception`×16. Ej.: `language/literals/regexp/7.8.5-1.js` (`error: Thrown`).
- `language/literals/string`: 60 PASS / 13 FAIL+CRASH de 73. Top: `error: Thrown`×12, `Uncaught exception`×1. Ej.: `language/literals/string/S7.8.4_A4.1_T1.js` (`error: Thrown`).

Datos completos: [`../test262-fail-report.md`](../test262-fail-report.md).

## Problema

Cola chica: `regexp` 32 FAIL (`Thrown`/`Uncaught exception` a partes
iguales — flags nuevos, clases Unicode, duplicados) y `string` 13
(`Thrown`: escapes/unicode). Sin crashes.

## Objetivo

- Muestrear por flag/escape: si es motor RegExp, va a `specs/01-regex-engine.md`;
  si es literal string, al frente de strings. No abrir motor nuevo desde aquí.

## Criterio de aceptación

- Re-correr `language/literals`: objetivo ≥95% sin bajar el 91,6% actual.
- Compat regexp/string verde.
