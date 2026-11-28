# Event loop, timers y microtasks

## status
❌ PENDIENTE

## Problema

Lou ejecuta el script de arriba hacia abajo y resuelve promesas sin un event loop
completo. No hay `setTimeout`, `setInterval`, `setImmediate` ni
`queueMicrotask`. Sin esto no hay Node runtime ni `import()` async real.

## Baseline

```js
console.log(typeof setTimeout);     // undefined
console.log(typeof queueMicrotask); // undefined
```

- `src/builtins/promise/` implementa la promesa, pero el orden de jobs no está
  integrado con un scheduler de macrotareas.
- `src/main.zig` evalúa el programa y termina; no drena una cola de eventos.

## Objetivo

- Un scheduler con:
  - microtask queue (promesas, `queueMicrotask`),
  - macrotask queue (timers, I/O),
  - heap de timers por vencimiento.
- Orden correcto: script → microtasks → timers/I/O → microtasks → ...
- `process.nextTick` con prioridad antes de promesas (si existe `process`).
- Cancelación (`clearTimeout`, `clearInterval`).
- Unhandled rejections y exit code configurable.
- Apagado limpio cuando no quedan tareas.

## Diseño sugerido

```text
EventLoop {
  microtasks: Queue,
  timers: MinHeap<Timer>,
  tasks: Queue<Task>,
  now_ms,
  keep_alive,
}
```

1. Extraer la ejecución de jobs de Promise a `enqueueMicrotask`.
2. Implementar timers con reloj monótono; no bloquear con `sleep` si hay I/O.
3. Integrar el loop en `main.zig` después de evaluar el script.
4. `import()` y `fetch` encolan tareas; no ejecutan sincrónicamente.
5. Definir qué pasa con `await` top-level (depende de módulos).

## Tests

- `tests/compat/event-loop-order.js` / `.lou`: orden de log, promesas,
  `queueMicrotask`, `setTimeout(0)`.
- `tests/compat/timers.js` / `.lou`: cancelación, interval acotado, delay.
- Test de unhandled rejection con exit code.
- Test de terminación: un timer cancelado no debe mantener vivo el proceso.

## Criterio de aceptación

- El orden coincide con Node para el fixture de referencia.
- `setTimeout` no bloquea el hilo.
- `await` dentro de una función async funciona con el loop.
- No hay hangs cuando no quedan tareas pendientes.

## Dependencias

- `modules-and-packages.md` para top-level await.
- `node-platform-apis.md` para `process.nextTick` e I/O.

## Gotchas

- `setTimeout(0)` no es 0 ms real; respetar el mínimo del runtime.
- Microtasks pueden encolar más microtasks; drenar hasta vaciar.
- No mezclar el orden de timers con el de promesas.