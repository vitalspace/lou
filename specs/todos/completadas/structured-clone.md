# structuredClone

## status
✅ COMPLETADO

## Implementación
- `src/builtins/structuredClone.zig`, registrado como global `structuredClone` en `src/builtins/builtins.zig`.
- Clona arrays (conserva huecos), objetos planos, `Date`, `Error`, `Map`, `Set`, `RegExp` (reinicia `lastIndex`), `ArrayBuffer`, `SharedArrayBuffer`, typed arrays y `DataView`.
- Mantiene ciclos y referencias compartidas con un mapa `seen`.
- Soporta `{ transfer: [arrayBuffer] }`; el buffer origen queda desacoplado.
- Lanza `DataCloneError` para funciones, closures, generadores, objetos builtin, símbolos, proxies y bound functions.
- `instanceof RegExp` acepta valores `.regexp` en `src/evaluator.zig`.

## Tests
- `tests/compat/structured-clone.js` / `.lou`: ciclos, `Map`/`Set`, `Date`, `RegExp`, `ArrayBuffer`, typed arrays, transferencia, arrays dispersos y errores. PASS contra Node.

## Limitaciones
- No implementa `Blob`, `File`, `ImageData` ni otros tipos de plataforma.
- La transferencia solo contempla `ArrayBuffer`.