# Slots internos como propiedades propias

## status

FASES 1–4 IMPLEMENTADAS (2026-12-10) — fixture `tests/compat/internal-slots`
(VM y AST contra Node). El storage migró a claves `@@`-prefijadas
(Opción A): Set `@@setValues`, Map `@@mapEntries`, WeakMap
`@@weakMapEntries`, WeakSet `@@weakSetValues`, Headers `@@headerEntries`,
Date `@@timestampMs`, y todas las opciones resueltas Intl bajo
`@@<opción>` (la opción `type` usa `@@optType` para no colisionar con el
tag `@@type`). `Intl.Locale` lee sus datos por getters de prototipo
instalados en el bootstrap (`baseName`, `language`, … con receptor
incompatible que lanza). `Error.name`/`constructor` ya no son propios:
viven en los prototipos de cada subtipo (errores no estándar como
`DataCloneError` conservan `name` propio). `hideInternalKeys` queda como
red de seguridad.

FASE 5/B1 IMPLEMENTADA (2026-12-10) — `ObjectValue.slots` es un mapa
separado de `properties`, nunca consultado por el lookup de usuario
(`slotGet`/`slotSet`/`slotHas`/`slotRemove` en `src/types/runtime.zig`).
Migrados a slots: Set, Map, WeakMap, WeakSet, Headers, Date
(`@@timestampMs`, sin descriptor ya) y todas las opciones/datos Intl
(resueltas, `Intl.Locale` y la caché de getters bound `format`/`compare`;
`propString`/`numberPropInt` leen slots primero). `structuredClone`
clona los slots junto a las propiedades, o el clon perdería
`[[SetData]]`/`[[DateValue]]`/…. Verificado contra Node en el fixture
`internal-slots`: `new Set()["@@setValues"] === undefined`, asignar
`set["@@setValues"] = 9` crea una propiedad de usuario independiente y
el conjunto sigue funcionando. Las claves conservan la ortografía
`@@nombre` dentro del mapa de slots (el cambio es el mapa, no el
nombre), así que los greps de auditoría siguen encontrando los sitios.

Pendiente (commits siguientes por builtin, y B2 si Test262 lo exige):
los tags `@@type`/`@@toStringTag` y la maquinaria (`@@native`,
`@@callable`, `@@method`, …) siguen en `properties`, así que
`new Set()["@@type"]` aún devuelve `"Set"`; datos de otros builtins
(`@@primitive` de wrappers, estado de Promise, Temporal, host) también
siguen en `properties`. Relacionado:
[`builtin-dispatch-migration.md`](builtin-dispatch-migration.md) (los tags
`@@type` como internal slots) y
[`weak-collections-gc.md`](weak-collections-gc.md) (las claves débiles no
deben mantener vivo el target; este spec es ortogonal).

FASE 5 RESTANTE IMPLEMENTADA (2026-12-10) — todo el estado interno
`@@…` que quedaba en `properties` migró al mapa `slots` (+450 sitios
literales y los dinámicos: constantes de typed arrays/proxy/iteradores
y helpers `propString`/`propInt`/`propBool`/`boolProp`, `@@step{n}` de
destructuring, `@@deleted:{name}`): tags `@@type`/`@@subtype`, maquinaria
de stubs (`@@native`/`@@callable`/`@@builtin`/`@@method`/`@@static`/
`@@helper`/`@@proto_name`), funciones bound y clases
(`@@target`/`@@bound_*`/`@@class*`/`@@super`/`@@scope`/`@@ctor`),
`@@primitive` de wrappers, Promise y sus reacciones, Temporal, iteradores
y destructuring, y los datos de host (stream/http/ws/fs/eventos/timers/
URL/Blob/Abort). `new Set()["@@type"] === undefined` y asignarlo como
string no afecta al conjunto (fixture `internal-slots`, contra Node).

Lo único que sigue en `properties` por diseño son las claves-símbolo
well-known —`@@iterator`, `@@asyncIterator`,
`@@species`, `@@unscopables`, `@@toPrimitive`, `@@dispose`, …— porque en
ECMAScript son propiedades indexadas por símbolo de verdad, y hasta que
exista un namespace de símbolos separado (B2 propiamente dicho) su
codificación es la clave `@@nombre` en `properties`. Esa codificación
comparte espacio con los strings de usuario: `obj["@@toStringTag"]`
sigue devolviendo el tag. `structuredClone` ya clona slots (incluidos
typed arrays y errores).

`@@toStringTag` se migró a slots (2026-12-10) pese a ser clave-símbolo:
el fallback a slots en el lookup se activa solo cuando la clave proviene
del símbolo well-known (`id` del enum, no de `Symbol.for("toStringTag")`)
en acceso por símbolo (AST y VM), `in` y `Reflect.get/has`; la misma
clave como string devuelve `undefined` (fixture `internal-slots`). Las
entradas `@@toStringTag` de las tablas de `Math`/`JSON`/`Intl` solo se
sirven a claves-símbolo. De paso se corrigió `keyString` de Reflect, que
convertía símbolos por `description` en vez de por `property_key`.

## Problema

Varias builtins guardan su estado en el mapa de propiedades del objeto con
claves que en ECMAScript serían internal slots (`[[SetData]]`,
`[[MapData]]`, `[[DateValue]]`, `[[NumberFormatData]]`, …) o no existirían
como propiedades:

- `Set` guarda el conjunto en `values` (un `ArrayObject`).
- `Map` guarda las entradas en `entries`.
- `Date` guarda el instante en `timestamp_ms`.
- Los formatters Intl guardan cada opción resuelta (`locale`, `style`,
  `minimumFractionDigits`, …) como propiedad propia.
- `Error` guarda `name` como propiedad propia (en Node vive en
  `Error.prototype`).

Consecuencias observables (medidas contra Node 25, ver baseline):

1. **Shadowing de métodos del prototipo.** `new Set().values` devuelve el
   array interno, no `Set.prototype.values`. `new Map().entries` igual.
2. **Lectura de slots como datos de usuario.** `new Date(0).timestamp_ms`
   devuelve `0`; `new Intl.NumberFormat("en").locale` devuelve `"en"`. En
   Node ambas son `undefined`.
3. **`Object.getOwnPropertyNames` filtra los slots.** Aunque ya no son
   enumerables, aparecen en own names (en Node no hay propiedades propias).
4. **`hasOwnProperty` difiere.** `new Error("x").hasOwnProperty("name")` es
   `true` en Lou y `false` en Node.
5. **Colisión string/símbolo.** Las claves internas `@@type`,
   `@@toStringTag`, etc. comparten namespace con los strings de usuario:
   `new Set()["@@type"]` devuelve `"Set"` en Lou y `undefined` en Node,
   porque los symbol keys se almacenan como strings `"@@nombre"` en el
   mismo mapa (ver `symbolPropertyName` en `src/types/runtime.zig`).

## Baseline actual

| Caso | Lou | Node |
|---|---|---|
| `typeof new Set().values` | `object` (array) | `function` |
| `typeof new Map().entries` | `object` | `function` |
| `new Date(0).timestamp_ms` | `0` | `undefined` |
| `new Intl.NumberFormat("en").locale` | `"en"` | `undefined` |
| `Object.getOwnPropertyNames(new Set())` | `["values"]` | `[]` |
| `Object.getOwnPropertyNames(new Intl.NumberFormat())` | 13 claves de opciones | `[]` |
| `new Error("x").hasOwnProperty("name")` | `true` | `false` |
| `new Set()["@@type"]` | `"Set"` | `undefined` |
| `Object.keys(new Set())` | `[]` | `[]` |

Inventario de lecturas/escrituras de los slots con nombre (medido):

| Slot | Clave | Usos en `src/` |
|---|---|---|
| Set | `values` | ~13 (`src/builtins/set/`) |
| Map | `entries` | ~6 (`src/builtins/map/`) |
| Date | `timestamp_ms` | ~18 (`src/builtins/date/`, `intl.zig`) |
| Intl (opciones) | `locale`, `style`, … | ~19 solo para `locale` en `intl.zig` |
| Error | `name`, `message`, `stack` | `src/builtins/error.zig` (estos sí son propiedades spec, no enumerables) |
| Tags | `@@type`, `@@toStringTag`, … | ~143 |

## Invariantes requeridas

- Ningún slot interno es una propiedad propia observable: no aparece en
  `getOwnPropertyNames`/`Reflect.ownKeys`, no es legible por nombre de
  usuario y no sombrea métodos del prototipo.
- `Object.keys`/`for...in`/`JSON.stringify` ya los ignoran (no enumerables);
  esta migración cierra el resto de la superficie.
- Las claves de usuario mediante string nunca colisionan con slots: el
  acceso `obj["@@type"]` no debe revelar el tag interno, y un símbolo
  `Symbol.for("@@type")`… (los símbolos con `property_key` `"@@…"` son
  internos por construcción) no debe mezclar espacios.
- Los métodos first-class deben seguir funcionando:
  `const v = Set.prototype.values; v.call(set)` devuelve un iterador del
  conjunto real (hoy el acceso `set.values` ni siquiera llega al método).
- `Error.name` se resuelve por el prototipo (`TypeError.prototype.name`),
  no como propiedad propia; `message` sí es propia no enumerable.
- Sin regresiones de rendimiento groseras en los paths calientes
  (lookup de métodos, iteración de Set/Map, getters de Date).

## Diseño propuesto

### Opción A (fase 1, incremental): claves `@@`-prefijadas para el storage

Renombrar el storage interno a una clave que el camino de enumeración y de
lookup de propiedades de usuario ya salta:

- `values` → `@@setValues`, `entries` → `@@mapEntries`,
  `timestamp_ms` → `@@timestampMs`, opciones Intl → `@@locale`, etc.
- Actualizar todos los lectores/escritores (inventario arriba).
- El lookup de usuario por `set.values` recorre el prototipo y encuentra el
  método; `getOwnPropertyNames` ya filtra claves `@@` (ver
  `collectKeys` en `src/types/runtime.zig`).
- Costo: mecánico, por builtin y por commit. Limitación: la colisión
  string/símbolo sigue existiendo para quien escriba la clave `@@setValues`
  como string (`set["@@setValues"]` devolvería el array). Aceptable como
  fase 1 porque ya es el convenio de `@@type`/`@@primitive`/`@@bytes`.

### Opción B (fase 2, estructural): mapa de slots separado

Agregar a `ObjectValue` un mapa de internal slots separado de `properties`
(p. ej. `slots: StringArrayHashMapUnmanaged(Value)` con claves cortas sin
prefijo), nunca consultado por el lookup de propiedades de usuario:

- Los builtins leen/escriben slots ahí; `properties` solo tiene datos de
  usuario y propiedades spec (`message`, `length` de typed arrays, …).
- Resuelve también la colisión string/símbolo a nivel de storage: las
  claves de símbolo dejan de necesitar el prefijo `"@@"`… pero eso toca
  `symbolPropertyName` y todos los sitios que comparan contra `"@@iterator"`
  etc. (~143 usos de `@@type`). Es una migración mayor, en dos subfases:
  B1 slots de datos sin lookup de usuario; B2 claves de símbolo reales.
- `freeValue`/ownership: los slots referencian `ArrayObject`s que deben
  seguir registrados en `Environment.arrays/objects` (ya lo están).

### Opción C (descartada): lookup prototipo-antes-que-propio para builtins

Hacer que `findPropertyInChain` saltara la propia si el objeto tiene tag
builtin. Rompe la semántica de propiedades propias asignadas por el usuario
(`set.values = 5` debe ser observable) y esconde el problema en vez de
resolverlo.

## Fases

1. **Set/Map**: renombrar `values`/`entries` a claves `@@` (Opción A),
   actualizar lectores en `set/`, `map/`, `evaluator.zig`, `vm.zig`.
   Fixture: `internal-slots` (métodos first-class vía `call`, acceso por
   nombre devuelve el método, own names vacíos).
2. **Date**: `timestamp_ms` → `@@timestampMs` en `date/` e `intl.zig`
   (lectores en `dateFormatEpochMs`/`epochMsAt` incluidos).
3. **Intl**: opciones resueltas → claves `@@` en `intl.zig` (es el mayor:
   cada `propString(this, "locale")` y cada `properties.put("style", …)`).
   Mantener `hideInternalKeys` como red de seguridad durante la migración.
4. **Error.name por prototipo**: poblar `name` en los prototipos de cada
   subtipo (`Error.prototype.name = "Error"`, etc.), dejar de poner la
   propiedad propia; verificar `ErrorToString` (lee `name` por la cadena).
5. **Opción B**: mapa `slots` en `ObjectValue`; migrar un builtin por
   commit (empezar por Set) y medir. La distinción string/símbolo real
   (B2) solo si Test262 empieza a fallar por esa superficie.
   - B1 hecha (2026-12-10): mapa `slots` + `slotGet`/`slotSet`; migrados
     Set, Map, WeakMap, WeakSet, Headers, Date e Intl (opciones, Locale,
     getters bound), con `structuredClone` clonando slots. Resto por
     builtin: tags `@@type`/`@@toStringTag`, maquinaria de stubs,
     `@@primitive` de wrappers, Promise y datos de host.
   - Resto hecha (2026-12-10): tags, maquinaria de stubs, wrappers,
     Promise, Temporal, iteradores/destructuring y host en slots.
     Solo quedan en `properties` las claves-símbolo well-known
     (`@@iterator`, `@@species`, …), que son propiedades-símbolo
     reales hasta el namespace separado (B2). `@@toStringTag` migró a
     slots con fallback solo para el símbolo well-known en el lookup.

## Matriz de aceptación

| Caso | Esperado |
|---|---|
| `typeof new Set().values` | `function` |
| `Set.prototype.values.call(new Set([1]))` | iterador con `[1]` |
| `typeof new Map().entries` | `function` |
| `new Date(0).timestamp_ms` | `undefined` |
| `new Intl.NumberFormat("en").locale` | `undefined` |
| `Object.getOwnPropertyNames(new Set())` | `[]` |
| `Object.getOwnPropertyNames(new Intl.NumberFormat())` | `[]` |
| `new Error("x").hasOwnProperty("name")` | `false` |
| `new Set()["@@type"]` | `undefined` (hecho: el tag vive en slots). `new Intl.NumberFormat()["@@toStringTag"]` también `undefined` como string; su valor solo es alcanzable vía `Symbol.toStringTag` (fallback well-known en el lookup) |
| `new Set([1])["@@setValues"]` | `undefined`; asignarlo como string crea propiedad de usuario sin tocar el conjunto (B1, cubierto en el fixture) |
| `Object.keys(...)` de todos los anteriores | `[]` (ya pasa) |

Cada fila pasa en `tests/compat/` contra Node y en AST y VM.

## Riesgos

| Riesgo | Mitigación |
|---|---|
| Lectores olvidados que leen la clave vieja y reciben `undefined` en silencio | Grep exhaustivo por clave en cada fase; `zig build test` + compat |
| Código de usuario que (por accidente) dependía del slot legible | Es exactamente el comportamiento a eliminar; fixtures lo fijan |
| Duplicar storage si un path crea el objeto por otro constructor (hay constructores duplicados en `set/constructor.zig` vs `set/set.zig`) | Migrar todos los sitios de creación a la vez por builtin |
| Coste de lookup si B introduce otra tabla | Medir con `bench.sh` antes/después en fixtures de collections |

## Archivos de referencia

- `src/builtins/set/set.zig`, `set_utils.zig`, `constructor.zig`
- `src/builtins/map/map.zig`, `constructor.zig`, `map_utils.zig`
- `src/builtins/date/constructor.zig`, `methods.zig`, `date_utils.zig`
- `src/builtins/intl/intl.zig` (opciones resueltas)
- `src/builtins/error.zig` (`name`/`message`/`stack`)
- `src/types/runtime.zig` (`ObjectValue.properties`, `hideInternalKeys`, `symbolPropertyName`)
- `tests/compat/weak-collections.{js,lou}` (keys ya limpias; este spec cierra own names y shadowing)
