# Patrones de rango Intl (formatRange) y getters de prototipo

## status

IMPLEMENTADO (2026-12-10) — fixtures `tests/compat/intl-date-range`,
`intl-format-getters`, `intl-format-range` (VM y AST contra Node):
`DateTimeFormat.formatRange(+ToParts)` usa `UDateIntervalFormat` de ICU
(handle `kind=4` en el shim; para estilos se deriva el skeleton del
patrón del estilo) y asigna `source` comparando ocurrencias/valores con
los formateos individuales; la heurística anterior queda de fallback.
Getters bound instalados para `NumberFormat.prototype.format`,
`DateTimeFormat.prototype.format` y `Collator.prototype.compare`
(caché por instancia, `name === ""`, acceso en el prototipo lanza);
`formatRange` resultó ser método plano en Node (medido), no getter.
`PluralRules.selectRange` usa la tabla CLDR `pluralranges` para
en/es/fr/it/pt/de/pl/ru/uk/be/ar con fallback `other`.
`RelativeTimeFormat.prototype.formatToParts` segmenta el string
formateado (integer/group/decimal/fraction con `unit`, literales
intactos). `NumberFormat.formatRange` conserva su heurística (sin
equivalente C en ICU4C, como preveía la Opción A).

## Problema

ECMA-402 define el formateo de rangos con los *range patterns* de CLDR: por
locale y por conjunto de campos, la librería elige un patrón según qué
campos difieren entre el inicio y el fin, y las partes compartidas se
emiten una sola vez con `source: "shared"`. La implementación actual
(`buildNumberRangeParts`/`buildDateRangeParts` en
`src/builtins/intl/intl.zig`) compone dos formateos independientes con un
separador fijo y solo colapsa sufijos `literal`/`unit` (números) o
`dayPeriod`/`era`/`timeZoneName` (fechas). Los casos con campos compartidos
en estilos largos salen mal, y el separador no varía por locale.

Además, en Node/V8 `format`/`formatRange`/`compare` no son métodos planos
en el prototipo: son *getters* que devuelven la función bound al receptor.
Accederlos sobre el prototipo mismo lanza `TypeError` (receptor
incompatible); sobre una instancia devuelven una función ya enlazada
(`Intl.NumberFormat.prototype.format` sobre una instancia tiene
`name === ""`). Lou expone métodos planos.

## Baseline actual

Medido con Node 25 (`TZ=UTC`), en-US salvo la fila de-DE:

| Caso | Lou | Node |
|---|---|---|
| `dtf(long).formatRange(ene 1, ene 2)` | `January 1, 1970 – January 2, 1970` | `January 1 – 2, 1970` |
| `dtf(long).formatRange(ene 1, feb 1)` | `January 1, 1970 – February 1, 1970` | `January 1 – February 1, 1970` |
| `dtf(long).formatRange(ene 1 1970, ene 1 1971)` | ambos completos | ambos completos ✅ |
| `dtf(short).formatRange(1/1/70, 1/2/70)` | `1/1/70 – 1/2/70` | igual ✅ |
| `dtf(time).formatRange(11:00, 13:00)` | `11:00 AM – 1:00 PM` | igual ✅ |
| `dtf(de, short).formatRange` | `01.01.70 – 02.01.70` | `01.–02.01.70` |
| `Intl.NumberFormat.prototype.format` (acceso) | `function` | **lanza TypeError** |
| `Intl.DateTimeFormat.prototype.format` (acceso) | `function` | **lanza TypeError** |
| `Intl.Collator.prototype.compare` (acceso) | `function` | **lanza TypeError** |
| `new Intl.NumberFormat().format.name` | `"format"` | `""` (bound) |
| `new Intl.RelativeTimeFormat("en").formatToParts` | `undefined` | `function` |

Patrones de partes esperados (en-US, estilo largo):

- Mismo mes, distinto día: `month:January:shared`, `literal:" ":shared`,
  `day:1:startRange`, separador, `day:2:endRange`, `literal:", ":shared`,
  `year:1970:shared`.
- Distinto mes, mismo año: día repetido en ambos rangos, año compartido al
  final. (No es un sufijo/prefijo simple de partes: hay que elegir el
  patrón CLDR según el campo que más difiere a la derecha.)

## Invariantes requeridas

- `formatRange(a, b)` reconstruye exactamente la concatenación de
  `formatRangeToParts(a, b)`; los valores iguales colapsan sin separador.
- Las partes con `source: "shared"` son exactamente los campos de la
  plantilla compartidos según el range pattern del locale.
- El separador y el colapso dependen del locale (p. ej. en-US usa
  U+2009 U+2013 U+2009 en fechas; de-DE usa el punto del patrón `dd.MM.yy`).
- Acceder `Intl.NumberFormat.prototype.format` (y equivalentes) lanza
  `TypeError`; accederlo sobre una instancia devuelve la función bound
  (`name === ""`, `length` según la spec) que sigue funcionando desacoplada:
  `const f = nf.format; f(3)`.
- `PluralRules.selectRange` usa la tabla CLDR *pluralranges* por locale
  (par categoría-inicio/categoría-fin → categoría) con fallback `other`;
  hoy es heurística por idioma que solo acierta los casos del fixture.
- `RelativeTimeFormat.prototype.formatToParts` existe con partes
  `literal`/`unit` como Node.

## Diseño propuesto

### Opción A (recomendada): `UDateIntervalFormat` de ICU vía el shim C

ICU4C ya implementa los range patterns de CLDR en C:
`udtitvfmt_open(locale, skeleton, tzID, status)` +
`udtitvfmt_format` + `UFormattedDateInterval` con posiciones de campo
(`udateintervalformat.h`, enlazado vía `icui18n`, sin C++).

1. Extender `src/builtins/icu_shim.c` con un handle de intervalo análogo a
   `lou_icu_formatter`: apertura con skeleton y zona, `format(from, to)`
   devolviendo texto + spans de campos UTF-16.
2. Skeleton: para opciones por componentes, el que ya construye
   `buildDateSkeleton` en `intl.zig`. Para `dateStyle`/`timeStyle` no hay
   skeleton directo: derivarlo con `lou_icu_best_pattern(locale, styleSkeleton)`
   (ya existe) igual que hace V8 al crear el formatter.
3. Mapear spans a partes ECMA-402 (`datePartType` ya existe) y asignar
   `source` según el campo caiga antes del separador del patrón, después,
   o sea compartido (los campos del patrón fuera de `{0}`/`{1}`).
4. `formatRange` = unión de las partes; mantener `normalizeAmPmSpace`
   para el string final como hace `format`.
5. NumberFormat no tiene equivalente C en ICU4C (`unumf_formatRange` no
   existe); su heurística actual acierta los patrones comunes
   (decimal/currency/percent/unit en en/de) y queda como está, con tests
   que fijen los casos en/de/fr/es. Si aparece un caso CLDR que no cuble,
   se documenta en vez de fingir.

### Opción B: tabla propia de range patterns

Implementar en Zig la selección de patrón de CLDR (por locale: en, de, fr,
es + fallback) a partir de las partes de ambos extremos. Es la lógica de
V8/SpiderMonkey reimplementada: correcta para los locales de la tabla,
muda para el resto. Solo si la Opción A resulta inviable por el mapeo
skeleton↔style.

### Getters de `format`/`formatRange`/`compare`

En ECMA-402, `NumberFormat.prototype.format` es un accessor que hace
`boundFormat` sobre el receptor (y valida el slot interno, lanzando si el
receptor es el prototipo). Implementación:

1. Instalar en los prototipos Intl un accessor `get format` (stub con
   `@@native = "Accessor"` como `size` de Set/Map) cuyo getter:
   - valida el receptor (tag + brand); si es el propio prototipo o no es
     instancia → `TypeError` con el mensaje de Node/Unwrap*.
   - devuelve un objeto función bound (`makeBoundFunction` ya existe) con
     el receptor fijado, `name === ""` y el `length` de la spec.
2. `formatRange` igual; `Collator.prototype.compare` igual (su getter es
   el built-in de V8, mensaje `Method get Intl.Collator.prototype.compare
   called on incompatible receiver …`).
3. Riesgo principal: la VM y el evaluador deben tratar el accessor en el
   camino genérico de `get_prop` sin romper los métodos planos actuales
   (`nf.format(…)` pasa hoy por stub de prototipo). Hacerlo por constructor
   (NumberFormat primero) con fixture dedicado.

### `PluralRules.selectRange`: tabla pluralranges

- Transcribir de CLDR (`pluralranges.xml`) las entradas de los locales que
  `pluralCategory` modela (en, es, fr, it, pt, pl, ru/uk/be, ar) y dejar el
  fallback `other` para el resto, documentando la cobertura.
- La tabla es pequeña (decenas de entradas por locale); el fixture actual
  (`intl-format-range`) ya fija en/ru/ar/pl.

## Fases

1. **ICU interval format en el shim**: handle + `formatDateIntervalOnce`
   en `src/builtins/intl/icu.zig`, con test unitario contra Node en-US.
2. **DateTimeFormat.formatRange(+ToParts) sobre ICU**: reemplazar
   `buildDateRangeParts`; mantener la heurística como fallback si ICU no
   abre. Fixture nuevo `intl-date-range` con la matriz de arriba + de-DE.
3. **Getters de formato**: NumberFormat (`format`, `formatRange`), luego
   DateTimeFormat y Collator. Fixture `intl-format-getters`.
4. **`selectRange` con tabla pluralranges** para los locales modelados.
5. **`RelativeTimeFormat.formatToParts`** (referencia cruzada a
   `p0-contract.md` §6): partes desde el formato actual.

## Matriz de aceptación

| Caso | Esperado |
|---|---|
| `dtf(long).formatRange(ene 1, ene 2)` en-US | `January 1 – 2, 1970` |
| `dtf(long).formatRange(ene 1, feb 1)` en-US | `January 1 – February 1, 1970` |
| `dtf(de, short).formatRange(ene 1, ene 2)` | `01.–02.01.70` |
| Partes de ambos casos largos | `source` compartida en mes/año según corresponda |
| `Intl.NumberFormat.prototype.format` | lanza `TypeError` |
| `const f = nf.format; f(1234.5)` | `1,234.5`, `f.name === ""` |
| `Intl.Collator.prototype.compare` (acceso) | lanza `TypeError` |
| `pr.selectRange` en/ru/ar/pl (casos del fixture) | igual que Node |
| `new Intl.RelativeTimeFormat("en").formatToParts(-1, "day")` | partes como Node |
| Casos ya verdes del fixture `intl-format-range` | sin regresión |

## Riesgos

| Riesgo | Mitigación |
|---|---|
| El skeleton de `dateStyle` no reproduce el patrón de V8 | Derivar skeleton con `bestPattern` por locale; comparar contra Node por locale en el fixture |
| ICU del sistema ≠ ICU de Node (versiones CLDR distintas) | Fijar solo patrones estables entre versiones (en/de cortos y largos) |
| Los getters rompen el despacho actual de `nf.format(…)` en AST/VM | Migrar un constructor por commit, fixture por constructor |
| Handles ICU sin cerrar | Registrar en `Environment.intl_handles` como el resto (ver `p0-contract.md`) |

## Archivos de referencia

- `src/builtins/intl/intl.zig` (`buildDateRangeParts`, `buildNumberRangeParts`, `buildDateSkeleton`)
- `src/builtins/intl/icu.zig` y `src/builtins/icu_shim.c` (nuevo handle de intervalo)
- `src/builtins/intl/supported_values.zig` (datos por locale existentes)
- `specs/intl/p0-contract.md` (§4–§6: métodos P1 hoy implementados en heurística)
- `tests/compat/intl-format-range.{js,lou}` (regresión a mantener verde)
