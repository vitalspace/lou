# Node core APIs

## status
🟡 PARCIAL — P0 completo: `process`, `Buffer`, `require` CommonJS, `path`,
`fs`, `os`, `events`, `stream` y `http` (servidor+cliente; cliente `https`
con TLS) están implementados. Desviaciones: el servidor `https` sirve HTTP
plano. Faltan `child_process` y casos residuales de
`package.json#exports`. El contrato ejecutable del primer corte está en
[`specs/node/p0-runtime.md`](../../node/p0-runtime.md).

## Problema

Lou tiene las APIs de proceso y buffers, pero no el sistema de módulos CommonJS
ni filesystem/red. Esta es la brecha principal para correr programas Node
reales.

## Baseline

```js
typeof process; // object
typeof Buffer;  // function
typeof require; // function
```

- Implementados: `process` (`argv`, `env`, `exit`, `nextTick`, `cwd`,
  `platform`, `arch`, `version`, `exitCode`, streams `stdout`/`stderr`),
  `Buffer`, `ReadableStream`/`WritableStream`, `TransformStream`, `require`
  CommonJS, `path`, `fs` sync, `os` y `events`.
- El loader ESM resuelve bare specifiers dentro de `node_modules` y
  extensiones `.ts`; el loader CJS lee `package.json#main`, paquetes con scope
  y subrutas. `package.json#exports` condicionales quedan pendientes.
- Implementados: `stream` (Readable/Writable/Duplex/Transform/PassThrough,
  pipe, pipelines básicos) y `http` (servidor con entrega al event loop y
  cliente; `https` cliente con TLS, servidor `https` = HTTP plano).
- Pendiente: `child_process` y casos residuales de `exports` condicionales.

## Alcance por etapas

### P0 — Runtime mínimo

Contrato detallado, resolución y matriz de tests:
[`specs/node/p0-runtime.md`](../../node/p0-runtime.md).

- `process`: `argv`, `env`, `cwd()`, `exit()`, `platform`, `version`,
  `stdout`/`stderr` (write), `nextTick`, `arch`, `exitCode`.
- `Buffer`: alias de `Uint8Array` con `from`, `alloc`, `toString`,
  `concat`, `byteLength`.
- `require`: loader CommonJS básico, `.js`/`.json`, `module.exports`,
  `__dirname`, `__filename`; sin `node_modules` al principio.
- `path`: `join`, `resolve`, `dirname`, `basename`, `extname`, `sep`,
  `relative`, `normalize`.
- `fs`: sync (`readFileSync`, `writeFileSync`, `existsSync`, `readdirSync`,
  `statSync`, `mkdirSync`) y `fs.promises` después.
- `os`: `platform`, `homedir`, `tmpdir`, `EOL`.
- `events`: `EventEmitter` básico.

### P1 — Streams y red
- `stream`: `Readable`, `Writable`, `Transform`, `pipeline` mínimo.
- `http`: servidor/cliente básico, sin HTTP/2.
- `url`: delegar en las APIs Web (`URL`, `URLSearchParams`).
- `child_process`: `spawn`/`execFile` acotado, con política de seguridad.

### P2 — Paquetes
- Resolución `node_modules`, `package.json` (`main`, `exports`),
  `require.resolve`.
- `npm` no forma parte del runtime; solo resolución de lo instalado.

## Seguridad

Un script Lou con `fs` puede leer/escribir todo lo que el usuario permita. No
prometer sandbox. Si se agrega, que sea opt-in (`--allow-fs=...`) en una spec
aparte; no bloquear P0.

## Tests

- `tests/compat/node-process.js` / `.lou`: `argv`, `env`, `cwd`, `platform`.
- `tests/compat/node-buffer.js` / `.lou`: UTF-8, hex, base64, concat.
- `tests/compat/node-path.js` / `.lou`: POSIX y Windows (si se soporta).
- `tests/compat/node-fs.js` / `.lou`: usar un directorio temporal y limpiar.
- `tests/compat/node-events.js` / `.lou`.

## Criterio de aceptación

- Un script Node que solo use P0 corre sin cambios.
- `Buffer.from("hi").toString("hex") === "6869"`.
- `fs.readFileSync` devuelve `Buffer` o string según encoding.
- `path.join`/`resolve` coinciden con Node en POSIX.

## Dependencias

- `runtime-event-loop.md` para I/O y `process.nextTick`.
- `modules-and-packages.md` para `require`/resolución.

## Gotchas

- `require` es CommonJS, no ESM; no mezclar ambos loaders sin un plan.
- `process.exit()` debe cerrar sin correr más microtasks de forma arbitraria.
- No exponer `fs` en el mismo namespace que builtins sin nombres claros.