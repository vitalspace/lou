# Intl completo y timezones IANA

## status
🟡 PARCIAL — `PluralRules` y `Segmenter` agregados; siguen pendientes IANA
real, `Date` con timezone local y el resto de Intl.

## Problema

`Intl` expone `NumberFormat`, `DateTimeFormat`, `Collator`, `PluralRules` y
`Segmenter`. `Date` es UTC-only y `Temporal` es un subconjunto UTC-only. Sin
base IANA no hay paridad con Node para fechas, locales ni zonas horarias.

## Baseline

```js
typeof Intl.PluralRules;    // Lou: function, Node: function
typeof Intl.Segmenter;      // Lou: function, Node: function
new Date(0).getHours();     // depende de TZ; Lou usa UTC
```

Ver `tests/compat/intl-expanded.lou` (plurales en/es/fr, segmentación de
palabras/graphemes/oraciones y `toLocaleString`).

- `src/builtins/intl/` registra tres constructores.
- `src/builtins/date/` usa UTC para getters/setters locales.
- `src/builtins/temporal.zig` documenta el subset UTC-only.

## Objetivo

### Intl
- `Intl.PluralRules`, `RelativeTimeFormat`, `ListFormat`, `DisplayNames`,
  `Segmenter`, `Locale`, `DateTimeFormat`/`NumberFormat` con opciones completas.
- `resolvedOptions`, `formatToParts`, `supportedLocalesOf`.
- Cache de formatters y fallback de locale consistente con ICU.

### Date
- Getters/setters locales dependientes de `TZ`/sistema.
- `toString`, `toDateString`, `toTimeString` con offset local.
- DST y fechas ambiguas.

### Temporal
- `ZonedDateTime`, `TimeZone`, `Calendar` con base IANA.
- `Temporal.Now` con zona local.
- Aritmética con DST, `disambiguation`, `offset`, `rounding`.
- Mantener fallback UTC determinista cuando no haya tzdata.

## Implementación sugerida

1. Extender `src/builtins/icu_shim.c` con APIs ICU:
   `uplrules_*`, `ureldatefmt_*`, `ulistfmt_*`, `udispnames_*`, `usegmenter_*`.
2. Reutilizar `ucal`/`TimeZone` para offsets y nombres de zona.
3. Cargar tzdata del sistema (ICU ya la enlaza) y exponer errores claros si falta.
4. Centralizar un `IntlFormatter` cache por locale+opciones.
5. Para Temporal, mapear cada operación a ICU o a un motor de calendario propio.

## Tests

- `tests/compat/intl.js` / `.lou` con `TZ=UTC` para determinismo.
- `tests/compat/intl-timezones.js` / `.lou` con `TZ=America/Mexico_City`.
- Temporal: comparar con Bun (Node aún no lo trae) y guardar `.expected`.
- Casos DST: spring forward, fall back, zonas históricas.

## Criterio de aceptación

- `new Date(0).getHours()` coincide con Node bajo el mismo `TZ`.
- Los formatters nuevos existen y `resolvedOptions()` es estable.
- `Temporal.ZonedDateTime` respeta offset/DST en al menos 3 zonas.
- Sin crashes si falta tzdata: error documentado o fallback UTC explícito.

## Dependencias

- `object-model-and-functions.md` para constructores/prototypes.
- ICU nativo ya está enlazado por `zig build test`.

## Gotchas

- Los tests de locales dependen de la versión de ICU; fijar expectativas o
  comparar contra Node en la misma máquina.
- No usar la hora local de la máquina en tests: siempre `TZ`.
- `Temporal` no es lo mismo que `Date`; no compartir aritmética ingenua.