# Living Tracker — Compat Specs (Auto-Generated)

## status

Generado por `scripts/compat_tracker.py`; no editar a mano.

| Metrica | Valor |
|---|---|
| Snapshot | 2026-12-09 12:15:52 |
| Commit | `ff2fe69` |
| Binario | `zig-out/bin/lou` |
| Fixtures | 179 |
| PASS | 179 |
| FAIL | 0 |
| SKIP | 0 |

## Section 1 — Headline Counts

| Estado | Count |
|---|---|
| Test files total | 179 |
| **PASS** | 179 |
| **FAIL** | 0 |
| SKIP (sin .js) | 0 |
| Specs pendientes | 11 |
| Specs hechos | 61 |

## Section 2 — Failing Tests (first divergence)

## Section 3 — Specs pendientes

| Spec | Estado declarado | Test | Resultado |
|---|---|---|---|
| `builtins-completion.md` | 🟡 PARCIAL (2026-12-02) — `Array.fromAsync`, `Intl.PluralRules`/`Segme… | `array-from-async` | PASS |
| `full-js-parity-roadmap.md` | 🟡 EN PROGRESO — fases 0, 1 (parcial), 3 (parcial) y 4 (parcial) avanz… | — | sin test |
| `intl-and-timezones.md` | 🟡 PARCIAL — `PluralRules` y `Segmenter` agregados; siguen pendientes … | `intl-expanded` | PASS |
| `language-semantics.md` | 🟢 CRITERIOS DE ACEPTACIÓN CUMPLIDOS (2026-12-02) — strict mode real e… | — | sin test |
| `modules-and-packages.md` | 🟡 PARCIAL (2026-12-02) — loader relativo/absoluto con caché, ciclos, | — | sin test |
| `node-platform-apis.md` | 🟡 PARCIAL — P0 completo: `process`, `Buffer`, `require` CommonJS, `pa… | — | sin test |
| `object-model-and-functions.md` | 🟡 PARCIAL (2026-12-02) — prototipos observables, descriptores, `insta… | — | sin test |
| `runtime-event-loop.md` | ✅ IMPLEMENTADO — `src/event_loop.zig`, timers, microtasks y | — | sin test |
| `test262-harness.md` | 🟡 PARCIAL — runner funcional con smoke test, cache, agrupación por fe… | — | sin test |
| `typescript-tooling.md` | 🟡 PARCIAL — type stripping, checker básico, imports `.ts` y `enum` li… | — | sin test |
| `web-platform-apis.md` | 🟡 PARCIAL — P0 completo (URL, texto/base64, Abort, Blob/File/FormData… | — | sin test |

## Section 4 — Drift: specs en `hechos/` cuyo test sigue FAIL

Ninguno.

## Section 5 — How To Regenerate

```bash
zig build release
python3 scripts/compat_tracker.py
bash tests/compat/run.sh   # vista rápida PASS/FAIL
```
