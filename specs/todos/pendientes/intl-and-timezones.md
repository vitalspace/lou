# Intl completo y timezones IANA

## status
🟡 PARCIAL — `Date` usa timezone local real vía ICU (con DST) y los
constructores Intl (`DateTimeFormat`, `NumberFormat`, `RelativeTimeFormat`,
`ListFormat`, `DisplayNames`, `Locale`, `PluralRules`, `Segmenter`) están
cableados a ICU con opciones/partes. Sigue pendiente Temporal con IANA.
Los constructores Intl enlazan su `.prototype` real y las instancias
reportan tags `Intl.*` (ver `builtins-completion.md`). El
primer corte ejecutable está en
[`specs/intl/p0-contract.md`](../../intl/p0-contract.md).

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

- `src/builtins/intl/` cablea los constructores a ICU (opciones, `formatToParts`,
  `resolvedOptions`, `supportedValuesOf`, `formatRange(+ToParts)`,
  `PluralRules.selectRange`); `roundingIncrement` se valida como Node
  (mantisa {1,2,5,25}×10^k ≤ 5000, solo con `maximumFractionDigits` 0) y se
  aplica pre-redondeando en `buildNumberParts`.
- `src/builtins/date/` resuelve la zona local por instante vía ICU (`ucal`)
  con DST; fallback UTC si ICU no tiene zona utilizable.
- `src/builtins/temporal.zig` documenta el subset UTC-only; Temporal IANA queda P1.
- `globalThis.Intl` está expuesto.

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

### Temporal (P1, fuera del contrato P0)
- `ZonedDateTime`, `TimeZone`, `Calendar` con base IANA.
- `Temporal.Now` con zona local.
- Aritmética con DST, `disambiguation`, `offset`, `rounding`.
- Mantener fallback UTC determinista cuando no haya tzdata.

## Implementación sugerida

1. Extender `src/builtins/icu_shim.c` con APIs ICU; el detalle de handles,
   opciones y errores está en `specs/intl/p0-contract.md`.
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
- `Temporal.ZonedDateTime` respeta offset/DST en al menos 3 zonas. (P1; el
  contrato P0 no incluye Temporal.)
- Sin crashes si falta tzdata: error documentado o fallback UTC explícito.

## Dependencias

- `object-model-and-functions.md` para constructores/prototypes.
- ICU nativo ya está enlazado por `zig build test`.

## Gotchas

- Los tests de locales dependen de la versión de ICU; fijar expectativas o
  comparar contra Node en la misma máquina.
- No usar la hora local de la máquina en tests: siempre `TZ`.
- `Temporal` no es lo mismo que `Date`; no compartir aritmética ingenua.