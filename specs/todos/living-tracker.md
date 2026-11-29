# Living Tracker — Compat Specs (Auto-Generated)

## status

Generado por `scripts/compat_tracker.py`; no editar a mano.

| Metrica | Valor |
|---|---|
| Snapshot | 2026-11-29 17:21:52 |
| Commit | `a6b8bca` |
| Binario | `zig-out/bin/lou` |
| Fixtures | 126 |
| PASS | 126 |
| FAIL | 0 |
| SKIP | 0 |

## Section 1 — Headline Counts

| Estado | Count |
|---|---|
| Test files total | 126 |
| **PASS** | 126 |
| **FAIL** | 0 |
| SKIP (sin .js) | 0 |
| Specs pendientes | 11 |
| Specs hechos | 61 |

## Section 2 — Failing Tests (first divergence)

## Section 3 — Specs pendientes

| Spec | Estado declarado | Test | Resultado |
|---|---|---|---|
| `builtins-completion.md` | 🟡 PARCIAL — Symbol completo; faltan statics, colecciones ES2025 y mét… | — | sin test |
| `full-js-parity-roadmap.md` | ❌ PENDIENTE | — | sin test |
| `intl-and-timezones.md` | ❌ PENDIENTE | — | sin test |
| `language-semantics.md` | ❌ PENDIENTE | — | sin test |
| `modules-and-packages.md` | ❌ PENDIENTE | — | sin test |
| `node-platform-apis.md` | ❌ PENDIENTE | — | sin test |
| `object-model-and-functions.md` | 🟡 PARCIAL — prototipos observables, descriptores, `instanceof` de usu… | — | sin test |
| `runtime-event-loop.md` | ❌ PENDIENTE | — | sin test |
| `test262-harness.md` | 🟡 PARCIAL — runner funcional con smoke test, cache, agrupación por fe… | — | sin test |
| `typescript-tooling.md` | ❌ PENDIENTE | — | sin test |
| `web-platform-apis.md` | ❌ PENDIENTE | — | sin test |

## Section 4 — Drift: specs en `hechos/` cuyo test sigue FAIL

Ninguno.

## Section 5 — How To Regenerate

```bash
zig build release
python3 scripts/compat_tracker.py
bash tests/compat/run.sh   # vista rápida PASS/FAIL
```
