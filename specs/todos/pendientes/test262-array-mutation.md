# Test262: Array mutation/copy methods: splice/slice/concat/push/pop/shift/unshift/fill/copyWithin/reverse/sort

## status
🔴 ABIERTO — `splice` (74/81), `slice` (65/71), `concat` (63/69), `sort` (46/55) y el resto de la familia concentran casi todo su FAIL en Thrown; son métodos con efectos laterales y especies.

## Baseline fresco (2026-12-10, HEAD `c6401c5`)

- FAIL+CRASH abiertos en este cluster: **446**
- Razones dominantes: `error: Thrown`×441, `timeout after 15.0s`×3, `error: InvalidAssignment`×1, `error: UnexpectedToken`×1
- Muestras: corrida integral `test262-fresh` (18.122 PASS / 6.251 FAIL / 9 CRASH sobre 24.382).

## Problema

Estos métodos combinan creación de resultado vía constructor/`Symbol.species`, lectura/escritura de elementos y propiedades, coerción de índices/length, y manejo de holes. Los fallos actuales son en su mayoría `Thrown`, lo que indica desvíos de semántica observable (orden de lectura, atomización de resultados, o errores no propagados correctamente), no solo casos borde aislados.

## Objetivo

- Partir por método usando la tabla de la corrida fresca; atacar primero `splice`, `slice` y `concat`.
- Respetar [[Construct]]/species cuando el receiver es subclase y no romper arrays densos actuales.

## Reproducción

```bash
python3 scripts/test262.py --test262-dir /tmp/opencode/test262 --suite <subcarpeta> --allow-failures
zig build test
```

Muestras de la corrida fresca:

- `built-ins/Array/prototype/concat/15.4.4.4-5-b-iii-3-b-1.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/concat/15.4.4.4-5-c-i-1.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/concat/Array.prototype.concat_array-like-length-to-string-throws.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/concat/Array.prototype.concat_array-like-length-value-of-throws.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/concat/Array.prototype.concat_array-like-negative-length.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/concat/Array.prototype.concat_array-like-primitive-non-number-length.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/concat/Array.prototype.concat_array-like-string-length.js` — `FAIL`: `error: Thrown`
- `built-ins/Array/prototype/concat/Array.prototype.concat_array-like-to-length-throws.js` — `FAIL`: `error: Thrown`

## Criterio de aceptación

- Re-correr cada método tocado y registrar PASS antes/después; `splice`+`slice`+`concat` deben salir de la zona de fallo casi total.
