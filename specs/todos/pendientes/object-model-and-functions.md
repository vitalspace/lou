# Object model, prototypes and Function

## status
🟡 PARCIAL (2026-12-02) — prototipos observables, descriptores, `instanceof` de usuario, `Function`, `new.target`, `Symbol` y `arguments` listos; los métodos genéricos de typed arrays/ArrayBuffer/DataView ahora son first-class y `Object.setPrototypeOf` funciona sobre arrays/funciones. Las instancias de `Set`, `Map`, `WeakMap`, `WeakSet`, `Date`, `Error`/subtipos, `Promise`, wrappers y typed arrays ya tienen su prototype real; los primitivos resuelven a su wrapper prototype y la matriz de aceptación pasa en `tests/compat/builtin-prototype-links`. `class X extends Array` funciona: `super()` adopta los internals del builtin y los métodos respetan `Symbol.species` (fixture `array-subclass`). El fallback genérico de despacho por `@@type` ya fue eliminado de los paths de method call; los tags restantes son slots internos de representación.

## Problema

Lou no tiene un modelo de prototipos observable. Las builtins se despachan por
`@@type`, `Array.prototype` es `undefined` y no existen `Object.getPrototypeOf`,
`defineProperty`/`defineProperties` ni el constructor `Function`. Esto bloquea
librerías, herencia de builtins, feature detection y gran parte de Test262.

## Baseline

```js
console.log(typeof Array.prototype);          // Lou: object, Node: object
console.log(typeof Object.getPrototypeOf);    // Lou: function, Node: function
console.log(typeof Object.defineProperties);  // Lou: function, Node: function
console.log(typeof Function);                 // Lou: function, Node: function
```

`src/types/runtime.zig` tiene `ObjectValue` con `StringArrayHashMapUnmanaged`
de propiedades. `BuiltinObjectImpl` aporta `name`, `methods` y `properties`;
ahora `ObjectValue` también guarda `prototype` y un mapa de descriptors.

## Progreso

Implementado en esta etapa:

- `ObjectValue.prototype` real y búsqueda en cadena (propia → prototipo).
- `Object.prototype`, `Array.prototype` y `Function.prototype` bootstrapeados;
  `Array.prototype.constructor === Array` y `Object.prototype.constructor === Object`.
- `Object.getPrototypeOf`, `Object.setPrototypeOf`, `Object.create`,
  `Object.defineProperty`, `Object.defineProperties`.
- Descriptores de datos y accessors con `writable`/`enumerable`/`configurable`;
  `Object.keys`, `for...in`, `JSON.stringify` y `Reflect.ownKeys` respetan
  enumerabilidad; `Object.getOwnPropertyNames` incluye no enumerables.
- `Object.freeze`/`seal`/`preventExtensions` coherentes con asignación y
  redefinición de propiedades.
- Funciones declaradas con `.prototype` estable, `constructor` y `name`.
- `new Foo()` enlaza la instancia con `Foo.prototype`; `instanceof` recorre la
  cadena para funciones y clases de usuario.
- Métodos builtin de `Array.prototype` first-class: `typeof` es `function` y
  funcionan `.call`/`.apply`/`.bind` (incluido `const f = Array.prototype.map`).
- Constructor global `Function` y `new Function(...)`; el body se parsea en
  el scope global y el AST se retiene en el arena raíz.
- `new.target` dentro de funciones/constructores, heredado por arrow functions;
  `undefined` en llamadas normales.
- `Function.prototype.toString`, `Function.prototype.constructor` y helpers
  `call`/`apply`/`bind` sobre stubs de prototipo.
- `.prototype` estable para `String`, `Number`, `Boolean`, `BigInt`, `Date`,
  `RegExp`, `Map`, `Set`, `Promise`, errores, typed arrays, etc.; constructor
  enlazado y métodos first-class vía `call`.
- `Symbol` completo: constructor, `Symbol.for`/`Symbol.keyFor`, símbolos
  well-known con descripción `Symbol.*`, `Symbol.prototype.toString/valueOf`,
  claves de propiedad simbólicas (`@@iterator`) y errores de `new Symbol`.
- `arguments` real por función no-arrow, tanto en evaluator como en la VM.
- Declaraciones `var`/`let`/`const` con lista de declaradores e inicializador
  opcional (`var a, b = 1, c;`), manteniendo el rechazo de `let =`.
- Fixtures `object-prototypes`, `function-constructor`, `new-target`,
  `builtin-prototypes`, `reference-errors`, `symbols`, `arguments` y tests Zig.

Pendiente:

- Sustituir el despacho `@@type` restante por métodos en prototypes. El
  contrato completo, invariantes y matriz de aceptación están en
  [`specs/objects/builtin-dispatch-migration.md`](../../objects/builtin-dispatch-migration.md).

Hecho el 2026-12-02:

- Métodos genéricos sobre prototipos de typed arrays, `ArrayBuffer` y
  `DataView` (`Uint8Array.prototype.slice.call(...)`, etc.). El objeto
  `TypedArray` de métodos no estaba registrado entre los builtins, así que la
  llamada se abortaba en silencio; además faltaban los stubs en
  `ArrayBuffer.prototype`/`DataView.prototype`.
- `Object.setPrototypeOf` sobre arrays y funciones verificado (ya funcionaba a
  través de los extras/propiedades); fixtures `object-set-prototype` y
  `typed-array-generic-methods`.

## Objetivo

1. Que todo objeto tenga un prototipo observable y modificable.
2. Que las builtins expongan `.prototype` con métodos y `constructor`.
3. Implementar descriptores y las APIs de `Object` asociadas.
4. Implementar `Function` y `new.target` sobre ese modelo.

## Implementación sugerida

### 1. Representación

- Agregar `prototype: ?*ObjectValue` (o un `PrototypeRef`) a `ObjectValue`.
- Definir el prototipo por tipo: `Object.prototype`, `Array.prototype`,
  `Function.prototype`, etc.
- Mantener `@@type` para el despacho actual durante la migración; luego hacer
  que los métodos vivan también en los objetos prototype.
- Resolver propiedades en orden: propias → prototipo → cadena; respetar
  getters/setters y `undefined` como valor presente.

### 2. APIs de Object

- `Object.getPrototypeOf`, `Object.setPrototypeOf`.
- `Object.create(proto, properties?)`.
- `Object.defineProperty`, `Object.defineProperties`.
- `Object.getOwnPropertyDescriptor(s)`, `Object.getOwnPropertyNames`.
- `Object.hasOwn` con semántica de propiedad propia.
- `Object.freeze`/`seal`/`preventExtensions` deben reflejar flags de descriptor.

### 3. Prototypes de builtins

- Cada constructor (`Array`, `Object`, `String`, `Map`, `Set`, `Promise`, etc.)
  debe exponer `.prototype`.
- `Array.prototype.map.call(arrayLike, fn)` debe funcionar.
- `Object.getPrototypeOf([]) === Array.prototype`.
- `Object.getPrototypeOf(function(){}) === Function.prototype`.
- `instanceof` debe recorrer la cadena de prototipos, no solo comparar `@@type`.

### 4. Function y new.target

- `new Function(args..., body)` compila con el parser/evaluador existente en el
  scope global (no closure sobre el scope de llamada).
- `Function.prototype.call/apply/bind` deben seguir funcionando.
- `new.target` debe existir dentro de funciones y constructores; `undefined` en
  llamadas normales.
- `Function.prototype.toString` debe devolver una representación estable.

## Riesgos

- Toca evaluator, VM, `findPropertyInChain`, `instanceof`, JSON, console inspect,
  proxies y typed arrays. Hacerlo por etapas con tests de regresión.
- No romper el despacho `@@type` actual antes de que todos los métodos estén en
  los prototypes.
- La performance de lookup importa; cachear prototipos solo después de medir.

## Tests

- `tests/compat/object-prototypes.js` / `.lou`: `getPrototypeOf`, `create`,
  `defineProperty`, herencia, `instanceof`, `Array.prototype.map.call`.
- `tests/compat/function-constructor.js` / `.lou`: `new Function`,
  `Function.prototype.toString` y errores de sintaxis.
- `tests/compat/new-target.js` / `.lou`: constructor vs llamada normal y herencia
  lexical en arrow functions.
- `tests/compat/unary-plus.js` / `.lou` y `addition-coercion.js` / `.lou`:
  ToNumber/ToPrimitive para arrays, wrappers, objetos planos, funciones,
  Date y `Number(...)`.
- Unit tests en `src/types`, `src/evaluator.zig` y `src/vm.zig`.
- Agregar casos Test262 de `built-ins/Object` y `language/expressions/function`.

## Criterio de aceptación

- Los cuatro probes del baseline devuelven lo mismo que Node.
- `Object.getPrototypeOf([]) === Array.prototype`.
- `new Function("a", "return a + 1")(2) === 3`.
- `instanceof` funciona con prototypes modificados.
- Sin regresiones en `zig test` ni en los 143 fixtures.

## Archivos de referencia

- `src/types/runtime.zig` — `ObjectValue`, `ArrayObject`, `Value`.
- `src/evaluator.zig` — acceso a propiedades, `instanceof`, llamadas.
- `src/vm.zig` — acceso a propiedades y llamadas compiladas.
- `src/builtins/builtinObjects.zig` — registro de objetos builtin.
- `src/builtins/object/` — implementación actual de `Object`.