# El global `Iterator` como constructor abstracto

## status

IMPLEMENTADO (2026-12-10) — fixture `tests/compat/iterator-constructor`
(VM y AST contra Node): `Iterator` es prototipo explícito bootstrapeado
en `main.zig` con `@@toStringTag`, constructor abstracto registrado en
`BUILTIN_FUNCTIONS` (llamada plana lanza `Constructor Iterator requires
'new'`; `new Iterator()` se rechaza en el `NewExpression` del evaluador
y vía la entrada `constructor` de `ITERATOR_OBJECT`, con el mensaje
abstracto de Node). Las subclases funcionan: el `super()` implícito y el
explícito hacia `Iterator` devuelven la instancia derivada sin lanzar.
`Iterator.prototype.next` no existe (campo `on_prototype` en
`BuiltinMethod`); `next` sigue resoluble para los wrappers. `length`/
`name` de helpers y de `from` fijos en la tabla de métodos. `instanceof
Iterator` recorre la cadena por `@@proto_name` (instancias de subclase)
y acepta valores `.iterator`/`.generator` internos. Queda fuera, como
en el resto de builtins `.object`: `Object.getPrototypeOf(Sub) ===
Iterator` para subclases (el constructor padre no es un `ObjectValue`
enlazable; pasa igual con `Error`/`Array`).

## Problema

En ECMAScript (conformance actual de V8/Node ≥ 22), `Iterator` es una
función constructora abstracta:

- `typeof Iterator === "function"`.
- `Iterator.prototype` es un objeto ordinario (no invocable) que hereda de
  `Object.prototype`, con `@@iterator` (devuelve `this`) y los métodos
  helper (`map`, `filter`, `take`, `drop`, `flatMap`, `toArray`, `forEach`,
  `reduce`, `some`, `every`, `find`, `next`…).
- `new Iterator()` lanza `TypeError`: es abstracto, solo se puede usar vía
  subclases o como `[[Prototype]]` de prototipos de iteradores.
- `Iterator.from(x)` es static y envuelve iterables/iteradores.
- `Object.getPrototypeOf(Iterator.prototype) === Object.prototype` y
  `Iterator.prototype.constructor === Iterator` (en Node, el `constructor`
  del prototipo apunta al global).

En Lou, `Iterator` se registra dos veces con resultados contradictorios:
como función builtin (`iteratorFrom` en `BUILTIN_FUNCTIONS`) y como objeto
builtin (`ITERATOR_OBJECT` en `builtinObjects.zig`). La resolución de
identificador gana el objeto namespace, así que:

- `typeof Iterator` es `"object"` (la vía `.object` solo devuelve
  `"function"` para prototipos explícitos, y `"Iterator"` no está en la
  lista de bootstrap de `main.zig`).
- `Iterator.prototype` es `undefined`: el acceso `.prototype` sobre un
  `.object` exige `isExplicitBuiltinPrototype("Iterator")`, falso hoy.
- Los métodos helper existen como stubs sobre el prototipo perezoso de
  `"Iterator"` y funcionan por el camino de instancias
  (`Iterator.from([1]).map(…)`), pero el grafo observable del constructor
  no coincide con Node.

## Baseline actual

| Caso | Lou | Node |
|---|---|---|
| `typeof Iterator` | `object` | `function` |
| `typeof Iterator.prototype` | `undefined` | `object` |
| `Iterator.prototype.constructor === Iterator` | `false` | `true` |
| `Object.getPrototypeOf(Iterator.prototype)` | `null` (sin prototipo) | `Object.prototype` |
| `new Iterator()` | envuelve `undefined` (sin lanzar) | `TypeError` |
| `Iterator.from([1,2]).map(x=>x*2).toArray()` | funciona vía prototipo perezoso | funciona |
| `typeof Iterator.from` | `function` | `function` |

## Invariantes requeridas

- `Iterator` se resuelve como constructor: `typeof` es `"function"`,
  `Iterator.prototype` es el objeto prototipo explícito y
  `Iterator.prototype.constructor === Iterator`.
- `new Iterator()` (y llamar `Iterator()` como función común) lanza
  `TypeError` — es abstracto; `Iterator.from` sigue envuelta igual.
- `Iterator.prototype[Symbol.iterator]()` devuelve `this`.
- Los helpers siguen siendo first-class sobre el prototipo:
  `const map = Iterator.prototype.map; map.call(it, fn)`.
- `class MiIterador extends Iterator {}` puede extenderlo y `super()`… no:
  al ser abstracto, tampoco las subclases pueden instanciar vía `new`
  directamente sin pasar por un generador/iterador real; el contrato solo
  exige el grafo de prototipos y el rechazo en `new`/`call` directos.
- Sin regresión en `Iterator.from` ni en los helpers sobre iteradores
  nativos (arrays, strings, generators) que hoy despachan por el prototipo
  perezoso.

## Diseño propuesto

1. **Registrar `"Iterator"` como prototipo explícito** en el bootstrap de
   `main.zig` (lista `extra_prototypes`): `bootstrapBuiltinPrototype` ya
   instala `ITERATOR_OBJECT.methods` como stubs sobre el prototipo y pone
   `constructor` apuntando al impl. Con el prototipo explícito, la rama
   `.object` de `typeof`/`.prototype` del evaluador y la VM devuelve
   `"function"` y el objeto prototipo sin tocar la resolución.
2. **Constructor abstracto**: el camino de llamada a `.object` con nombre
   `"Iterator"` (vía `BUILTIN_FUNCTIONS.iteratorFrom` o vía el impl) debe
   lanzar `TypeError` cuando se invoca como constructor o como función
   plana. Hay que distinguir la llamada estática `Iterator.from` (stub
   `@@static`) de la invocación del propio global: `iteratorFrom` hoy es
   a la vez la función builtin `"Iterator"` y el static `from`; separar
   ambos registros (nuevo `IteratorConstructor` que lanza, `from` queda
   como está).
3. **`@@iterator` en el prototipo**: ya está en `ITERATOR_OBJECT.methods`
   como stub `@@iterator`; verificar que el stub despacha a
   `dispatch("@@iterator")` devolviendo el receptor (hoy los helpers
   resuelven vía `fromValue`, que envuelve: para el prototipo mismo debe
   devolver `this` sin envolver).
4. **Herencia de prototipos de iteradores**: los wrappers que devuelve
   `Iterator.from` (`fromValue`) deberían enlazar a un prototipo cuyo
   `[[Prototype]]` sea `Iterator.prototype` para que
   `it instanceof Iterator`… ojo: en Node eso es `false` para el resultado
   de `Iterator.from` sobre un array (devuelve un *wrap iterator* cuyo
   prototipo es `%IteratorHelperPrototype%`, que hereda de
   `Iterator.prototype` pero `instanceof Iterator` solo mira la cadena:
   sí da `true` por cadena). Medir contra Node antes de tocar `fromValue`.

## Fases

1. Prototipo explícito + `typeof`/`.prototype` verdes (paso 1), fixture
   `iterator-constructor` con la matriz de abajo salvo `new`.
2. Constructor abstracto que lanza (paso 2) + subclase mínima
   (`class X extends Iterator {}` no debe romper el parseo ni el grafo).
3. Verificar `Iterator.prototype[Symbol.iterator]()` devuelve `this` y
   que `fromValue` no cambia de comportamiento observable.

## Matriz de aceptación

| Caso | Esperado |
|---|---|
| `typeof Iterator` | `function` |
| `typeof Iterator.prototype` | `object` |
| `Iterator.prototype.constructor === Iterator` | `true` |
| `Object.getPrototypeOf(Iterator.prototype) === Object.prototype` | `true` |
| `new Iterator()` | lanza `TypeError` |
| `Iterator.prototype[Symbol.iterator].call(it) === it` | `true` |
| `Iterator.from([1,2]).map(x => x * 2).toArray()` | `[2, 4]` |
| `const m = Iterator.prototype.map; typeof m` | `function` |

## Riesgos

| Riesgo | Mitigación |
|---|---|
| La resolución de identificador cambia para guiones que esperaban el namespace (`Iterator.map` como método del global) | En Node eso tampoco existe (los helpers viven en el prototipo); el fixture fija el comportamiento |
| Doble registro (`BUILTIN_FUNCTIONS` + `ITERATOR_OBJECT`) resuelve distinto en AST y VM | Correr la matriz en ambos motores; el fixture compat corre el binario completo |
| `instanceof Iterator` cambia para iteradores existentes | Medir antes/después contra Node en la fase 3 |

## Archivos de referencia

- `src/builtins/iterator.zig` (`ITERATOR_OBJECT`, `iteratorFrom`, `fromValue`, `dispatch`)
- `src/builtins/builtins.zig` (registro `"Iterator"`), `src/builtins/builtinObjects.zig`
- `src/main.zig` (bootstrap de prototipos explícitos)
- `src/evaluator.zig` / `src/vm.zig` (typeof y `.prototype` sobre `.object`)
- `specs/objects/builtin-dispatch-migration.md` (tags conservados; `Iterator` ya despacha por prototipo)
