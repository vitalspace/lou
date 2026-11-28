# Living Tracker — Compat Specs (Auto-Generated)

## status

Generado por `scripts/compat_tracker.py`; no editar a mano.

| Metrica | Valor |
|---|---|
| Snapshot | 2026-11-28 13:39:53 |
| Commit | `a56a851` |
| Binario | `zig-out/bin/lou` |
| Fixtures | 108 |
| PASS | 108 |
| FAIL | 0 |
| SKIP | 0 |

## Section 1 — Headline Counts

| Estado | Count |
|---|---|
| Test files total | 108 |
| **PASS** | 108 |
| **FAIL** | 0 |
| SKIP (sin .js) | 0 |
| Specs pendientes | 0 |
| Specs hechos | 61 |

## Section 2 — Failing Tests (first divergence)

## Section 3 — Specs pendientes

| Spec | Estado declarado | Test | Resultado |
|---|---|---|---|

## Section 4 — Drift: specs en `hechos/` cuyo test sigue FAIL

Ninguno.

## Section 5 — How To Regenerate

```bash
zig build release
python3 scripts/compat_tracker.py
bash tests/compat/run.sh   # vista rápida PASS/FAIL
```
