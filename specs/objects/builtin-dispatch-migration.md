# Contrato: migración de despacho `@@type` a prototypes

## status

CONTRATO DEFINIDO (2026-12-02) — la migración todavía no se ejecuta. Este
documento fija el alcance, las invariantes y los criterios medibles para
reemplazar el despacho por `@@type` con búsqueda real en la cadena de
prototipos.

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

## Archivos de referencia

- `src/types/runtime.zig` — `ObjectValue`, `ArrayObject`, `Value`.
- `src/evaluator.zig` / `src/vm.zig` — resolución de propiedades y métodos.
- `src/builtins/builtinObjects.zig` — registro de builtins.
- `src/builtins/object/prototype.zig` — stubs y helpers de prototype.
- `src/environment.zig` — mapas de prototypes y propiedades globales.
- `specs/todos/pendientes/object-model-and-functions.md` — objetivo del modelo.
