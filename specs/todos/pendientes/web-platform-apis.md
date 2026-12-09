# Web platform APIs

## status
🟡 PARCIAL — P0 completo (URL, texto/base64, Abort, Blob/File/FormData), P1
con `fetch`/`Headers`/`Request`/`Response` (cuerpo bufferizado) y P2 parcial
(`crypto.randomUUID`, `crypto.getRandomValues`, `crypto.subtle.digest` con
SHA-1/256/384/512 y `performance.now`); cliente `WebSocket` (`ws://`) listo.
Faltan `wss://`, streaming y `crypto.subtle` restante. El contrato de fetch
está en [`specs/web/fetch-contract.md`](../../web/fetch-contract.md).

## Problema

Lou ya tiene las APIs Web sin red; falta la capa de red y algunos extras.

## Baseline

```js
typeof URL;          // function
typeof TextEncoder;  // function
typeof fetch;        // undefined
```

- Implementados: `URL`/`URLSearchParams`, `TextEncoder`/`TextDecoder`,
  `atob`/`btoa`, `AbortController`/`AbortSignal`, `Blob`/`File`/`FormData`
  (`src/builtins/web_*.zig`).
- Fixtures: `tests/compat/web-apis`, `web-blob` y `web-crypto-performance`;
  `tests/web/run.sh` levanta un servidor local y compara `fetch` contra Node.
  No existen `web-url` ni `web-text` como archivos separados.
- `crypto` y `performance` están expuestos como globales y en `globalThis`.
- `globalThis.URL`/`globalThis.TextEncoder` son `undefined`; solo funcionan
  como identificadores léxicos. Es un prerrequisito de fetch.

## Alcance

### P0 — Sin red
- `URL` y `URLSearchParams` (parseo, `searchParams`, `toString`, `href`).
- `TextEncoder`/`TextDecoder` (UTF-8; después otros encodings).
- `atob`/`btoa` (validación de base64).
- `AbortController`/`AbortSignal` (para fetch y APIs futuras).
- `Blob`, `File`, `FormData` (representación en memoria).
- `queueMicrotask` (coordinado con event loop).

### P1 — Red
- ✅ `fetch` con `GET`/`POST`, headers, body, redirects y abort previo.
  Contrato: [`specs/web/fetch-contract.md`](../../web/fetch-contract.md).
- ✅ `Response.json()`, `text()`, `arrayBuffer()`, `bytes()`, `blob()`,
  `clone()`, `status`, `ok`, `headers`; body bufferizado y `response.body ===
  null`.
- ✅ TLS: `std.http.Client` nativo con trust store del sistema; sin libcurl.
- ❌ `WebSocket` (solo después de estabilizar fetch).

### P2 — Extras
- ✅ `crypto.randomUUID`, `crypto.getRandomValues` y `crypto.subtle.digest`
  (SHA-1/256/384/512, devuelve `Promise<ArrayBuffer>`); falta el resto de
  `crypto.subtle` (encrypt/decrypt, keys, sign).
- `structuredClone` ya existe; validar tipos Web.
- ✅ `performance.now` (útil para benchmarks).

## Diseño

- Implementar `URL`/`URLSearchParams` en Zig puro (sin red).
- `TextEncoder`/`Decoder` sobre UTF-8 y `Buffer` cuando exista.
- `fetch` como tarea del event loop; no bloquear el hilo.
- Reutilizar el cliente HTTP de `node-platform-apis.md` si se implementa antes.

## Tests

- `tests/compat/web-apis.js` / `.lou`.
- `tests/compat/web-blob.js` / `.lou`.
- `tests/web/run.sh` con un servidor local efímero para fetch.
- Tests de abort/timeout sin red externa.

## Criterio de aceptación

- `new URL("https://x.test/a?b=1").searchParams.get("b") === "1"`. ✅
- `new TextDecoder().decode(new TextEncoder().encode("ñ")) === "ñ"`. ✅
- `fetch` contra servidor local devuelve status/body correctos y respeta abort. ❌
  (ver `specs/web/fetch-contract.md`).
- Sin tests que dependan de Internet. ✅

## Dependencias

- `runtime-event-loop.md` para async/abort.
- `node-platform-apis.md` para Buffer/http compartido.
- `specs/web/fetch-contract.md` para el contrato ejecutable.

## Gotchas

- `URL` no es `path`: no normalizar rutas de filesystem con URL.
- `btoa` es Latin-1, no UTF-8; no confundir con base64 de Buffer.
- No prometer CORS/navegador: Lou no tiene origin ni DOM.