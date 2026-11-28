# Integración ICU para localeCompare / normalize / toLocale*

## status
✅ COMPLETADO

## Implementación
- `src/builtins/icu_shim.c` — fachada C mínima sobre ICU4C (`unorm2`, `u_strToLower/Upper`, `ucol`). Evita los macros versionados de los headers de ICU.
- `src/builtins/icu.zig` — wrapper Zig con `normalize`, `toLowerCase`, `toUpperCase` y `collate`.
- `src/builtins/string/{normalize,toLocaleLowerCase,toLocaleUpperCase,localeCompare}.zig` usan ICU cuando está disponible y conservan los fallbacks anteriores para builds sin enlace nativo.
- `build.zig` enlaza `icuuc`/`icui18n` y compila el shim C en el módulo Lou.

## Comportamiento
- `normalize("NFC"|"NFD"|"NFKC"|"NFKD")` usa ICU.
- `localeCompare` usa collation ICU con locale, sensitivity y `ignorePunctuation`.
- `toLocaleLowerCase`/`toLocaleUpperCase` respetan reglas de locale (turco, alemán, griego).
- En `zig test` no se enlaza ICU: `icu.native_available` es falso, los tests unitarios nativos se omiten y se usan los fallbacks. El binario `lou` siempre usa ICU.

## Tests
- `tests/compat/string-icu.js` / `.lou`: collation alemana, NFD/NFC, casing turco/alemán/griego. PASS contra Node.
- Tests unitarios ICU en `src/builtins/icu.zig` (4). `zig build test` los ejecuta con ICU nativo; `zig test` directo verifica el contrato de fallback sin omitir ningún test.

## Limitaciones
- Requiere ICU del sistema en tiempo de enlace; no se empaqueta ICU estático.
- Los fallbacks sin ICU siguen siendo incompletos por diseño.