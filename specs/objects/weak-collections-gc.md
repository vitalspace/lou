# Weak collections, WeakRef and GC semantics

## status

OPCIÓN A IMPLEMENTADA (2026-12-10) — los fixtures `weak-collections`,
`weakref` y `finalization-registry` cubren todo lo no dependiente del
recolector, y el runner soporta el marcador `@skip-if-no-gc` (fixture
`weak-gc`, contado `SKIP`; `LOU_GC=1` lo ejecuta cuando haya GC real).
El runtime sigue usando un arena sin GC trazador, así que la debilidad
no es observable: las entradas de `WeakMap`/`WeakSet` viven hasta
`Environment.deinit()`. La debilidad real (Opción B) queda como cambio
de arquitectura futuro, con contrato propio.

## Problema

`WeakMap`, `WeakSet`, `WeakRef` y `FinalizationRegistry` existen y respetan las
brand checks, el rechazo de claves primitivas, la ausencia de `size`/iteración,
etc. Pero la razón de ser de estas APIs es no mantener vivo al target. Sin un
GC que determine liveness no se puede cumplir ni verificar esa semántica.

## Baseline actual

| Caso | Lou | Node |
|---|---|---|
| `new WeakMap().set(1, 2)` | lanza `TypeError` | lanza `TypeError` |
| `typeof new WeakMap().size` | `undefined` | `undefined` |
| `[...new WeakMap()]` | lanza `TypeError` | lanza `TypeError` |
| `new WeakRef(obj).deref() === obj` (obj vivo) | true | true |
| target sin referencias → `deref() === undefined` | no verificable | eventual |
| callback de `FinalizationRegistry` | no verificable | eventual |

## Invariantes requeridas (ECMAScript)

- Una clave débil no impide que el target sea recolectado (semántica ephemeron:
  el valor solo es alcanzable si la clave lo es).
- `WeakMap`/`WeakSet` no exponen `size` ni iteración.
- `WeakRef.prototype.deref()` devuelve el target o `undefined` si fue
  recolectado; nunca un puntero colgante.
- `FinalizationRegistry` no invoca el callback mientras el target sea
  alcanzable; los callbacks se ejecutan en jobs, no en el recolector.
- El programa no puede observar el momento exacto de recolección (solo
  eventualmente), así que los tests deben tolerar ambos resultados.

## Modelo actual

- `Environment` posee listas de objetos/arrays/símbolos/bigints/etc. y las
  libera todas en `deinit`.
- `WeakMap`/`WeakSet` guardan sus entradas en un `ArrayObject` normal dentro
  del propio objeto.
- `WeakRef` guarda el target como `Value` normal.
- No hay mark/sweep ni refcount, así que ningún objeto se libera antes del
  cierre del entorno.

## Diseño propuesto

### Opción A (recomendada para este runtime): contrato documentado + tests no-GC

Mantener el arena y declarar explícitamente que la debilidad no es observable.
Los tests cubren todo lo que no depende del recolector y los casos de GC se
marcan `SKIP` con razón, en vez de fingir soporte.

- `tests/compat/weak-collections.{js,lou}`: brand checks, claves válidas,
  rechazo de primitivas, ausencia de `size`/iteración, `deref` con target vivo,
  registro en `FinalizationRegistry` sin callback inmediato.
- El harness (`tests/compat/run.sh`) recibe soporte para `SKIP` declarado por
  el fixture (por ejemplo `// @skip-if-no-gc`).

### Opción B (futura): GC trazador

Si se quiere debilidad real:

1. Reemplazar el arena por un allocator con mark/sweep sobre las raíces
   (`Environment` activo, stack de la VM, globals, closures capturadas).
2. Marcar objetos alcanzables; no marcar a través de claves débiles; procesar
   ephemerons hasta punto fijo.
3. Después de sweep, encolar `WeakRef` limpiadas y callbacks de
   `FinalizationRegistry` como jobs del event loop.
4. Mantener handles estables o usar un indirection table para no dejar
   punteros colgantes en `Value`.

Es un cambio de arquitectura, no un builtin más.

## Fases

1. **Documentar y testear lo observable** (Opción A): fixture + soporte de
   `SKIP` en el runner.
2. **Matriz de aceptación sin GC**: todas las filas del baseline menos las dos
   últimas.
3. **Decidir**: si se adopta GC, abrir un contrato aparte para el allocator y
   la máquina de marca.
4. **Con GC**: ephemerons, finalización y jobs; correr la matriz completa.

## Matriz de aceptación

| Caso | Resultado esperado | Hoy |
|---|---|---|
| Clave primitiva rechazada | `TypeError` | ✅ |
| `size`/iteración ausentes | `undefined` / `TypeError` | ✅ |
| `deref` de target vivo | el target | ✅ |
| `deref` de target muerto | `undefined` | no verificable |
| Callback de finalización | ejecutado una vez, como job | no verificable |

## Riesgos

| Riesgo | Mitigación |
|---|---|
| Tests de GC intermitentes | Tolerar ambos resultados o `SKIP` |
| Punteros colgantes si se borra una entrada antes de tiempo | Indirection table o no liberar hasta sweep |
| Cambiar el arena rompe todo el runtime | Contrato aparte y migración por fases |
| Falsa sensación de soporte | Estado explícito en specs y fixtures |

## Archivos de referencia

- `src/builtins/weak/weakmap.zig`, `weakset.zig`
- `src/builtins/weakref.zig`, `src/builtins/finalization-registry.zig`
- `src/types/runtime.zig` (`Value`, `ObjectValue`)
- `src/environment.zig` (ownership de objetos y deinit)
- `tests/compat/weak-collections.{js,lou}`, `weakref.{js,lou}`
