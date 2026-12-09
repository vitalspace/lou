# `fetch` y capa HTTP — contrato de implementación

## status
🟢 P0 IMPLEMENTADO (2026-12-03) — `fetch`, `Headers`, `Request` y `Response`
existen sobre `std.http.Client`, con GET/POST y otros métodos, headers,
body, redirects, gzip/deflate, TLS del sistema, abort previo y cuerpo
bufferizado (`response.body === null`). Desviaciones conocidas: la request es
síncrona (bloquea el hilo mientras espera la red) en vez de usar un scheduler
de workers, y el abort no cancela un socket en curso (solo se comprueba antes
de abrir la conexión). `tests/web/run.sh` valida contra Node con un servidor
local.

## Objetivo

Implementar el subconjunto de `fetch` que necesita un script Node/Lou para
hacer HTTP(S) real contra un servidor local o remoto, con abort, redirects y
errores compatibles, sin bloquear el hilo de JavaScript.

## Baseline real

```js
typeof fetch;            // undefined
typeof Headers;          // undefined
typeof Request;          // undefined
typeof Response;         // undefined
typeof ReadableStream;   // undefined
typeof URL;              // function
typeof AbortController;  // function
typeof Blob;             // function
```

- `src/builtins/web_url.zig`, `web_abort.zig`, `web_blob.zig` y
  `web_text.zig` ya existen.
- No hay ningún uso de `std.http`, `std.net` ni TLS en `src/`.
- `src/event_loop.zig` solo programa timers, microtasks y promesas; no hay
  descriptores ni cola de I/O.
- Zig 0.17.1 trae `std.http.Client` con TLS y descompresión; es la base
  elegida. No se agrega libcurl ni se invoca un binario externo.
- **Prerrequisito**: `globalThis.fetch`/`globalThis.URL` hoy son `undefined`
  aunque el binding léxico funcione. Hay que publicar las builtins en el
  global object antes de aceptar `globalThis.fetch`.

## Decisiones de alcance

1. **P0: `fetch`, `Headers`, `Request`, `Response`**. `WebSocket` queda P2.
2. **Cuerpo bufferizado**. `text()`, `json()`, `arrayBuffer()`, `bytes()` y
   `blob()` funcionan, pero `response.body` es `null` en P0. No se implementa
   `ReadableStream` todavía; se documenta como desviación y se corrige en P1.
3. **Sin CORS, cookies, caché ni proxy**. Lou no es un navegador. `mode`,
   `credentials`, `cache` y `referrer` se aceptan y se ignoran.
4. **TLS con trust store del sistema**. `std.http.Client` verifica
   certificados y usa `std.crypto.Certificate.Bundle`. No se agrega una opción
   para desactivar la verificación en P0.
5. **Solo `http:` y `https:`**. `data:`, `file:` y `blob:` se rechazan con
   `TypeError` en P0.
6. **Sin streaming de subida**. El body se bufferiza antes de enviar.
7. **Límite de respuesta P0: 32 MiB**. Superarlo rechaza la promesa con
   `TypeError` y un mensaje que incluye el límite. P1 elimina el límite al
   implementar streaming.

## Arquitectura

### 1. Objetos Web (`src/builtins/web_fetch.zig`)

`Headers` usa un mapa case-insensitive con nombres normalizados a minúsculas y
valores separados por `, ` al combinar. `get`/`has`/`delete` normalizan el
nombre. `append` agrega un valor; `set` reemplaza todos. La iteración devuelve
las entradas ordenadas por nombre, como el `Headers` de Node/undici. Expone
`entries`, `keys`, `values`, `forEach` y `[Symbol.iterator]`.

`Request` y `Response` son objetos JS con propiedades internas:

```text
@@type=Request|Response
method, url, headers, body_bytes, body_used, signal
status, statusText, ok, redirected, type, final_url
```

`bodyUsed` pasa a `true` en cuanto se consume el body. Un segundo consumo
lanza `TypeError: Body is unusable`. `clone()` copia bytes y headers; si el
body ya fue usado, lanza `TypeError`.

Constructores públicos P0:

- `new Headers(init?)`; `init` puede ser otro `Headers`, un array de pares o
  un objeto plano.
- `new Request(input, init?)`; `input` string, `URL` o `Request`.
- `new Response(body?, init?)`; body string, `Uint8Array`, `ArrayBuffer` o
  `Blob`.

`Response.error()` y `Response.redirect()` quedan P1.

### 2. `fetch(input, init)`

Devuelve una `Promise` pendiente de inmediato. Acepta:

- `input`: string, `URL` o `Request`;
- `init.method`: `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, `OPTIONS`;
  se normaliza a mayúsculas; métodos prohibidos (`CONNECT`, `TRACE`) lanzan
  `TypeError`;
- `init.headers`: objeto, array de pares o `Headers`;
- `init.body`: string, `Uint8Array`, `ArrayBuffer` o `Blob`; no permitido en
  `GET`/`HEAD`;
- `init.signal`: `AbortSignal`;
- `init.redirect`: `follow` (default, máximo 20), `manual`, `error`;
- `init.duplex`: se acepta `half` y se ignora.

La URL se resuelve con el parser existente (`web_url.zig`), no con
`std.Uri` directamente. Si no hay scheme o el scheme no es HTTP(S),
`TypeError`.

### 3. Scheduler de red

El event loop no puede bloquearse. Se agrega un `FetchScheduler` por entorno:

```zig
pub const FetchJob = struct {
    id: u64,
    state: enum { queued, running, done, failed, aborted },
    request: RequestData,
    promise: *Ast.ObjectValue,
    result: ?ResponseData,
    error: ?FetchError,
};
```

Flujo:

1. `fetch` valida, copia strings/bytes al allocator del entorno y crea la
   promesa con `promise.createPromise(env, "pending", .void)`.
2. Encola el job. Un worker (o un pool acotado a 4) toma el job y usa
   `std.http.Client` con `std.Io` para conectar, enviar y leer.
3. El worker **no toca objetos JS ni promesas**. Solo llena `ResponseData`
   (status, headers, bytes, final_url) y publica una completion en una cola
   protegida por mutex.
4. El hilo principal, en la fase de I/O del event loop, drena completions y
   hace `resolvePromise`/`rejectPromise`. Toda mutación JS queda en el hilo
   principal.
5. Mientras haya jobs pendientes, el event loop no termina. Espera en la cola
   de completions con timeout igual al próximo timer; si no hay timers, espera
   indefinidamente hasta que el job termine o se aborte.

`Environment` gana `fetch_scheduler: ?*FetchScheduler`, cerrado en `deinit`
(joins de workers incluidos). No se usan threads detached.

### 4. Abort

`fetch` registra un listener en `signal` (`web_abort.zig` ya tiene
`addEventListener`) y lo elimina al completar el job. Si el signal ya está
abortado, la promesa se rechaza en el siguiente microtask sin abrir socket.

- Estado `aborted` en el job; la completion se descarta si llega después.
- La promesa se rechaza con el `reason` del signal; si es `undefined`, se crea
  un `DOMException` con `name = "AbortError"` y
  `message = "This operation was aborted"`.
- El worker no puede cancelar un read TLS en curso de forma portable; se
  descarta el resultado y se cierra la conexión al terminar. El rechazo es
  inmediato desde el punto de vista de JS.

### 5. Respuesta

`Response` de `fetch` tiene:

| Campo | Semántica |
|---|---|
| `status` | código HTTP |
| `statusText` | razón del servidor, o la estándar si vino vacía |
| `ok` | `200 <= status <= 299` |
| `headers` | `Headers` de la respuesta |
| `url` | URL final tras redirects |
| `redirected` | `true` si se siguió al menos un redirect |
| `type` | `basic` en P0 |
| `body` | `null` (ver decisiones) |
| `bodyUsed` | booleano |

Métodos: `text()`, `json()`, `arrayBuffer()`, `bytes()`, `blob()`, `clone()`.
Todos devuelven promesas. `json()` usa el parser JSON existente y propaga
`SyntaxError` si el cuerpo no es JSON.

Un status 4xx/5xx **resuelve** la promesa; solo los errores de red, TLS, URL
y abort la rechazan.

### 6. Redirects

- `follow`: hasta 20 saltos; en 301/302/303 el método pasa a `GET` y se
  elimina el body; 307/308 conservan método y body.
- `manual`: devuelve la respuesta 3xx sin seguirla; `location` queda en
  headers.
- `error`: rechaza con `TypeError`.
- Al cambiar de origen se eliminan `authorization`, `cookie` y
  `proxy-authorization`.
- Un loop infinito o más de 20 saltos produce `TypeError`.

### 7. Errores

| Caso | Resultado |
|---|---|
| URL inválida o scheme no HTTP(S) | `TypeError` |
| DNS/TCP/TLS/read | `TypeError` con `cause` |
| abort | rechazo con `AbortError` |
| body en GET/HEAD | `TypeError` |
| body ya usado | `TypeError` |
| header inválido | `TypeError` |
| redirect inválido | `TypeError` |
| status 404/500 | promesa resuelta, `ok=false` |

El mensaje exacto no es contrato; `name`, `code` y `cause` sí lo son cuando
apliquen.

## Tests

Runner `tests/web/run.sh`:

- levanta un servidor HTTP local efímero (Python `http.server` o Zig) en
  `127.0.0.1`; no usa Internet;
- ejecuta `.js` con Node y `.lou` con Lou, con el mismo puerto y `TZ=UTC`;
- compara status, headers normalizados y body;
- limpia el servidor con `trap`.

Endpoints mínimos:

| Endpoint | Caso |
|---|---|
| `/hello` | GET 200 texto |
| `/json` | `json()` |
| `/echo` | método, headers y body |
| `/redirect` | 302 a `/hello` |
| `/redirect-loop` | más de 20 saltos |
| `/status/404` | status no-2xx resuelto |
| `/slow` | abort con `AbortController` |
| `/gzip` | `content-encoding: gzip` |
| `/large` | body > 32 MiB: error controlado |

Tests unitarios Zig: normalización de headers, `bodyUsed`, parseo de URL,
máquina de estados de abort. TLS se valida manualmente contra un servidor
local con CA de prueba; no se agrega un test que dependa de Internet.

## Etapas de implementación

1. **Publicación global + objetos**: `globalThis.fetch/Headers/Request/Response`,
   constructores, `bodyUsed`, `text/json/arrayBuffer/bytes`.
2. **Worker HTTP**: `FetchScheduler`, `std.http.Client`, GET sin body,
   completion queue y espera del event loop.
3. **Request completo**: métodos, body, headers, statusText, errores de red.
4. **Redirects y abort**: follow/manual/error, límite 20, `AbortSignal`.
5. **TLS y endurecimiento**: trust store, gzip, límites de tamaño, fugas,
   cierre ordenado.
6. **P1**: `ReadableStream`, `response.body`, `FormData` como body,
   `URLSearchParams`, `Response.error/redirect`, `Headers.getSetCookie`.

## Criterio de salida

- `fetch('http://127.0.0.1:PORT/hello').then(r => r.text())` devuelve el
  texto correcto.
- `POST` con body y headers llega intacto al servidor.
- `404` resuelve con `ok === false`; DNS inválido rechaza con `TypeError`.
- `AbortController` cancela `/slow` y rechaza con `AbortError`.
- Redirect 302 actualiza `url` y `redirected`.
- `globalThis.fetch` y `globalThis.Headers` existen.
- El proceso no cuelga si un fetch termina ni si se aborta.

## Riesgos y preguntas abiertas

- **Event loop sin I/O**: hay que agregar la fase de espera sin romper timers,
  microtasks ni `process.exit`. Es el cambio más delicado.
- **Thread safety**: `std.Io` y el cliente HTTP se usan en workers; los objetos
  JS solo en el hilo principal.
- **TLS en contenedores**: el bundle de CAs puede no existir. Hay que reportar
  un error claro, no caer a HTTP inseguro.
- **HTTP/2, proxies y cookies** no están en P0.
- **`response.body` null** es una desviación visible; se debe documentar en
  `web-platform-apis.md` hasta P1.
- **Tamaño de body**: bufferizar permite un límite simple, pero no sirve para
  descargas grandes; P1 debe pasar a streaming.

## Archivos de referencia

- `src/builtins/web_url.zig`, `web_abort.zig`, `web_blob.zig`, `web_text.zig`.
- `src/event_loop.zig` — punto de integración.
- `src/builtins/promise/promise.zig` — `createPromise`, `resolvePromise`.
- `specs/todos/pendientes/web-platform-apis.md` — roadmap general.