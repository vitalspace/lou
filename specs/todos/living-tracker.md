# Living Tracker — Compat Specs (Auto-Generated)

## status

Generado por `scripts/compat_tracker.py`; no editar a mano.

| Metrica | Valor |
|---|---|
| Snapshot | 2026-12-10 02:09:01 |
| Commit | `c6401c5` |
| Binario | `zig-out/bin/lou` |
| Fixtures | 187 |
| PASS | 187 |
| FAIL | 0 |
| SKIP | 0 |

## Section 1 — Headline Counts

| Estado | Count |
|---|---|
| Test files total | 187 |
| **PASS** | 187 |
| **FAIL** | 0 |
| SKIP (sin .js) | 0 |
| Specs pendientes | 41 |
| Specs hechos | 61 |

## Section 2 — Failing Tests (first divergence)

## Section 3 — Specs pendientes

| Spec | Estado declarado | Test | Resultado |
|---|---|---|---|
| `builtins-completion.md` | 🟡 PARCIAL (2026-12-02) — `Array.fromAsync`, `Intl.PluralRules`/`Segme… | `array-from-async` | PASS |
| `full-js-parity-roadmap.md` | 🟡 EN PROGRESO — fases 0, 1 (parcial), 3 (parcial) y 4 (parcial) avanz… | — | sin test |
| `intl-and-timezones.md` | 🟡 PARCIAL — `Date` usa timezone local real vía ICU (con DST) y los | `intl-expanded` | PASS |
| `language-semantics.md` | 🟢 CRITERIOS DE ACEPTACIÓN CUMPLIDOS (2026-12-02) — strict mode real e… | — | sin test |
| `modules-and-packages.md` | 🟡 PARCIAL (2026-12-02) — loader relativo/absoluto con caché, ciclos, | — | sin test |
| `node-platform-apis.md` | 🟡 PARCIAL — P0 completo: `process`, `Buffer`, `require` CommonJS, `pa… | — | sin test |
| `object-model-and-functions.md` | 🟡 PARCIAL (2026-12-02) — prototipos observables, descriptores, `insta… | — | sin test |
| `runtime-event-loop.md` | ✅ IMPLEMENTADO — `src/event_loop.zig`, timers, microtasks y | — | sin test |
| `test262-array-builtins.md` | 🟡 PARCIAL — progreso: callbacks vía `callFunctionValue` (`09e2331`), | — | sin test |
| `test262-array-from-length.md` | 🟡 PARCIAL — persisten timeouts por longitudes enormes y fallos ES5 de… | — | sin test |
| `test262-array-iteration-callbacks.md` | 🔴 ABIERTO — cluster más grande de `built-ins/Array/prototype` junto a… | — | sin test |
| `test262-array-mutation.md` | 🔴 ABIERTO — `splice` (74/81), `slice` (65/71), `concat` (63/69), `sor… | — | sin test |
| `test262-array-reduce.md` | 🔴 ABIERTO — `reduce`/`reduceRight` ya iteran genérico, pero persisten… | — | sin test |
| `test262-array-search.md` | 🔴 ABIERTO — búsqueda con coerciones de `length`/`fromIndex`, getters … | — | sin test |
| `test262-async-functions.md` | 🟡 PARCIAL — progreso: drenado de timers en `await` (`9ec3af3`): | — | sin test |
| `test262-async-generators-resume.md` | 🟡 PARCIAL — progreso medido: async-generator expr 102→434, stmt 38→20… | — | sin test |
| `test262-async-generators.md` | 🟡 PARCIAL — progreso: `await` drena timers hasta asentarse | — | sin test |
| `test262-class-parser.md` | 🟡 PARCIAL — progreso medido: expressions/class 1.465→2.722, | — | sin test |
| `test262-class-semantics.md` | 🔴 ABIERTO — tras los fixes de parser/descriptores/privados, quedan 1.… | — | sin test |
| `test262-compound-assignment.md` | 🔴 ABIERTO — 369 FAIL: mezcla TypeMismatch (142), Thrown (113) y Unexp… | — | sin test |
| `test262-computed-property-names.md` | 🟡 PARCIAL — progreso: accessors computados (`ea76021`) + métodos | — | sin test |
| `test262-crash-robustness.md` | 🔴 ABIERTO — progreso: `Array/from` 6→0 (`09e2331`); conversión | — | sin test |
| `test262-crashes-signal6.md` | 🔴 ABIERTO — 9 crashes en la corrida fresca: 6 BigInt (division/modulu… | — | sin test |
| `test262-dynamic-import-modules.md` | 🟡 PARCIAL — `import(expr)` básico funciona; el residual es semántica … | — | sin test |
| `test262-dynamic-import.md` | 🟡 PARCIAL — progreso: fixtures copiados (`03263df`) 421→434 PASS; | — | sin test |
| `test262-expression-semantics.md` | 🟡 PARCIAL — baseline 2026-12-09 sobre 24.373 tests (45,8% PASS global… | — | sin test |
| `test262-generators-yield.md` | 🟡 PARCIAL — ver baseline. Async generators: `test262-async-generators… | — | sin test |
| `test262-harness.md` | 🟡 PARCIAL — runner funcional con smoke test, agrupación por feature y | — | sin test |
| `test262-literals-residual.md` | 🟡 PARCIAL — ver baseline. `language/literals` ya es la suite más verd… | — | sin test |
| `test262-loops-dstr-try-using.md` | 🟡 PARCIAL — IteratorClose y propagación de throws del loop-env ya est… | — | sin test |
| `test262-loops-head.md` | 🟡 PARCIAL — progreso medido (`ea76021`/`9a4b709`): `for` 99→361 PASS | — | sin test |
| `test262-object-literals.md` | 🟡 PARCIAL — el frente histórico era sintaxis (computed names), hoy do… | — | sin test |
| `test262-operators-coercion.md` | 🟡 PARCIAL — shifts/bitwise ya tienen ToInt32, pero quedan 277 FAIL po… | — | sin test |
| `test262-operators.md` | 🟡 PARCIAL — ver baseline. `compound-assignment` tiene muestra verific… | — | sin test |
| `test262-regexp-literals.md` | 🟡 PARCIAL — `language/literals` está al 91,6%; los 45 FAIL son entera… | — | sin test |
| `test262-statements-residual.md` | 🟡 PARCIAL — ver baseline. Cola larga tras los clusters grandes; ningú… | — | sin test |
| `test262-super-function-switch.md` | 🟡 PARCIAL — 120 FAIL+CRASH, casi todos `Thrown`: `arguments` en funci… | — | sin test |
| `test262-timeouts.md` | 🔴 ABIERTO — 41 timeouts en la corrida fresca; el grueso sigue en `bui… | — | sin test |
| `test262-try-catch-using.md` | 🟡 PARCIAL — progreso: patrones en `catch` (`ea76021`) 73→91 PASS (+18) | — | sin test |
| `typescript-tooling.md` | 🟡 PARCIAL — type stripping, checker básico, imports `.ts`, `enum`, | — | sin test |
| `web-platform-apis.md` | 🟡 PARCIAL — P0 completo (URL, texto/base64, Abort, Blob/File/FormData… | — | sin test |

## Section 4 — Drift: specs en `hechos/` cuyo test sigue FAIL

Ninguno.

## Section 5 — How To Regenerate

```bash
zig build release
python3 scripts/compat_tracker.py
bash tests/compat/run.sh   # vista rápida PASS/FAIL
```
