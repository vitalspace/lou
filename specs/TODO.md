# TODO — RegExp Parity (Lou ↔ JavaScript/Node.js)

> Estado verificado contra Node 25 y `zig-out/bin/lou` el 2026-12-01.
> Las casillas marcadas tienen implementación observable; las pendientes se
> reproducen con los snippets de cada sección.

## Convenciones

- 🔴 **P1 — Critical**: Bloqueante, bugs, missing core functionality
- 🟡 **P2 — High**: Importante para paridad, pero con workaround
- 🔵 **P3 — Medium**: Feature completo, tests existentes parcialmente
- ⚪ **P4 — Low**: Nice-to-have, edge cases poco comunes

---

## Fase 1 — Estabilización (P1-P2)

### P1 — Bugs del engine

- [x] **[B1] \B word boundary edge case** — `specs/04-edge-cases.md:B1`
      Hacer que `\B` coincida en todas las posiciones entre word chars.
      Afecta: `"hello".match(/\B/g)` → debe retornar 4 matches.

- [x] **[B2] Captures en lookahead** — `specs/04-edge-cases.md:B2`
      Preservar capturas dentro de lookahead assertions.
      Afecta: `/(?=(a))\1/.test("a")` → debe ser true.

- [x] **[B3] RegExp constructor hereda flags** — `specs/02-regexp-builtins.md:B3`
      `new RegExp(/foo/gi)` debe heredar flags del regexp original.
      Archivo: `src/builtins/regex/regexp_constructor.zig`

### P2 — Propiedades y métodos faltantes

- [x] **`RegExp.prototype.hasIndices`** — `specs/02-regexp-builtins.md`
      Exponer la propiedad `hasIndices` (d flag) desde el MemberAccess handler.
      Ya existe en `RegExpValue.has_indices`.

- [x] **`RegExp.prototype.toString()`** — `specs/02-regexp-builtins.md`
      Implementar `/regex/[flags].toString()` → `"/regex/flags"`.
      Se puede implementar como:
      ```js
      RegExp.prototype.toString = function() { return "/" + this.source + "/" + this.flags; }
      ```
      O en el `MemberAccess` handler del evaluador.

- [x] **Orden canónico de flags** — `specs/02-regexp-builtins.md`
      Asegurar que `.flags` retorne en orden `"dgimsuvy"`.

- [x] **matchAll incluye capturas** — `specs/03-string-methods.md`
      Los arrays individuales en el iterador de matchAll deben incluir
      grupos capturados y named captures.

- [x] **matchAll requiere /g** — `specs/03-string-methods.md`
      Lanzar TypeError si el regexp no tiene flag `g`.

- [x] **replace con callback** — `specs/03-string-methods.md`
      Aceptar function como segundo argumento:
      ```js
      "hello".replace(/l/g, (m, offset, str) => m.toUpperCase())
      ```

---

## Fase 2 — Paridad básica (P2-P3)

### Named backreferences

- [x] **`\k<name>` en el parser** — `specs/01-regex-engine.md`
      Añadir soporte para `\k<name>` en `parseEscape()` del parser.
      Buscar el nombre en `named_groups` y emitir un `backref` node
      con el índice correspondiente.

### String escapes en el lexer de Lou

- [x] **`\xHH` en strings JS** — `specs/04-edge-cases.md:L1`
      El lexer de Lou debe interpretar `\xHH` como el byte hex
      correspondiente (no como literal).

- [x] **`\uHHHH` en strings JS** — `specs/04-edge-cases.md:L2`
      El lexer de Lou debe interpretar `\uHHHH` como el codepoint
      Unicode correspondiente.

- [x] **Template strings escapes** — `specs/04-edge-cases.md:L3`
      Soportar `\r`, `\f`, `\v` en template strings.

### Unicode property escapes

- [x] **`\p{...}` en parser** — `specs/01-regex-engine.md`
      Implementar:
      - `\p{L}` (letter), `\p{N}` (number), `\p{P}` (punctuation)
      - `\p{ASCII}`, `\p{Alphabetic}`, `\p{Uppercase}`, `\p{Lowercase}`
      - `\P{...}` negación
      - Versión simplificada: tabla de categorías Unicode para BMP

---

## Fase 3 — Paridad completa (P3-P4)

### Symbol methods

- [x] **`RegExp.prototype[Symbol.match]`**
- [x] **`RegExp.prototype[Symbol.replace]`**
- [x] **`RegExp.prototype[Symbol.search]`**
- [x] **`RegExp.prototype[Symbol.split]`**
- [x] **`RegExp.prototype[Symbol.matchAll]`**

Implementados como métodos `@@match`, `@@matchAll`, `@@replace`,
`@@search` y `@@split` en `src/builtins/regex/regexp.zig`, y expuestos vía
`Symbol.*` en la construcción del prototipo.

### d (hasIndices) flag completo

- [x] **indices en RegExp.prototype.exec**
- [x] **indices.groups para named captures**
- [x] **Propagación a matchAll**

El engine genera los datos de índices cuando `has_indices` es true y se
exponen en `exec`, `match` y `matchAll`. `replace` no devuelve arrays de
match, así que el flag `d` no altera su resultado.

### Static RegExp properties

- [x] **`RegExp.$1`..`$9`** — Últimas capturas
      Se guardan en el `Environment` raíz al ejecutar `exec`/`test`.

- [x] **`RegExp.lastMatch`** — `$&`
- [x] **`RegExp.lastParen`** — `$+`
- [x] **`RegExp.leftContext`** — `` $` ``
- [x] **`RegExp.rightContext`** — `$'`
- [x] **`RegExp.input`** — `$_`

Las propiedades con nombre y sus alias `$` funcionan tanto con acceso por
punto (`RegExp.lastMatch`) como por corchetes (`RegExp["$&"]`), también
dentro de funciones anidadas (el evaluador consulta el entorno raíz).

### Inline flags

- [x] **`(?i)`** — Ignore case mode
- [x] **`(?-i)`** — Case sensitive mode
- [x] **`(?m)`**, `(?-m)` — Multiline on/off
- [x] **`(?s)`**, `(?-s)` — DotAll on/off

Soportados en forma global (`(?i)abc`) y con alcance de grupo (`(?i:abc)`).
El compilador propaga el estado de flags por el AST y la VM aplica los bits
inline a literales, `.`, clases, anclas y backreferences.

---

## Fase 4 — Optimización y testing

### Performance

- [x] **Lookbehind optimizado** — Limitar búsqueda a atrás en lugar de
      probar desde posición 0. El compilador calcula la longitud máxima del
      patrón y la VM arranca desde `inicio - max_width`; los patrones sin
      ancho acotado conservan la búsqueda completa.

- [x] **Cache LRU de patrones compilados** — `cache.zig` mantiene un cache
      por entorno raíz, indexado por patrón y flags canónicos, con conteo de
      referencias y LRU de 64 entradas. Los regexps temporales reutilizan el
      programa compilado; los valores sueltos conservan su cache privado.

- [x] **Compilación lazy diferida** — El constructor solo crea el
      `RegExpValue`; el programa se compila en el primer `exec`/`test` y queda
      cacheado para las siguientes operaciones.

### Testing

- [x] **Suite 08: Captures avanzadas** — Captures anidadas, opcionales,
      lookahead con captures, named backrefs `\k<name>`.

- [x] **Suite 09: Sticky flag** — `/y` solo, `/y` con `/g`,
      `lastIndex` en sticky, edge cases.

- [x] **Suite 10: replace avanzado** — Callback replacement,
      `$<name>` named captures, edge cases con `$`` y `$'`.

- [x] **Suite 11: Unicode** — `\p{L}`, `\p{N}`, `\p{P}`, `\p{ASCII}`,
      `\p{Alphabetic}`, `\p{Uppercase}`/`\p{Lowercase}`, `\P{...}`,
      rangos y literales multi-byte, `\uHHHH` y `\u{H...}`.

- [x] **Suite 12: Flags combinados** — `gi`, `gim`, `gimsy`, `gimsuy`,
      `d`/indices, `s`, `m`, `y`, `u`/`v` y propiedades estáticas.

- [x] **Suite 13: Performance** — Entradas de 50 KB, repeticiones acotadas,
      lookbehind al final de cadenas largas, scans globales y alternación.

- [x] **Suite 14: Edge cases del engine** — Cuantificadores anidados,
      backrefs a grupos que no participaron, grupos vacíos,
      alternancia vacía `(|)`, cuantificadores en grupos vacíos.

### Infraestructura

- [x] **README.md en test/** — Documentar cómo añadir suites, formato,
      convenciones, limitaciones de Lou.

- [x] **Gitignore para run_all.js** — `run_all.js` se genera con
      `build_unified.sh`, está en `.gitignore` y ya no se versiona.
