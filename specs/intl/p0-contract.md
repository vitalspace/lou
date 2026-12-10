# Intl, Date y time zones — contrato P0

## status
🟡 PARCIAL — `Intl` existe y algunos constructores formatean, pero son
implementaciones manuales limitadas a `en-US`/`de-DE`. `Date` usa UTC para
todo el tiempo local. Este documento define el primer corte implementable.

## Objetivo

Que un programa Node típico que use `Intl.NumberFormat`, `Intl.DateTimeFormat`,
`Date` local y zonas IANA obtenga resultados equivalentes en Lou, sin tablas
CLDR propias y sin depender de la red.

## Baseline real

| API | Lou | Node |
|---|---|---|
| `typeof Intl` | `function` | `function` |
| `Intl.NumberFormat` | función | función |
| `Intl.DateTimeFormat` | función, ignora opciones | función |
| `Intl.ListFormat` | `undefined` | función |
| `Intl.RelativeTimeFormat` | `undefined` | función |
| `Intl.DisplayNames` | `undefined` | función |
| `Intl.Locale` | `undefined` | función |
| `Intl.getCanonicalLocales` | `undefined` | función |
| `Intl.supportedValuesOf` | `undefined` | función |
| `new Date(2024, 0, 1).getHours()` | 0 en cualquier `TZ` | hora local |
| `new Intl.DateTimeFormat('en-US', { timeZone: 'UTC' }).format(new Date(0))` | `1/1/1970` | `1/1/1970` |

El shim de ICU (`src/builtins/icu_shim.c`) solo expone normalización,
cambio de mayúsculas y colación. `src/builtins/intl/intl.zig` formatea números
con dos tablas de separadores y fechas con una conversión de días a mano.

## Decisiones de alcance

1. **ICU4C del sistema**, no ICU4X ni tablas CLDR vendidas en el repo. El
   build ya enlaza `icuuc` e `icui18n`; se amplía el shim C.
2. **Una sola fuente de verdad**: `Intl` y los métodos locales de `Date` usan
   ICU. Se elimina la tabla manual de separadores y el formateo `M/D/YYYY`.
3. **P0 es Intl + Date local**. `Temporal` queda para P1: su semántica completa
   (calendarios, zonas, redondeo, desbordes) no cabe en este corte y no se
   declara soportada.
4. **Datos del sistema**. La salida puede variar entre versiones de ICU. Los
   tests solo fijan salidas estables de `en-US`, y para el resto comparan
   estructura (`formatToParts`, `resolvedOptions`) o invariantes.
5. **`globalThis.Intl` debe existir**. Hoy `Intl` solo se resuelve como
   identificador léxico y `globalThis.Intl` es `undefined`. Es un prerrequisito
   de todas las APIs de este documento.
6. **No hay negociación de navegador**: no `Accept-Language`, no DOM, no
   `navigator.languages`. El locale por defecto sale de `LANG`/ICU y cae a
   `en-US` si no hay dato.

## Arquitectura

### 1. Wrapper ICU (`src/builtins/intl/icu.zig` + shim C)

El shim C es la única unidad que incluye headers de ICU. Expone handles
opacos y funciones con buffers UTF-8; Zig nunca ve `UChar` ni structs de ICU.

```c
typedef struct lou_icu_formatter lou_icu_formatter;
lou_icu_formatter *lou_icu_number_open(const char *locale, const char *options_json, int32_t *status);
int32_t lou_icu_number_format(lou_icu_formatter *, double value, uint8_t *out, int32_t cap);
void lou_icu_formatter_close(lou_icu_formatter *);
```

Ese JSON no es la API pública: es un transporte interno para no convertir cada
opción en un parámetro C. El wrapper Zig construye el JSON desde el objeto de
opciones ya validado.

Reglas de memoria:

- Cada handle se registra en `Environment.intl_handles` y se cierra en
  `Environment.deinit`. Los objetos JS viven hasta el cierre del entorno, así
  que no hace falta un finalizer por formateador en P0.
- Toda cadena ICU se convierte a UTF-8 y se duplica en el allocator del
  entorno antes de devolverla.
- Un error ICU se traduce a `RangeError` (opción/locale inválidos) o a
  `TypeError` (receptor incorrecto), nunca a un string vacío.

### 2. Propiedad `Intl`

`Intl` deja de ser una función suelta y pasa a ser un namespace object:

- propiedades no enumerables, writables y configurables para los constructores;
- `Intl.getCanonicalLocales`, `Intl.supportedValuesOf`;
- `globalThis.Intl` con la misma identidad que el binding léxico;
- `Intl.NumberFormat.prototype`, etc., con `constructor` apuntando al
  constructor correcto.

Los constructores se pueden llamar con o sin `new` (comportamiento de Node
para `Intl.*`), y `Intl.NumberFormat.call(...)` no se usa como caso soportado.

### 3. Date local

Se agrega `src/builtins/date/timezone.zig`:

```zig
pub fn offsetMinutesAt(zone: []const u8, epoch_ms: i64) !i32;
pub fn zoneNameAt(zone: []const u8, epoch_ms: i64) ![]const u8;
```

Implementación: `ucal_open(zone)`, `ucal_setMillis`, leer `UCAL_ZONE_OFFSET` +
`UCAL_DST_OFFSET`, dividir por 60000. La zona por defecto se obtiene una vez
con `ucal_getDefaultTimeZone` y se cachea en el entorno.

Reglas:

- `localTimezoneOffsetMinutes()` deja de ser constante y recibe el timestamp.
- `Date` constructor con componentes locales y los setters locales usan dos
  pasadas: offset con el timestamp candidato, conversión, offset recalculado.
  En un hueco de DST se usa el offset posterior al salto; en una hora repetida
  se usa el primero. Es la misma política que ICU para la zona.
- `Date.prototype.toString` produce
  `Www Mmm dd yyyy HH:mm:ss GMT±HHMM (Zone Name)`.
- `toDateString`, `toTimeString` y `toISOString` conservan el formato actual;
  `toLocale*` delega en `Intl.DateTimeFormat`.
- `process.env.TZ` se lee al arrancar. Cambiarlo en runtime no cambia la zona
  ya cacheada en P0; se documenta como limitación y se reevalúa en P1.

### 4. `Intl.NumberFormat`

Handle ICU `UNumberFormat`. Opciones P0, todas validadas antes de abrir ICU:

| Opción | Valores P0 |
|---|---|
| `style` | `decimal`, `percent`, `currency`, `unit` |
| `currency` | ISO 4217 de 3 letras; obligatorio con `style: currency` |
| `currencyDisplay` | `symbol`, `code`, `name`, `narrowSymbol` |
| `unit` | identificador ICU (`meter`, `kilometer`, `byte`, `second`, ...) |
| `unitDisplay` | `long`, `short`, `narrow` |
| `notation` | `standard`, `scientific`, `engineering`, `compact` |
| `compactDisplay` | `short`, `long` |
| `useGrouping` | booleano o `min2`/`auto`/`always` |
| `minimumIntegerDigits` | 1..21 |
| `minimumFractionDigits`, `maximumFractionDigits` | 0..20, min <= max |
| `minimumSignificantDigits`, `maximumSignificantDigits` | 1..21, min <= max |
| `signDisplay` | `auto`, `never`, `always`, `exceptZero`, `negative` |
| `numberingSystem` | `latn`, `arab`, `deva`, ... (ICU) |
| `localeMatcher` | `best fit`, `lookup` |

Métodos: `format`, `formatToParts`, `resolvedOptions`. `formatRange` y
`formatRangeToParts` quedaron implementados en 2026-12-10 con heurística de
partes; los patrones de rango CLDR completos son trabajo posterior
(ver [`format-range-patterns.md`](format-range-patterns.md)).

Casos obligatorios: `NaN`, `Infinity`, `-0`, `0`, negativos, porcentajes,
monedas, unidades, notación compacta y `formatToParts` con tipos
`integer`/`group`/`decimal`/`fraction`/`currency`/`percentSign`/`unit`/
`compact`/`exponentInteger`/`exponentMinusSign`/`exponentSeparator`/`minusSign`.

### 5. `Intl.DateTimeFormat`

Handle ICU `UDateFormat`. Opciones P0:

| Opción | Valores P0 |
|---|---|
| `timeZone` | IANA (`UTC`, `America/New_York`, `Europe/Madrid`, ...); default sistema |
| `calendar` | `gregory`, `buddhist`, `japanese`, `roc`, `iso8601` |
| `numberingSystem` | ICU |
| `hour12` / `hourCycle` | `h11`, `h12`, `h23`, `h24` |
| `dateStyle`, `timeStyle` | `full`, `long`, `medium`, `short` |
| componentes | `weekday`, `era`, `year`, `month`, `day`, `dayPeriod`, `hour`, `minute`, `second`, `fractionalSecondDigits`, `timeZoneName` |

`dateStyle`/`timeStyle` no se combinan con componentes ni entre sí. `month`
acepta `numeric`, `2-digit`, `long`, `short`, `narrow`; `weekday` y `era`
aceptan `long`, `short`, `narrow`; `timeZoneName` acepta `short`, `long`,
`shortOffset`, `longOffset`, `shortGeneric`, `longGeneric`.

Métodos: `format`, `formatToParts`, `resolvedOptions`. `formatRange` y
`formatRangeToParts` quedaron implementados en 2026-12-10 con heurística de
partes; los patrones de rango CLDR completos (campos compartidos en estilos
largos) son trabajo posterior
(ver [`format-range-patterns.md`](format-range-patterns.md)).

`format` acepta `Date` o número (epoch ms). Un `Date` inválido lanza
`RangeError`, no devuelve `Invalid Date`.

`resolvedOptions()` devuelve `locale`, `calendar`, `numberingSystem`,
`timeZone`, `hourCycle`, `hour12` y las opciones de formato efectivamente
usadas. No inventa defaults que ICU no aplicó.

### 6. Resto de `Intl`

- `Intl.ListFormat`: `type` (`conjunction`, `disjunction`, `unit`), `style`
  (`long`, `short`, `narrow`); `format`, `formatToParts`, `resolvedOptions`.
- `Intl.RelativeTimeFormat`: `numeric` (`always`, `auto`), `style`;
  `format(value, unit)`, `formatToParts`, `resolvedOptions`.
- `Intl.DisplayNames`: `type` (`language`, `region`, `script`, `currency`),
  `fallback` (`code`, `none`), `languageDisplay`; `of(code)`,
  `resolvedOptions`.
- `Intl.PluralRules`: reemplaza la heurística actual por `uplrules`; `type`
  (`cardinal`, `ordinal`), `select`, `selectRange` (implementado en 2026-12-10
  con heurística por idioma; la tabla CLDR pluralranges completa está en
  [`format-range-patterns.md`](format-range-patterns.md)), `resolvedOptions`.
- `Intl.Collator`: mantiene la implementación ICU actual; agrega
  `resolvedOptions` y opciones `usage`, `sensitivity`, `ignorePunctuation`,
  `numeric`, `caseFirst`, `collation`.
- `Intl.Segmenter`: usa `ubrk` para grafemas, palabras y frases;
  `segment`, `containing`, `[Symbol.iterator]`, `resolvedOptions`.

`Intl.Locale` queda P1. No se implementa una clase a medias.

## Errores

| Entrada | Resultado |
|---|---|
| locale con sintaxis inválida | `RangeError` |
| `timeZone` inválida | `RangeError` |
| `currency` ausente o inválida | `RangeError` |
| `style`/`type`/`unit` inválidos | `RangeError` |
| receptor incorrecto en `format`/`of` | `TypeError` |
| locale válido sin datos | fallback ICU, sin excepción |

## Tests

Runner `tests/intl/run.sh`:

- ejecuta cada fixture `.js` con Node y `.lou` con Lou, con `TZ` controlado;
- normaliza solo rutas y números de versión, nunca el texto formateado;
- falla si una fixture requiere red.

Matriz mínima:

| Fixture | Cubre |
|---|---|
| `number-format` | decimal, percent, currency, unit, compact, signDisplay, parts |
| `date-format` | estilos, componentes, `timeZone`, parts, invalid date |
| `date-local` | `TZ=UTC`, `TZ=America/New_York`, `TZ=Europe/Madrid`; DST |
| `list-relative-display` | ListFormat, RelativeTimeFormat, DisplayNames |
| `plural-collator-segmenter` | cardinal/ordinal, collation, grapheme/word |
| `locale-errors` | canonicalización, `supportedValuesOf`, RangeError |

Los tests de `date-local` deben incluir el domingo 10 de marzo de 2024 en
`America/New_York` (hueco 02:00–03:00) y el 3 de noviembre de 2024 (hora
repetida), y el cambio de offset de `Europe/Madrid`.

## Etapas de implementación

1. **Infraestructura**: shim C de locale/timezone, wrapper Zig, handles y
   `globalThis.Intl`. Tests unitarios de offset.
2. **Date local**: reemplazar UTC fijo; `toString`/`toDateString`/
   `toTimeString`; setters con DST. Fixture `date-local`.
3. **NumberFormat**: abrir ICU, opciones, `format`/`parts`/`resolvedOptions`.
   Reemplazar la tabla manual.
4. **DateTimeFormat**: opciones, `timeZone`, `format`/`parts`; conectar
   `toLocale*`.
5. **Constructores restantes**: ListFormat, RelativeTimeFormat, DisplayNames,
   PluralRules, Collator, Segmenter.
6. **Endurecer**: `supportedValuesOf`, canonicalización, errores, tests de
   versión de ICU.

## Criterio de salida

- `TZ=America/New_York` y `Date` local coinciden con Node en invierno/verano.
- `new Intl.NumberFormat('de-DE', { style: 'currency', currency: 'EUR' })`
  produce el mismo texto que Node con la misma ICU.
- `DateTimeFormat` respeta `timeZone`, `dateStyle`, `timeStyle` y componentes.
- `formatToParts` reconstruye exactamente `format`.
- `Intl.ListFormat`/`RelativeTimeFormat`/`DisplayNames` existen y tienen
  `resolvedOptions`.
- No hay crashes por locale, zona, opción o fecha inválida.

## Riesgos y preguntas abiertas

- **Versión de ICU**: Node y Lou pueden enlazar ICU distinto. Los tests deben
  usar salidas estables; no comparar `compact`/`currency name` entre versiones.
- **Timezone data**: si el sistema no tiene tzdata, ICU cae a UTC. Hay que
  detectarlo y documentarlo, no fingir que la zona existe.
- **UTF-16**: ICU trabaja en UTF-16; el wrapper debe manejar surrogates y
  offsets de `formatToParts` en unidades UTF-16, como JS.
- **Handles**: un formateador por objeto y cierre al final del entorno. Si se
  agrega GC, hace falta un finalizer.

## Archivos de referencia

- `src/builtins/intl/intl.zig` — implementación actual a reemplazar.
- `src/builtins/icu_shim.c` — punto de extensión C.
- `src/builtins/date/date_utils.zig` — UTC fijo actual.
- `src/builtins/temporal.zig` — P1, no tocar en este corte.
- `specs/todos/pendientes/intl-and-timezones.md` — roadmap general.