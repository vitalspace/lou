# RegExp test suites

Los suites viven en `specs/regex/` y se ejecutan con el binario de Lou:

```bash
zig build
bash specs/regex/run_all.sh          # cada suite por separado
bash specs/regex/build_unified.sh   # genera specs/regex/run_all.js
./zig-out/bin/lou run specs/regex/run_all.js
```

`run_all.js` es un artefacto generado por `build_unified.sh`; no se versiona.

## Formato de una suite

Cada archivo define `function registerSuite_XX() { ... }` con llamadas a
`test(nombre, actual, esperado)` y termina con el bloque `STANDALONE MODE`
que permite ejecutarlo de forma individual. Los nombres de función usan el
prefijo numérico del archivo (`registerSuite_10` para `10-replace.js`).

Reglas prácticas:

- Un `test` por comportamiento observable; el valor esperado debe coincidir
  con Node.js.
- No comparar detalles internos del engine ni mensajes de error.
- Evitar dependencias entre tests; el estado de `lastIndex` debe reiniciarse
  explícitamente cuando importe.
- Los casos que Lou todavía no soporta se documentan como limitación, no se
  añaden como tests que fallen.

## Cobertura actual

| Suite | Tema |
| --- | --- |
| 01 | básicos |
| 02 | avanzados |
| 03-05 | `exec`, grupos nombrados y bordes |
| 06 | lookaround y `\b`/`\B` |
| 07 | escapes Unicode |
| 08 | capturas |
| 09 | flag sticky |
| 10 | `replace` y reemplazos |
| 11 | propiedades Unicode |
| 12 | flags, índices y estáticos |
| 13 | rendimiento y lookbehind |
| 14 | bordes del engine |

## Limitaciones conocidas

- El motor es byte-oriented; los rangos y literales UTF-8 funcionan, pero
  propiedades exóticas y algunos casos de case-folding Unicode pueden diferir
  de Node.
- La participación de capturas opcionales en repeticiones vacías puede diferir
  de Node (`/(a?)*/.exec("b")[1]`); no se afirma ese detalle en los tests.
- `RegExp` no implementa aún un cache LRU global ni compilación totalmente
  diferida; el cache es por objeto compilado.
