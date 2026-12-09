# Contrato: migración de despacho `@@type` a prototypes

## status

COMPLETADO (2026-12-02) — fases 1–4 ejecutadas. La matriz de prototipos se
verifica en `tests/compat/builtin-prototype-links`; todas las instancias
builtin probadas enlazan su prototype real; los primitivos resuelven a su
wrapper prototype; `Proxy` reenvía `[[GetPrototypeOf]]`; `typeof
Function.prototype` es `function`; `Set`/`Map`/`Boolean` y los tipos Intl, web
y Temporal despachan por la cadena; `size` es accessor en
`Set.prototype`/`Map.prototype`; y el fallback genérico de `@@type` fue
eliminado de los paths de method call (AST y VM). Los `@@type` que quedan en
`evaluator.zig`/`vm.zig` son checks de representación (Buffer, Set al iterar,
Date en ToPrimitive, branding para `Object.prototype.toString`), no despacho
de métodos. Fase 5 (limpieza de tags puramente de despacho) queda documentada
como cierre incremental.

## Problema

Lou resuelve propiedades y métodos de varias formas simultáneas:

1. Búsqueda en la cadena `ObjectValue.prototype`.
2. Tags internos en `properties["@@type"]` (`Set`, `Map`, `Date`, `RegExp`,
   `Error`, `Promise`, typed arrays, `NumberFormat`, etc.).
3. Ramas especiales en `src/evaluator.zig` y `src/vm.zig` por variante de
   `Value` o por tag.
4. Tablas `BuiltinObjectImpl` para métodos estáticos y de prototipo.

Mientras las tres primeras coexistan, un método puede funcionar como
`obj.m()` pero no como `const m = obj.m; m.call(obj)`, y `typeof obj.m` puede
depender de la ruta de evaluación (AST vs VM). El objetivo es que el tag sea
solo un slot interno de datos, nunca el mecanismo de despacho.

## Invariantes del estado final

- Todo objeto tiene `[[Prototype]]` observable y modificable salvo los casos
  que la spec prohíbe (`Object.prototype` con prototipo inmutable).
- La resolución de una propiedad es siempre:
  `propia → prototipo → ... → null`, respetando descriptors y accessors.
- Los primitivos resuelven a su wrapper prototype correspondiente:
  `"".constructor === String`, `(1).__proto__ === Number.prototype`, etc.
- `Object.getPrototypeOf(x) === C.prototype` para todo `x` creado por `C`.
- Los métodos son valores first-class: `C.prototype.m.call(x, ...)` funciona.
- `@@type` puede seguir existiendo como slot interno (p. ej. para identificar
  un proxy o un typed array), pero **ningún path de resolución de método puede
  leerlo para decidir qué hacer**.
- La VM y el evaluador AST obtienen el mismo resultado para el mismo programa.

## Inventario inicial (medido)

Al definir este contrato:

| Métrica | Valor |
|---|---|
| Usos de `"@@type"` en `src/` | 122 |
| Usos de `@@type` en `evaluator.zig` + `vm.zig` | 21 |
| Lecturas `properties.get("@@type")` | 64 |
| Variables `type_tag` en `evaluator.zig` + `vm.zig` | 31 |

Familias de tags detectadas: `Set`, `Map`, `Date`, `RegExp`, `Error` y
subclases, `Promise`, `ArrayBuffer`, `SharedArrayBuffer`, `DataView`,
`TypedArray`, `NumberFormat`, `DateTimeFormat`, `Collator`, `PluralRules`,
`Segmenter`, `Timeout`, `Module`, `Accessor`, `BuiltinMethod`, `Proxy`,
`WeakMap`, `WeakSet`, `Iterator`, `URL`, `Blob`, `File`, `FormData`,
`AbortController`, `AbortSignal`, objetos de Node (`Buffer`, `fs`, `path`,
`os`, `events`) y objetos de usuario.

## Diseño

### Internal slots vs despacho

Separar explícitamente dos conceptos:

- **Internal slot** (se conserva): dato que la implementación necesita para
  identificar la representación nativa. Ejemplo: el tag `TypedArray` de un
  objeto con bytes y offset, o `Proxy` con su target.
- **Despacho** (se elimina): usar ese tag para decidir qué método ejecutar.
  Ejemplo: `if (tag == "Set") { if (m == "add") ... }`.

Regla práctica: si la rama se puede expresar como
`findPropertyInChain(receiver, key)`, es despacho y debe migrar.

### Representación

- `ObjectValue` conserva `prototype: ?*ObjectValue` y `descriptors`.
- `ArrayObject` conserva su `prototype`/`prototype_set` y `extras`.
- Los valores nativos (typed arrays, DataView, ArrayBuffer, RegExp) son
  `ObjectValue` con prototype del constructor correspondiente.
- Los primitivos se boxean solo durante la resolución (`getProperty`), nunca
  se mutan.
- Las tablas `BuiltinObjectImpl.methods` se instalan en el prototype del
  constructor; `statics` solo en el constructor.

### Orden de fases

1. **Medición y candado**
   - Congelar el inventario con un script de grep/documentación.
   - Agregar un test que recorra una matriz de builtins y verifique
     `getPrototypeOf(x) === C.prototype` y `typeof C.prototype.m`.
2. **Plomería de prototypes**
   - Asegurar que cada constructor tenga `.prototype` y `constructor`.
   - Asegurar wrappers de primitivos (`String`, `Number`, `Boolean`,
     `Symbol`, `BigInt`).
   - `Object.setPrototypeOf` sobre `js_object`, arrays y funciones.
3. **Métodos en prototypes**
   - Mover un builtin por commit (Set, luego Map, Date, Error, ...).
   - Mantener el tag como slot mientras exista cualquier rama que lo use.
4. **Reemplazo de ramas**
   - En cada path de acceso, sustituir la cadena de `if (tag == ...)` por
     `getProperty`/`findPropertyInChain`.
   - Eliminar la rama vieja y su tag solo cuando no queden lectores.
5. **Limpieza**
   - Borrar tags que eran puro despacho.
   - Documentar los que quedan como internal slots.

## Matriz de aceptación

Cada fila debe pasar en `tests/compat/` contra Node, y en evaluador AST y VM:

| Caso | Resultado |
|---|---|
| `Object.getPrototypeOf([]) === Array.prototype` | true |
| `Object.getPrototypeOf(new Set()) === Set.prototype` | true |
| `Object.getPrototypeOf(new Map()) === Map.prototype` | true |
| `Object.getPrototypeOf(new Uint8Array()) === Uint8Array.prototype` | true |
| `Object.getPrototypeOf(new Date()) === Date.prototype` | true |
| `Object.getPrototypeOf(/a/) === RegExp.prototype` | true |
| `Object.getPrototypeOf(new Error()) === Error.prototype` | true |
| `Object.getPrototypeOf(Promise.resolve()) === Promise.prototype` | true |
| `typeof Set.prototype.add` | `function` |
| `const add = Set.prototype.add; add.call(new Set(), 1)` | set con 1 |
| `typeof Map.prototype.get` | `function` |
| `typeof Uint8Array.prototype.slice` | `function` |
| `Object.getPrototypeOf(Object.create(null))` | `null` |
| `Object.setPrototypeOf([], null)` seguido de `length` | funciona |
| `Object.setPrototypeOf(function () {}, null)` seguido de `call` | lanza TypeError |
| `Object.getPrototypeOf("") === String.prototype` | true |
| `(1).constructor === Number` | true |
| `typeof Function.prototype` | `function` |
| `Object.getPrototypeOf(new Proxy({}, {})) === Object.prototype` | true |
| `Object.getPrototypeOf(new WeakMap()) === WeakMap.prototype` | true |
| `Object.getPrototypeOf(new String("x")) === String.prototype` | true |

## Puertas de verificación (CI)

- `zig build test`: 0 fallos.
- `tests/modules/run.sh`: 0 fallos.
- Gate de despacho: no puede aumentar el número de lecturas de `@@type`
  usadas para elegir método. Meta final: 0 en `evaluator.zig`/`vm.zig`.
- Gate de prototipos: todas las filas de la matriz pasan.
- Sin crashes ni cambios de salida en los fixtures existentes.

## Riesgos y mitigaciones

| Riesgo | Mitigación |
|---|---|
| Romper typed arrays o DataView | Migrarlos al final; tienen `getMember` centralizado |
| Doble camino AST/VM divergente | Un fixture por caso corre ambos motores |
| Performance de lookup | Medir con `bench.sh` antes de cachear prototypes |
| Tags usados como slots legítimos | Lista explícita y justificada por tag |
| Proxies y accessors | Tests específicos antes de quitar ramas |

## Fase 5: tags conservados como internal slots

Tras eliminar el despacho genérico, `@@type` solo identifica la
representación nativa. Ningún path de resolución de métodos lo lee para
elegir qué ejecutar. Inventario de los tags que se conservan:

| Familia | Tags | Uso legítimo |
|---|---|---|
| Colecciones y builtins | `Set`, `Map`, `WeakMap`, `WeakSet`, `Date`, `Error` (+ `@@subtype`), `Promise`, `BigInt`, `Boolean`, `Number`, `String`, `DisposableStack`, `FinalizationRegistry`, `WeakRef` | brand checks en la implementación nativa |
| Intl / Temporal / web | `Intl`, `NumberFormat`, `DateTimeFormat`, `Collator`, `PluralRules`, `Segmenter`, `Temporal.*`, `URL`, `URLSearchParams`, `Blob`, `File`, `FormData`, `AbortController`, `AbortSignal` | brand checks y acceso a datos internos |
| Node / host | `Buffer`, `Timeout`, `Module` | representación de datos del host |
| Iteradores | `Iterator`, `StringIterator`, `ForInIterator` | estado interno de iteración |
| Maquinaria | `PromiseReaction`, `PromiseAggregateReaction`, `PromiseResolver`, `Accessor`, `BuiltinMethod`, `Proxy` | slots de runtime (accessors, proxies, jobs) |
| Solo tests | `MyType`, `Stats`, `internal` | fixtures unitarios |

Regla de mantenimiento: un tag nuevo solo puede añadirse como internal slot;
si aparece una rama `if (tag == …) { método … }`, debe migrarse a la cadena de
prototipos.

## Archivos de referencia

- `src/types/runtime.zig` — `ObjectValue`, `ArrayObject`, `Value`.
- `src/evaluator.zig` / `src/vm.zig` — resolución de propiedades y métodos.
- `src/builtins/builtinObjects.zig` — registro de builtins.
- `src/builtins/object/prototype.zig` — stubs y helpers de prototype.
- `src/environment.zig` — mapas de prototypes y propiedades globales.
- `specs/todos/pendientes/object-model-and-functions.md` — objetivo del modelo.
