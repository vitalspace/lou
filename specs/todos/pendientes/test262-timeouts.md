# Test262: Timeouts restantes (no cuelgues del proceso)

## status
🔴 ABIERTO — 41 timeouts en la corrida fresca; el grueso sigue en `built-ins/Array` por rangos de longitud abusivos, más casos `tco-call-args`.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **41**
- Razones dominantes: `timeout after 15.0s`×41
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Un timeout del runner es indistinguible entre bucle infinito, trabajo cuadrático y materialización densa encubierta. Hay que reproducirlos uno a uno con timeout corto y clasificarlos antes de optimizar a ciegas: los de Array suelen ser densificación sobre rangos enormes; los TCO ya tienen trampolín pero pagan `captureEnv` por iteración.

## Objetivo

- Reproducir cada timeout con `--timeout 3` en su subcarpeta; eliminar densificaciones y bucles sin avance.
- Para TCO con captura repetida, medir coste por iteración antes de optimizar.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `built-ins/Array/15.4.5.1-5-1.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/15.4.5.1-5-2.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/S15.4.5.1_A2.1_T1.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/S15.4.5.2_A1_T1.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/S15.4.5.2_A1_T2.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/S15.4.5.2_A3_T3.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/S15.4_A1.1_T10.js` — `FAIL`: `timeout after 15.0s`
- `built-ins/Array/length/15.4.5.1-3.d-3.js` — `FAIL`: `timeout after 15.0s`

## Criterio de aceptación

- Cero timeouts al re-correr las carpetas afectadas con el timeout estándar del runner.
