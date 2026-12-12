# Lou

<div align="center">
  <img title="Lou" width="320" height="320" alt="Lou" src="https://github.com/user-attachments/assets/14eb6160-7670-4325-80cb-c83b1f75c266" />

  <p><strong>A JavaScript/TypeScript-compatible scripting language written in Zig.</strong></p>

  <p>
    <img alt="Zig 0.17.1" src="https://img.shields.io/badge/Zig-0.17.1-F7A41D?logo=zig&logoColor=white&style=flat-square" />
    <img alt="206 compatibility fixtures passing" src="https://img.shields.io/badge/compat-206%20fixtures%20passing-2ea44f?style=flat-square" />
    <img alt="Node console parity" src="https://img.shields.io/badge/console-Node%20parity-339933?logo=node.js&logoColor=white&style=flat-square" />
  </p>
</div>

Lou is a scripting language with partial JavaScript/TypeScript support,
implemented in **Zig 0.17.1**. It combines a bytecode VM with a tree-walking
evaluator, a type checker for `.lou`/`.ts` files, and a console implementation
that follows Node's `util.inspect` output.

Current verified status (2026-12-11): **206/207 compatibility
fixtures pass** (1 SKIP by design: `weak-gc`, needs a tracing GC), `zig build test` is green, and the fresh Test262 adoption run
is **18,122 PASS / 24,382 (74.3%)** with 6,251 FAIL and 9 CRASH. Test262 is
not yet at parity; the remaining clusters are tracked in
[`specs/todos/test262-coverage.md`](specs/todos/test262-coverage.md) and the
`specs/todos/pendientes/test262-*.md` specs.

## Highlights

- **JavaScript/TypeScript syntax** — classes (inheritance, `super`, static members, private fields/methods/accessors with brand storage, computed names, getters/setters), closures, arrow functions, default and rest parameters, destructuring, spread, computed properties, generators (`function*`, `yield`), async functions/generators, `enum` (including `const`/`declare`), catch patterns, and `using` / `await using` disposal.
- **Object model** — observable prototype chain, `Object.create`/`getPrototypeOf`/`defineProperty`, property descriptors, sparse arrays with extras-backed accessors, and prototype-based `instanceof` for user constructors.
- **Promises and event loop** — built-in `Promise`, microtasks/nextTick draining, timers, and `await` driving timers/poll handles until settlement.
- **Modern data types** — `BigInt`, `Symbol`, `Map`, `Set`, `WeakRef`, `FinalizationRegistry`, `DisposableStack`, resizable `ArrayBuffer`s, `DataView`, and typed arrays.
- **Node-compatible console** — `dir`, `table`, `trace`, groups, counters, timers, assertion messages, and ANSI colors on real terminals.
- **Node and web platforms** — `process`, `Buffer`, CommonJS `require`, ESM/CJS loaders, `fs`/`path`/`os`/`events`, Node `stream` and `http` (TLS client for `https`), plus web `URL`, text/base64, `AbortController`, `Blob`/`File`/`FormData`, buffered-body `fetch`/`Headers`/`Request`/`Response`, and client `WebSocket` (`ws://`).
- **Intl and time** — `Date` uses the system time zone with DST via ICU; `Intl` constructors (`DateTimeFormat`, `NumberFormat`, `RelativeTimeFormat`, `ListFormat`, `DisplayNames`, `Locale`, `PluralRules`, `Segmenter`) delegate to ICU. `Temporal` remains a documented UTC subset.
- **RegExp engine** — parser, compiler, and VM with capture groups and callbacks.
- **Type checker and `tsconfig.json`** — optional static checking for `.lou`/`.ts`, `checkJs` for `.js`, JSONC `tsconfig.json` discovery with `--tsconfig`/`--no-tsconfig`, and explicit rejection of `.tsx`/`.jsx` in P0.
- **Diagnostics** — `Error.stack` captures evaluator call frames with file and line (column is `1` in P0; VM frames may report line `0`).
- **Bytecode VM + evaluator trampoline** — optimized execution with an AST evaluator fallback; self tail calls in the evaluator run in constant stack space.
- **Compatibility suite** — every fixture is executed by both Lou and Node and diffed byte-for-byte.

## Requirements

- **Zig 0.17.1**
- Node.js (only for `zig build compat`)

## Installation

```bash
git clone https://github.com/vitalspace/lou.git
cd lou
zig build release
```

The binary is written to `zig-out/bin/lou`.

## Usage

```bash
./zig-out/bin/lou run script.js
./zig-out/bin/lou run script.lou
./zig-out/bin/lou run --tsconfig path/to/tsconfig.json script.ts
./zig-out/bin/lou run --no-tsconfig script.ts
```

`.lou` and `.ts` files go through the type checker; `.js` files skip it unless
`checkJs` is enabled by `tsconfig.json`. Entry files ending in `.tsx` or
`.jsx` are rejected explicitly in P0 (no JSX transform).

## Build

```bash
zig build             # Debug build (leak checking enabled)
zig build release     # ReleaseFast build (use this for benchmarks)
zig build test        # Unit tests + compatibility suite
zig build compat      # Compatibility suite only (requires Node)
zig build run -- run script.js
```

> Debug builds use Zig's safety allocator with leak detection. They are
> intentionally slower; benchmark with `zig build release`.

## Benchmarks

`bench.sh` runs the profiler in `profiler/` and turns the results into charts.

```bash
./bench.sh main                  # Lou vs Node on js/main.js (50 runs, deep)
./bench.sh arrays                # Lou vs Bun on js/arrays/arrays.js
./bench.sh benchmark --lou --node --bun --mode deep js/main.js
./bench.sh compat                # every tests/compat fixture: Lou vs Node vs Bun
./bench.sh compat --runs 30      # more samples per fixture (default: 20)
./bench.sh plot                  # charts for every saved result
./bench.sh plot --open           # ... and open the HTML report
```

`compat` is the regression sweep: it runs every fixture in `tests/compat/`
through the profiler, compares Lou's median against the fastest rival and writes
`bench-results/compat-<stamp>/report.md` with the summary, each fixture where
Lou is slower, near-ties, and fixtures that crash or exit non-zero. The raw
medians live in `report.json` and `ratios.png` plots the comparison.

Every run is saved to `bench-results/<timestamp>-<script>.json` and charted into
`bench-results/latest/`:

| File | Metric |
| --- | --- |
| `00-dashboard.png` | all charts in one image |
| `01-wall-time.png` | execution time, median with min/max whiskers |
| `02-cpu-usage.png` | user vs kernel CPU time, and CPU utilisation |
| `03-memory.png` | peak RSS and how much it varies between runs |
| `04-distribution.png` | every individual run (box plot + scatter) |
| `05-system.png` | page faults and context switches |
| `06-ratios.png` | wall, CPU and memory as a multiple of the fastest runtime |
| `07-history.png` | trends across all saved results |
| `index.html` | all of the above plus a summary table |

Charts need Python 3 with matplotlib:

```bash
sudo pacman -S python-matplotlib      # Arch
sudo apt install python3-matplotlib   # Debian/Ubuntu
```

The renderer is `scripts/bench_plot.py`; it also works on any profiler JSON:

```bash
python3 scripts/bench_plot.py results.json -o out/ --open
```

## Console parity

`console` is not a thin wrapper around `log`. It follows Node's behavior for
streams, formatting, and terminal colors:

- `log`, `info`, and `debug` write to **stdout**; `error`, `warn`, and `trace` write to **stderr**.
- `dir(value, options)` supports `depth`, `colors`, `maxArrayLength`, and `sorted`.
- `table(data, properties)` builds the same grid as Node, including `(index)`, headers, borders, and column alignment.
- On a TTY, table cells and inspected values use Node's ANSI palette. Widths ignore escape bytes, so colored and plain output align identically.
- `NO_COLOR` and `TERM=dumb` disable colors, matching Node and Bun.
- `assert`, `count`, `countReset`, `group`, `groupEnd`, `trace`, `time`, `timeEnd`, and `clear` are implemented.

```js
const users = [
  { name: "Ada", age: 36, active: true },
  { name: "Linus", age: 56, active: false },
];

console.table(users);
console.dir(users[0], { depth: 1, colors: true });
console.trace("done");
```

`table` and `dir` are built for allocation-sensitive paths: each cell is
formatted once and the whole table is flushed in one pass. A 1,000-row,
three-column table renders in roughly **1.3–1.7 ms** in ReleaseFast on the
development machine.

## Builtins

| Area | Provided |
| --- | --- |
| Console | `console.*` — the full set listed above |
| Collections | `Array`, `Object`, `Map`, `Set`, iterators |
| Text | `String`, `RegExp`, `JSON` |
| Numbers | `Number`, `Boolean`, `BigInt`, `Math`, `parseInt`, `parseFloat`, `isFinite`, `isNaN` |
| Time | `Date` (system zone/DST via ICU), `Intl` on ICU, `Temporal` (UTC subset) |
| Promises | `Promise`, timers, `process.nextTick` |
| Node | `process`, `Buffer`, `require`, ESM/CJS loaders, `fs`, `path`, `os`, `events`, `stream`, `http`/`https` client |
| Web | `URL`, text/base64, `AbortController`, `Blob`/`File`/`FormData`, `fetch`, client `WebSocket` (`ws://`) |
| Runtime | `Symbol`, `WeakRef`, `FinalizationRegistry`, `DisposableStack`, URI helpers |

Method coverage varies; the compatibility fixtures under `tests/compat/` document
what is currently exercised.

## Architecture

```text
src/
├── main.zig            # CLI entry point
├── lexer.zig           # Tokenizer
├── parser.zig          # AST construction
├── ast.zig             # AST definitions
├── evaluator.zig       # Tree-walking evaluator
├── vm.zig              # Bytecode VM
├── optimizations.zig   # Optimizer
├── type_checker.zig    # Static checks for .lou/.ts
├── environment.zig     # Scopes, frames, runtime state
├── builtins/           # console, array, string, json, regex, ...
├── types/              # Runtime values and objects
└── utils/              # Shared helpers

tests/
├── compat/             # .lou fixtures + Node .js counterparts
└── ...                 # Zig unit tests

scripts/
└── test262.py         # Test262 conformance harness
```

## Testing

```bash
zig build test
```

Current status:

- **206** JavaScript compatibility fixtures pass against Node (207 total; `weak-gc` is SKIP by design until a tracing GC exists).
- The Zig unit suite passes as part of `zig build test` (see `Build Summary`
  for the exact step count on your Zig version).
- Dedicated suites: `tests/ts/run.sh` (TypeScript/`tsconfig`), `tests/modules/run.sh`
  (module loaders), and `tests/web/run.sh` (fetch/WebSocket against local servers).
- Template literals support nested substitutions and tagged templates, including `String.raw` tags and template-object `.raw` segments.
- `console-output` and `console-inspection` match Node exactly, including ANSI output on a TTY.

The compatibility runner strips ANSI before diffing, so color behavior is also
covered by dedicated unit tests and a PTY diff against Node.

### Test262 conformance

`scripts/test262.py` runs the official ECMAScript conformance suite without
adding a Python dependency or vendoring the Test262 checkout. Point it at a
local clone and choose a suite:

```bash
git clone --depth 1 --filter=blob:none --sparse \
  https://github.com/tc39/test262.git /tmp/test262
cd /tmp/test262 && git sparse-checkout set test/language/expressions test/harness
cd /home/vital/Desktop/lou

python3 scripts/test262.py --test262-dir /tmp/test262 \
  --suite language/expressions --limit 50 --allow-failures \
  --json /tmp/test262.json
```

The harness parses Test262 frontmatter, injects the standard harness files,
copies sibling fixtures (e.g. dynamic-import `*_FIXTURE.js`) into the temp
dir, defines `$DONE` completion markers for async tests, runs sloppy and
strict variants, and checks parse/runtime negative tests. Module and async
tests execute (there is no automatic SKIP for them). The runner has its own
smoke test:

```bash
python3 scripts/test262.py --self-test
```

Latest full adoption measurement (2026-12-10, HEAD `c6401c5`):

| Suite | PASS | FAIL | CRASH | Pass rate |
| --- | ---: | ---: | ---: | ---: |
| `language/expressions` | 8,405 | 2,891 | 6 | 74.4% |
| `language/statements` | 7,760 | 1,693 | 2 | 82.1% |
| `language/literals` | 491 | 45 | 0 | 91.6% |
| `built-ins/Array` | 1,466 | 1,622 | 1 | 47.5% |
| **Total** | **18,122** | **6,251** | **9** | **74.3%** |

Remaining clusters (largest first): `Array.prototype` semantics,
class elements/destructuring, dynamic-import/module semantics
(including stage-3 `import.defer`/`import.source`), async-generator
resumption, compound assignment, and operator coercion. See
[`specs/todos/test262-coverage.md`](specs/todos/test262-coverage.md).

## Philosophy

Lou will never abandon Zig development. If Zig lacks something Lou needs to be
fast and efficient, we will use interoperability with C/C++.
