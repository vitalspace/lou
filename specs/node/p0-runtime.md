# Node P0 runtime — contrato de implementación

## status

✅ COMPLETO (P0) — `path`, `require`/CommonJS, `fs`, `os` y `events`
implementados y cubiertos por `tests/node/`. La resolución condicional de
`package.json#exports` queda fuera de P0 (P1). Esta spec define el primer corte
ejecutable de `require`, `path`, `fs`, `os` y `events` para que un script Node
común corra sin cambios. No reemplaza el roadmap de `node-platform-apis.md`; lo
hace verificable.

## Objetivo

Ejecutar este programa con `lou run main.js` y con `node main.js` produciendo
el mismo stdout y el mismo exit code:

```js
const path = require("path");
const fs = require("fs");
const os = require("os");
const { EventEmitter } = require("events");
const pkg = require("./package.json");

const file = path.join(__dirname, "data", "input.txt");
const text = fs.readFileSync(file, "utf8");
const emitter = new EventEmitter();
emitter.on("ready", (value) => console.log(value, pkg.name, os.platform()));
emitter.emit("ready", text.trim());
```

No entra en este corte: `http`, `stream`, `child_process`, `fs.promises`,
`worker_threads`, paquetes con `exports` condicionales, ESM↔CJS interop ni
sandbox de filesystem.

## Baseline real

- `require`, `path`, `fs`, `os` y `events` son `undefined`.
- `process` ya expone `argv`, `env`, `cwd`, `exit`, `nextTick`, `platform`,
  `arch`, `version`, `stdout`/`stderr` y `exitCode` (`src/platform.zig`).
- `Buffer` ya tiene `from`, `alloc`, `allocUnsafe`, `concat`, `byteLength`,
  `isBuffer`, `compare`, `toString`, `slice`, `subarray`, `equals`, `write`,
  `fill`.
- El loader ESM ya resuelve rutas relativas/absolutas, directorios con
  `index.*`, bare specifiers dentro de `node_modules` y extensiones `.ts`.
  **No** lee `package.json`, así que un paquete con `main` distinto de
  `index.js` no funciona.
- `Environment` tiene `module_path`, `module_dir`, `module_cache`, `io` y
  `initWithIo`; el evaluador ya sabe parsear y ejecutar statements en un
  `Environment` hijo (`loadModule`).
- Suite actual: 144 fixtures compat, 1.197 tests Zig.

## Estado de implementación

- ✅ `path` POSIX (`join`, `resolve`, `normalize`, `dirname`, `basename`,
  `extname`, `parse`, `format`, `relative`, `isAbsolute`, `sep`, `delimiter`,
  `posix`).
- ✅ `require` CommonJS para `.js`, `.cjs` y `.json`, cache, ciclos,
  `module.exports` reasignable, `__filename`, `__dirname`,
  `require.resolve`, `require.cache` (incluido `delete`) y búsqueda en
  `node_modules` con `package.json#main`, paquetes con scope y subrutas.
- ✅ Errores `MODULE_NOT_FOUND`, `ERR_REQUIRE_ESM`,
  `ERR_INVALID_ARG_TYPE` y `ERR_UNKNOWN_FILE_EXTENSION` con `.code`.
- ✅ Builtins P0 por `require`: `path`, `fs`, `os`, `events`, `buffer` y
  `process`.
- ✅ `fs` sync con errores `.code`, `os` y `events`.
- ⏳ `package.json#exports` y condiciones: fuera de este corte (P1).
- ✅ Tests de integración: `tests/node/run.sh` (9 fixtures Node-vs-Lou).

## Decisiones de alcance

1. **POSIX primero.** `path` implementa el dialecto POSIX. `path.win32` no se
   declara en P0; no se finge soporte Windows.
2. **CommonJS real, no `eval` disfrazado.** Cada módulo se evalúa en su propio
   `Environment`, con `module`, `exports`, `require`, `__filename` y
   `__dirname`.
3. **Sin interop ESM/CJS en P0.** `require()` de `.mjs` o de un paquete con
   `"type": "module"` falla con `ERR_REQUIRE_ESM`. `import` de un `.cjs`
   queda para la etapa de packages.
4. **Sin sandbox.** `fs` tiene los permisos del proceso. No se promete
   aislamiento; un `--allow-fs` sería una spec aparte.
5. **Los errores importan.** Los tests comparan `err.code`, no solo el
   mensaje. Un `ENOENT` genérico no es aceptable.

## Arquitectura

### 1. Registro de módulos CJS

Agregar al `Environment` raíz un cache separado del cache ESM:

```text
CjsModule {
  filename: []const u8,        // ruta canónica absoluta
  dirname: []const u8,
  module: *ObjectValue,        // { exports, id, filename, loaded }
  exports: Value,              // module.exports actual
  status: loading | loaded | errored,
}
```

El cache se indexa por `filename` canónico. Se inserta el registro **antes**
de evaluar el cuerpo para que un ciclo reciba `exports` parciales, igual que
Node. Si la evaluación falla, el registro se elimina y el error se propaga.

`require.cache` es una vista de ese mapa. `require.main` queda `undefined` en
P0: el entrypoint se sigue evaluando como script, no como módulo CJS. Se
implementará cuando el entrypoint se cargue por el loader CommonJS.

### 2. Evaluación de un módulo

Para cada archivo `.js`/`.cjs`:

1. Crear `Environment.initWithIo(allocator, root, io)`.
2. Copiar `module_path`/`module_dir` y registrar el env en `module_envs`.
3. Crear el objeto `module` con `exports = {}`, `id = filename`,
   `filename`, `loaded = false`, `children = []`, `paths = []`.
4. Definir en el env: `module`, `exports` (alias inicial), `__filename`,
   `__dirname` y `require`.
5. Parsear con `Lexer`/`Parser` y retener contenido/arena en el root, como
   `loadModule`.
6. Evaluar los statements. Al terminar, leer `module.exports`; si el usuario
   reasignó `module.exports`, ese es el valor exportado. `exports.foo = 1`
   sigue funcionando porque `exports` empieza apuntando al mismo objeto.
7. Marcar `loaded = true` y devolver `module.exports`.

Semántica del wrapper: `this` dentro del módulo es `module.exports` inicial.
`var`/function declarations viven en el env del módulo, no en el global. No se
promete `return` en el nivel superior en P0 (el parser actual lo rechaza).

### 3. `require`

Firma: `require(specifier) -> Value`. El builtin recibe el `Environment` del
call site; para encontrar el módulo dueño se recorre `env.outer` hasta el
primer env con `module_dir != null`. Esto cubre `require` llamado dentro de
una función o callback.

Algoritmo:

1. Validar que `specifier` sea string; si no, `TypeError`.
2. Si empieza con `node:`, quitar el prefijo.
3. Builtins P0: `path`, `fs`, `os`, `events`, `buffer`, `process`. `url`
   queda para P1, cuando se decida qué parte del módulo Node se implementa
   sobre las APIs Web. Devolver siempre el mismo objeto/función por builtin.
4. Relativo (`./`, `../`) o absoluto: resolver contra `module_dir`.
5. Bare: buscar `<dir>/node_modules/<pkg>` subiendo desde `module_dir` hasta
   la raíz. Soportar scoped (`@scope/pkg`) y subpath (`pkg/lib/x`).
6. En un directorio, leer `package.json`: usar `main` si existe; si no,
   `index.js`, `index.json`, `index.cjs`. En P0 no se interpreta `exports`.
7. Extensiones: ruta exacta, luego `.js`, `.json`, `.cjs`. `.node` no se
   soporta: `ERR_UNKNOWN_FILE_EXTENSION`.
8. `.json`: leer, parsear con el parser JSON existente y devolver el valor.
   El cache es por archivo; no se re-ejecuta.
9. Si no se encuentra: error con `code = "MODULE_NOT_FOUND"`, mensaje
   `Cannot find module '<specifier>'` y `requireStack` con el archivo actual.
10. Si se encuentra `.mjs` o `package.json` con `type: module`:
    `ERR_REQUIRE_ESM`.

`require.resolve(specifier)` aplica los pasos 2–7 y devuelve la ruta, sin
cargar. `require.cache` es un objeto; `delete require.cache[file]` debe hacer
que la siguiente carga reevalúe (si el registro no está en `loading`).

### 4. `path`

Objeto único, con `path.posix === path` y `path.sep === "/"`,
`path.delimiter === ":"`. Métodos P0:

| Método | Contrato mínimo |
|---|---|
| `join(...parts)` | Normaliza y une; sin argumentos o todo vacío devuelve `"."`. |
| `resolve(...parts)` | Resuelve de derecha a izquierda contra `process.cwd()`; sin args devuelve cwd. |
| `normalize(p)` | Colapsa `.`/`..`/barras; `""` devuelve `"."`; conserva raíz. |
| `dirname(p)` | `"/" -> "/"`, `"a" -> "."`, `"/a" -> "/"`. |
| `basename(p, ext?)` | `"/" -> ""`; quita `ext` solo si es sufijo exacto. |
| `extname(p)` | `.bashrc -> ""`, `a. -> "."`, `a.tar.gz -> ".gz"`. |
| `relative(from, to)` | Ruta relativa POSIX; `""` si son iguales. |
| `isAbsolute(p)` | `true` solo si empieza con `/`. |
| `parse(p)` | `{ root, dir, base, ext, name }` como Node POSIX. |
| `format(obj)` | Inverso de `parse` para `root`/`dir`/`base`/`name`/`ext`. |
| `toNamespacedPath(p)` | Devuelve `p` en POSIX. |

Todos los argumentos deben ser strings (como Node); cualquier otro valor,
incluidos `null`/`undefined`, lanza `TypeError` (`ERR_INVALID_ARG_TYPE`). En
`basename(path, ext)` el `ext` opcional puede omitirse o ser `undefined`. Un
byte NUL en una ruta lanza `TypeError` (`ERR_INVALID_ARG_VALUE`).

### 5. `fs` síncrono

Namespace `fs` con estas funciones (todas síncronas en P0):

- `readFileSync(path, options?)` — sin encoding devuelve `Buffer`; con
  `"utf8"`, `"utf-8"`, `"hex"`, `"base64"`, `"latin1"`, `"ascii"`,
  `"utf16le"`/`"ucs2"` devuelve string. `options` puede ser string o
  `{ encoding, flag }`.
- `writeFileSync(path, data, options?)` — acepta string, `Buffer`,
  `Uint8Array` o `DataView`; default `utf8`; flag `w`; devuelve `undefined`.
- `appendFileSync(path, data, options?)` — agrega al final, crea el archivo si
  falta, default `utf8`; devuelve `undefined`.
- `existsSync(path)` — nunca lanza; `false` ante cualquier error.
- `readdirSync(path)` — array de nombres; sin `withFileTypes` en P0.
- `statSync(path)` — objeto con `isFile()`, `isDirectory()`, `size`,
  `mtimeMs`, `mode`; `lstatSync` puede compartir implementación inicial.
- `mkdirSync(path, options?)` — `recursive: true` crea padres y no falla si
  ya existe; sin recursive, `EEXIST` si existe.
- `unlinkSync`, `rmSync(path, { recursive, force })`, `renameSync`,
  `copyFileSync`, `realpathSync`.
- `fs.constants`: `F_OK`, `R_OK`, `W_OK`, `X_OK`.

Los paths aceptan string o `Buffer`; `URL` queda para P1. Los errores se
normalizan a un objeto `Error` con `name = "Error"`, `code`, `errno`,
`syscall`, `path` y mensaje legible. Códigos mínimos: `ENOENT`, `EACCES`,
`EEXIST`, `ENOTDIR`, `EISDIR`, `ENOTEMPTY`, `EINVAL`, `EPERM`.

`fs.promises` no existe en P0; si se accede, `undefined` (no un stub que
finja async).

### 6. `os`

`os.platform()` devuelve el nombre Node (`linux`, `darwin`, `win32`), no el
tag crudo de Zig; `os.arch()` mapea `x86_64 -> x64`, `aarch64 -> arm64`.
También: `os.homedir()` (`HOME`, fallback `USERPROFILE`), `os.tmpdir()`
(`TMPDIR`/`TEMP`/`TMP`, fallback `/tmp`), `os.EOL` (`"\n"` en POSIX),
`os.endianness()` (`LE`/`BE`), `os.hostname()`, `os.type()`, `os.release()`.

### 7. `events`

`EventEmitter` invocable con y sin `new`. Métodos: `on`/`addListener`,
`once`, `off`/`removeListener`, `removeAllListeners`, `emit`, `listeners`,
`rawListeners`, `listenerCount`, `eventNames`, `setMaxListeners`,
`getMaxListeners`.

Reglas:

- `emit` devuelve `true` si había al menos un listener; los llama en orden
  con `this = emitter`.
- `once` se elimina antes de invocar; `listener.listener` apunta al original.
- `emit("error", err)` sin listener lanza `err`; si `err` no es `Error`, se
  envuelve en `Error`.
- `newListener`/`removeListener` son P1, no P0.
- `EventEmitter.defaultMaxListeners` existe; el warning por exceso de
  listeners puede ser no-op en P0, pero el valor se guarda.

### 8. `process` (ajustes)

Ya existe; completar lo que P0 necesita y verificar paridad:

- `process.argv` debe incluir el ejecutable y el archivo, como Node.
- `process.platform` debe mapear `macos -> darwin`.
- `process.exit(code)` debe terminar con el código indicado sin seguir
  ejecutando statements; `process.exitCode` se respeta si no hay arg.
- `process.env` puede ser snapshot de arranque en P0; documentar que
  mutaciones no llegan al proceso.

## Integración con el arranque

- Registrar `require` como builtin global en `builtins.zig` y como constante
  global en `main`, junto a `process`/`Buffer`.
- El entrypoint sigue cargándose como hasta ahora, con `module_path` y
  `module_dir` del archivo. `require` se registra globalmente y usa ese
  contexto para resolver rutas relativas.
- Un entrypoint `.mjs` sigue por ESM. Un entrypoint que use `require` puede
  seguir siendo script; no se crea un `module` wrapper para el entry en P0, por
  eso `require.main` queda `undefined`.
- `require` no debe depender de un `module` global mutable: el contexto se
  obtiene del `Environment` del call site.

## Tests y criterio de aceptación

### Runner

Crear `tests/node/run.sh` que ejecute cada fixture con `lou run` y con
`node`, compare stdout/exit code y normalice rutas absolutas. No usar red.
Los fixtures que crean archivos usan `mktemp -d` y limpian con `trap`.

### Casos obligatorios

| Área | Caso |
|---|---|
| require | relativo, `./dir`, `index.js`, `.json`, cache por identidad |
| require | `module.exports = fn`, `exports.x`, reasignación de `exports` |
| require | ciclo A↔B con exports parciales |
| require | `node:path`, `path` y `require.resolve` |
| require | faltante -> `MODULE_NOT_FOUND`; `.mjs` -> `ERR_REQUIRE_ESM` |
| package | `node_modules/pkg/package.json` con `main` y subpath |
| path | matriz POSIX de `join`/`resolve`/`normalize`/`dirname`/`basename`/`extname`/`relative`/`parse`/`format` |
| fs | roundtrip string/Buffer, encoding, `recursive`, `readdir`, `stat` |
| fs | `ENOENT`, `EISDIR`, `EEXIST` con `.code` |
| os | `platform`, `arch`, `EOL`, `tmpdir`, `homedir` |
| events | `on`, `once`, `off`, `emit`, `error` sin listener, `this` |
| process | `argv`, `cwd`, `platform`, `exitCode` |

### Criterio de salida

- El programa del inicio corre igual bajo Lou y Node.
- Cada fixture P0 pasa en ambos runners; los errores comparan `.code`.
- `require` repetido devuelve el mismo objeto; un ciclo no cuelga.
- `path` coincide con Node POSIX en la matriz, incluidos los casos de borde.
- `fs` no deja archivos temporales y devuelve `Buffer` por defecto.
- `zig build test`, `zig test src/main.zig` y `tests/node/run.sh` verdes.

## Etapas de implementación

1. **Contrato + resolución**: este documento, `path` puro y tests unitarios de
   resolución. Sin `require` todavía.
2. **CJS mínimo**: `require` relativo, `.js`/`.json`, cache, ciclos,
   `module.exports`, `__dirname`/`__filename`.
3. ✅ **Builtins P0**: `path`, `os`, `events`; luego `fs` sync y errores.
4. 🟡 **Packages**: `package.json#main`, scoped packages y subpaths ✅;
   `exports` y condiciones pasan a P1.
5. ✅ **Runner y compat**: `tests/node/`, fixtures Node-vs-Lou, documentación.

Cada etapa debe cerrar con commit propio y sin romper los suites actuales.

## Riesgos y preguntas abiertas

- **Wrapper CJS**: el parser/evaluador actual no ejecuta un wrapper de función;
  se emula con un `Environment` hijo. Hay que verificar `this`, hoisting y
  `arguments` de nivel superior contra Node.
- **Cache y errores**: un módulo que falla no debe quedar cacheado como
  `loaded`; decidir si se conserva el registro `errored`.
- **Symlinks**: P0 canonicaliza lexicalmente; Node usa `realpath` por defecto.
  Documentar la diferencia o implementar realpath desde el inicio.
- **`package.json`**: parsear JSON con el parser existente y validar `main`
  como string. No interpretar `exports` en P0 para no prometer condiciones.
- **`fs` y `std.Io`**: usar `env.io`; mapear errores de Zig a códigos Node sin
  perder el `errno`. Los paths con NUL deben fallar antes de tocar el FS.
- **Windows**: fuera de P0. Si se agrega, `path.win32` necesita su propia
  matriz y `fs` debe probarse en CI Windows.

## Archivos de referencia

- `src/platform.zig` — `process`/`Buffer`, `installGlobals`.
- `src/builtins/builtins.zig` — registro de builtins.
- `src/builtins/path.zig` — `path` POSIX.
- `src/builtins/fs.zig` — `fs` síncrono y `fs.constants`.
- `src/builtins/os.zig` — namespace `os`.
- `src/builtins/events.zig` — `EventEmitter`.
- `src/environment.zig` — `Environment`, `module_dir`, `module_cache`.
- `src/evaluator.zig` — `require`, `loadModule`, `resolveModuleSpecifier`,
  parser/eval.
- `src/main.zig` — arranque, entrypoint, event loop y exit code.
- `tests/node/run.sh` — runner Node-vs-Lou.
- `specs/todos/pendientes/node-platform-apis.md` — alcance por etapas.
- `specs/todos/pendientes/modules-and-packages.md` — loader ESM.