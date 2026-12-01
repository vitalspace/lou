# Living Tracker — Compat Specs (Auto-Generated)

## status

Generado por `scripts/compat_tracker.py`; no editar a mano.

| Metrica | Valor |
|---|---|
| Snapshot | 2026-12-01 14:47:17 |
| Commit | `619f589` |
| Binario | `zig-out/bin/lou` |
| Fixtures | 143 |
| PASS | 143 |
| FAIL | 0 |
| SKIP | 0 |

## Section 1 — Headline Counts

| Estado | Count |
|---|---|
| Test files total | 143 |
| **PASS** | 143 |
| **FAIL** | 0 |
| SKIP (sin .js) | 0 |
| Specs pendientes | 11 |
| Specs hechos | 61 |

## Section 2 — Failing Tests (first divergence)

## Section 3 — Specs pendientes

| Spec | Estado declarado | Test | Resultado |
|---|---|---|---|
| `builtins-completion.md` | 🟡 PARCIAL — `Array.fromAsync`, `Intl.PluralRules`/`Segmenter` y | `array-from-async` | PASS |
| `full-js-parity-roadmap.md` | 🟡 EN PROGRESO — fases 0, 1 (parcial), 3 (parcial) y 4 (parcial) avanz… | — | sin test |
| `intl-and-timezones.md` | 🟡 PARCIAL — `PluralRules` y `Segmenter` agregados; siguen pendientes … | `intl-expanded` | PASS |
| `language-semantics.md` | 🟡 PARCIAL — strict mode, ASI y labels funcionan; quedan bordes de `ev… | — | sin test |
| `modules-and-packages.md` | 🟡 PARCIAL — loader relativo/absoluto con caché, ciclos, re-exports, | — | sin test |
| `node-platform-apis.md` | 🟡 PARCIAL — `process`, `Buffer` y streams Web están disponibles; falt… | — | sin test |
| `object-model-and-functions.md` | 🟡 PARCIAL — prototipos observables, descriptores, `instanceof` de usu… | — | sin test |
| `runtime-event-loop.md` | ✅ IMPLEMENTADO — `src/event_loop.zig`, timers, microtasks y | — | sin test |
| `test262-harness.md` | 🟡 PARCIAL — runner funcional con smoke test, cache, agrupación por fe… | — | sin test |
| `typescript-tooling.md` | 🟡 PARCIAL — type stripping, checker básico e imports `.ts` listos; fa… | — | sin test |
| `web-platform-apis.md` | 🟡 PARCIAL — P0 completo (URL, texto/base64, Abort, Blob/File/FormData… | — | sin test |

## Section 4 — Drift: specs en `hechos/` cuyo test sigue FAIL

Ninguno.

## Section 5 — How To Regenerate

```bash
zig build release
python3 scripts/compat_tracker.py
bash tests/compat/run.sh   # vista rápida PASS/FAIL
```
