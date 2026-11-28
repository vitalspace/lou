# Object model, prototypes and Function

## status
❌ PENDIENTE

## Problema

Lou no tiene un modelo de prototipos observable. Las builtins se despachan por
`@@type`, `Array.prototype` es `undefined` y no existen `Object.getPrototypeOf`,
`defineProperty`/`defineProperties` ni el constructor `Function`. Esto bloquea
librerías, herencia de builtins, feature detection y gran parte de Test262.

## Baseline

```js
console.log(typeof Array.prototype);          // Lou: undefined, Node: object
console.log(typeof Object.getPrototypeOf);    // Lou: undefined, Node: function
console.log(typeof Object.defineProperties);  // Lou: undefined, Node: function
console.log(typeof Function);                 // Lou: undefined, Node: function
```

`src/types/runtime.zig` tiene `ObjectValue` con `StringArrayHashMapUnmanaged`
de propiedades. `BuiltinObjectImpl` aporta `name`, `methods` y `properties`; no
hay puntero `[[Prototype]]` ni descriptors.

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
- `tests/compat/function-constructor.js` / `.lou`: `new Function`, `new.target`,
  `Function.prototype.toString`.
- Unit tests en `src/types`, `src/evaluator.zig` y `src/vm.zig`.
- Agregar casos Test262 de `built-ins/Object` y `language/expressions/function`.

## Criterio de aceptación

- Los cuatro probes del baseline devuelven lo mismo que Node.
- `Object.getPrototypeOf([]) === Array.prototype`.
- `new Function("a", "return a + 1")(2) === 3`.
- `instanceof` funciona con prototypes modificados.
- Sin regresiones en `zig test` ni en los 108 fixtures.

## Archivos de referencia

- `src/types/runtime.zig` — `ObjectValue`, `ArrayObject`, `Value`.
- `src/evaluator.zig` — acceso a propiedades, `instanceof`, llamadas.
- `src/vm.zig` — acceso a propiedades y llamadas compiladas.
- `src/builtins/builtinObjects.zig` — registro de objetos builtin.
- `src/builtins/object/` — implementación actual de `Object`.