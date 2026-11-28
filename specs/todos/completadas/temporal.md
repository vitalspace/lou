# Temporal

## status
✅ COMPLETADO (subconjunto UTC-only)

## Implementación
- `src/builtins/temporal.zig`: namespace `Temporal` con `Now`, `PlainDate`, `PlainTime`, `PlainDateTime`, `PlainYearMonth`, `PlainMonthDay`, `Duration`, `Instant`, `ZonedDateTime`, `Calendar` y `TimeZone` (estos dos últimos mínimos).
- Aritmética de calendario ISO reutilizando los helpers Hinnant de `src/builtins/date/date_utils.zig` (ahora públicos).
- Constructores `new Temporal.PlainDate(...)`, métodos estáticos (`from`, `compare`) y métodos de instancia (`add`, `subtract`, `until`, `since`, `with`, `toString`, `equals`, `total`, etc.).
- `src/parser.zig` acepta callees con miembros (`new Temporal.PlainDate(...)`).
- `src/evaluator.zig` construye objetos builtin por miembro y también conserva `new Intl.NumberFormat(...)` usando métodos del namespace.
- `Temporal.Now` usa el reloj UTC del runtime; `Temporal.Now.timeZoneId()` devuelve `"UTC"`.

## Tests
- `tests/compat/temporal.js` / `.lou`: constructores, propiedades, aritmética con constricción de fin de mes, `until` con `largestUnit`, `Duration` (formato, signo, `total`), `PlainYearMonth`, `PlainMonthDay`, `Instant`, `ZonedDateTime` y `Now`.
- Node no implementa Temporal; el runner usa `tests/compat/temporal.expected`, generado con Bun 1.4.5. El `.js` se conserva como fuente del golden.
- `tests/compat/run.sh` y `scripts/compat_tracker.py` prefieren `.expected` cuando existe.

## Limitaciones
- Solo calendario `iso8601` y zona UTC; no hay base de datos IANA ni offsets históricos.
- `Instant` se serializa con precisión de milisegundos; no se implementan opciones de redondeo.
- `Calendar`/`TimeZone` son envoltorios mínimos, no la API completa.