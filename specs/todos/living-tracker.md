# Living Tracker — Compat Specs (Auto-Generated)

## status

Generado por `scripts/compat_tracker.py`; no editar a mano.

| Metrica | Valor |
|---|---|
| Snapshot | 2026-12-09 17:35:41 |
| Commit | `9a4b709` |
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
| Specs pendientes | 25 |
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
| `test262-array-builtins.md` | 🟡 PARCIAL — ver baseline. Crashes/timeouts de Array van también en `t… | — | sin test |
| `test262-async-functions.md` | 🟡 PARCIAL — ver baseline. Reanudación de `await`: `test262-async-gene… | — | sin test |
| `test262-async-generators.md` | 🟡 PARCIAL — baseline 2026-12-09: `language/expressions/async-generato… | — | sin test |
| `test262-class-parser.md` | 🟡 PARCIAL — progreso: nombres computados (`ea76021`) +152 PASS en | — | sin test |
| `test262-computed-property-names.md` | 🟡 PARCIAL — progreso: accessors computados (`ea76021`) + métodos | — | sin test |
| `test262-crash-robustness.md` | 🔴 ABIERTO — baseline 2026-12-09: 69 crashes (señal 6) y 72 timeouts de | — | sin test |
| `test262-dynamic-import.md` | 🟡 PARCIAL — progreso: fixtures copiados (`03263df`) 421→434 PASS; | — | sin test |
| `test262-expression-semantics.md` | 🟡 PARCIAL — baseline 2026-12-09 sobre 24.373 tests (45,8% PASS global… | — | sin test |
| `test262-generators-yield.md` | 🟡 PARCIAL — ver baseline. Async generators: `test262-async-generators… | — | sin test |
| `test262-harness.md` | 🟡 PARCIAL — runner funcional con smoke test, agrupación por feature y | — | sin test |
| `test262-literals-residual.md` | 🟡 PARCIAL — ver baseline. `language/literals` ya es la suite más verd… | — | sin test |
| `test262-loops-head.md` | 🟡 PARCIAL — progreso medido (`ea76021`/`9a4b709`): `for` 99→361 PASS | — | sin test |
| `test262-operators.md` | 🟡 PARCIAL — ver baseline. `compound-assignment` tiene muestra verific… | — | sin test |
| `test262-statements-residual.md` | 🟡 PARCIAL — ver baseline. Cola larga tras los clusters grandes; ningú… | — | sin test |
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
