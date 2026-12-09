#!/usr/bin/env python3
"""Minimal Test262 runner for Lou.

Test262 is intentionally not vendored. Point the runner at a checkout:

    python3 scripts/test262.py --test262-dir /path/to/test262
    python3 scripts/test262.py --test262-dir /path/to/test262 \
        --suite language/expressions --limit 200 --json /tmp/t262.json

The runner understands the frontmatter subset needed by most tests: flags,
includes, features and negative parse/runtime expectations. Module and async
tests are reported as SKIP until the module loader and event loop exist.
"""
from __future__ import annotations

import argparse
import functools
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BINARY = ROOT / "zig-out" / "bin" / "lou"
DEFAULT_TIMEOUT = 15.0
DEFAULT_INCLUDES = ("sta.js", "assert.js")

HOST_PRELUDE = """\
var $262 = {
  global: globalThis,
  evalScript: function (source) { return eval(source); },
  createRealm: function () { return { global: { parseInt: parseInt, eval: function (source) { return (0, eval)(source); } } }; },
  detachArrayBuffer: function () { throw new Error("$262.detachArrayBuffer is not supported"); },
  gc: function () {}
};
function print(value) { console.log(String(value)); }
var $DONE = function (error) {
  if (error) {
    console.log("__TEST262_DONE_ERROR__ " + (error && error.name ? error.name : String(error)));
  } else {
    console.log("__TEST262_DONE__");
  }
};
""".lstrip()

ASYNC_DONE_OK = ("__TEST262_DONE__", "Test262:AsyncTestComplete")
ASYNC_DONE_FAIL = ("__TEST262_DONE_ERROR__", "Test262:AsyncTestFailure")


@functools.lru_cache(maxsize=4096)
def parse_frontmatter(source: str) -> dict:
    """Parse the small YAML-ish block Test262 puts at the top of each test."""
    meta = {"flags": [], "includes": [], "features": [], "negative": None}
    match = re.search(r"/\*---(.*?)---\*/", source, re.S)
    if not match:
        return meta

    active_key = None
    in_negative = False
    for raw_line in match.group(1).splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("- "):
            if active_key in ("flags", "includes", "features"):
                meta[active_key].append(line[2:].strip())
            continue
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        key = key.strip()
        value = value.strip()
        if key == "negative":
            meta["negative"] = {}
            in_negative = True
            active_key = None
            continue
        if key in ("flags", "includes", "features"):
            in_negative = False
            active_key = key
            if value.startswith("[") and value.endswith("]"):
                inside = value[1:-1].strip()
                if inside:
                    meta[key].extend(item.strip() for item in inside.split(","))
            elif value:
                meta[key].append(value)
            continue
        if in_negative and key in ("phase", "type"):
            meta["negative"][key] = value
    return meta


def find_test_root(root: Path) -> Path:
    candidate = root / "test"
    return candidate if candidate.is_dir() else root


def discover(root: Path, suite: str | None) -> list[Path]:
    base = find_test_root(root)
    if suite:
        base = base / suite
        if base.is_file():
            return [base]
        if not base.is_dir():
            raise SystemExit(f"suite not found: {base}")
    if not base.exists():
        raise SystemExit(f"test root not found: {base}")
    paths = []
    for path in sorted(base.rglob("*.js")):
        rel = path.relative_to(find_test_root(root))
        if any(part.startswith("_") for part in rel.parts):
            continue
        if "harness" in rel.parts:
            continue
        paths.append(path)
    return paths


@functools.lru_cache(maxsize=256)
def load_harness(root: Path, includes: tuple[str, ...]) -> tuple[str, list[str]]:
    harness_dir = root / "harness"
    chunks = []
    missing = []
    for name in includes:
        path = harness_dir / name
        if path.is_file():
            chunks.append(path.read_text(encoding="utf-8", errors="replace"))
        else:
            missing.append(name)
    return "\n".join(chunks), missing


def negative_error_name(meta: dict) -> str:
    negative = meta.get("negative") or {}
    return negative.get("type", "Error")


def wrap_runtime_negative(source: str, expected: str) -> str:
    check = (
        f"if (e && (e.name === {expected!r} || e instanceof {expected})) {{"
        f" console.log(\"__TEST262_NEGATIVE_OK__\"); }} else {{"
        f" console.log(\"__TEST262_NEGATIVE_WRONG__\"); }} "
    )
    return "try {\n" + source + "\n} catch (e) {\n" + check + "\n}\n"


def make_source(root: Path, path: Path, strict: bool) -> tuple[str, list[str]]:
    source = path.read_text(encoding="utf-8", errors="replace")
    meta = parse_frontmatter(source)
    includes = list(dict.fromkeys((*DEFAULT_INCLUDES, *meta["includes"])))
    harness, missing = load_harness(root, tuple(includes))
    prefix = '"use strict";\n' if strict else ""
    body = prefix + HOST_PRELUDE + "\n" + harness + "\n" + source
    if meta["negative"] and meta["negative"].get("phase") == "runtime":
        body = wrap_runtime_negative(body, negative_error_name(meta))
    return body, missing


def variants_for(meta: dict) -> list[bool]:
    flags = set(meta["flags"])
    if "module" in flags:
        # Module code is always strict; the same source is exercised once.
        return [False]
    if "onlyStrict" in flags:
        return [True]
    if "noStrict" in flags:
        return [False]
    return [False, True]


def run_one(binary: Path, root: Path, path: Path, timeout: float) -> dict:
    source = path.read_text(encoding="utf-8", errors="replace")
    meta = parse_frontmatter(source)
    flags = set(meta["flags"])
    record = {
        "test": str(path.relative_to(find_test_root(root))),
        "flags": meta["flags"],
        "features": meta["features"],
        "variants": 0,
        "status": "PASS",
        "reason": "",
    }
    variants = variants_for(meta)
    if not variants:
        record["status"] = "SKIP"
        record["reason"] = "unsupported flags: " + ", ".join(sorted(flags))
        return record

    with tempfile.TemporaryDirectory(prefix="lou-t262-") as tmp:
        tmp_path = Path(tmp)
        # Copy sibling fixtures (e.g. dynamic-import *_FIXTURE.js) so
        # relative imports resolve like in a real checkout.
        try:
            for sibling in path.parent.iterdir():
                if sibling.is_file() and sibling != path:
                    shutil.copy2(sibling, tmp_path / sibling.name)
        except OSError:
            pass
        for index, strict in enumerate(variants):
            try:
                body, missing = make_source(root, path, strict)
            except OSError as exc:
                record.update(status="FAIL", reason=f"cannot read: {exc}")
                return record
            if missing:
                record.update(status="SKIP", reason="missing harness: " + ", ".join(missing))
                return record
            test_file = tmp_path / f"case-{index}.js"
            test_file.write_text(body, encoding="utf-8")
            try:
                proc = subprocess.run(
                    [str(binary), "run", str(test_file)],
                    capture_output=True,
                    text=True,
                    timeout=timeout,
                    errors="replace",
                )
            except subprocess.TimeoutExpired:
                record.update(status="FAIL", reason=f"timeout after {timeout}s")
                return record
            except OSError as exc:
                record.update(status="FAIL", reason=f"cannot run binary: {exc}")
                return record

            record["variants"] += 1
            output = proc.stdout + proc.stderr
            negative = meta["negative"]
            if proc.returncode < 0:
                record.update(status="CRASH", reason=f"signal {-proc.returncode}")
                return record
            if negative:
                phase = negative.get("phase")
                if phase == "parse":
                    if proc.returncode == 0:
                        record.update(status="FAIL", reason="expected parse error, got success")
                        return record
                elif phase == "runtime":
                    if "__TEST262_NEGATIVE_OK__" not in output:
                        detail = "wrong error" if "__TEST262_NEGATIVE_WRONG__" in output else "no matching throw"
                        record.update(status="FAIL", reason=detail)
                        return record
                else:
                    record.update(status="SKIP", reason=f"negative phase {phase!r} not supported")
                    return record
            elif proc.returncode != 0:
                reason = output.strip().splitlines()[0] if output.strip() else f"exit {proc.returncode}"
                record.update(status="FAIL", reason=reason)
                return record
            elif "async" in flags:
                if any(marker in output for marker in ASYNC_DONE_FAIL):
                    record.update(status="FAIL", reason="async $DONE reported failure")
                    return record
                if not any(marker in output for marker in ASYNC_DONE_OK):
                    record.update(status="FAIL", reason="async $DONE not called")
                    return record

    return record


def print_summary(records: list[dict], stream=sys.stdout) -> None:
    counts = {"PASS": 0, "FAIL": 0, "SKIP": 0, "CRASH": 0}
    for record in records:
        counts[record["status"]] = counts.get(record["status"], 0) + 1
        if record["status"] != "PASS":
            reason = f' ({record["reason"]})' if record["reason"] else ""
            print(f'{record["status"]:5} {record["test"]}{reason}', file=stream)
    print(
        f'PASS={counts.get("PASS", 0)} FAIL={counts.get("FAIL", 0)} '
        f'SKIP={counts.get("SKIP", 0)} CRASH={counts.get("CRASH", 0)}',
        file=stream,
    )


def write_smoke_tree(root: Path) -> None:
    harness = root / "harness"
    tests = root / "test"
    harness.mkdir(parents=True, exist_ok=True)
    tests.mkdir(parents=True, exist_ok=True)
    (harness / "assert.js").write_text(
        "function assert(value) { if (!value) throw new Error(\"assertion failed\"); }\n",
        encoding="utf-8",
    )
    (harness / "sta.js").write_text("var $DONOTEVALUATE = function () { throw new Error(\"$DONOTEVALUATE\"); };\n", encoding="utf-8")
    (tests / "pass.js").write_text(
        "/*---\ndescription: smoke pass\nflags: [noStrict]\nincludes: [assert.js]\n---*/\nassert(1 + 1 === 2);\n",
        encoding="utf-8",
    )
    (tests / "negative.js").write_text(
        "/*---\nnegative:\n  phase: runtime\n  type: TypeError\n---*/\nthrow new TypeError(\"boom\");\n",
        encoding="utf-8",
    )
    (tests / "strict.js").write_text(
        "/*---\nflags: [onlyStrict]\nincludes: [assert.js]\n---*/\nassert(true);\n",
        encoding="utf-8",
    )
    (tests / "negative-parse.js").write_text(
        "/*---\nnegative:\n  phase: parse\n  type: SyntaxError\n---*/\nfunction (\n",
        encoding="utf-8",
    )


def print_feature_summary(records: list[dict], stream=sys.stdout) -> None:
    """Aggregate PASS/FAIL/SKIP/CRASH per Test262 feature tag."""
    by_feature: dict[str, dict[str, int]] = {}
    for record in records:
        for feature in record.get("features", []):
            counts = by_feature.setdefault(feature, {"PASS": 0, "FAIL": 0, "SKIP": 0, "CRASH": 0})
            counts[record["status"]] = counts.get(record["status"], 0) + 1
    if not by_feature:
        return
    print("feature summary:", file=stream)
    for feature in sorted(by_feature):
        counts = by_feature[feature]
        print(
            f'  {feature}: PASS={counts.get("PASS", 0)} FAIL={counts.get("FAIL", 0)} '
            f'SKIP={counts.get("SKIP", 0)} CRASH={counts.get("CRASH", 0)}',
            file=stream,
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run Test262 against Lou")
    parser.add_argument(
        "--test262-dir",
        type=Path,
        default=None,
        help="Test262 checkout (default: $TEST262_DIR or tests/test262)",
    )
    parser.add_argument("--suite", help="subdirectory under test/ (e.g. language/expressions)")
    parser.add_argument("--limit", type=int, default=0, help="max number of files")
    parser.add_argument("--filter", help="only paths containing this substring")
    parser.add_argument(
        "--feature",
        action="append",
        default=[],
        help="only run tests carrying this feature tag (repeatable)",
    )
    parser.add_argument(
        "--group-by-feature",
        action="store_true",
        help="print PASS/FAIL/SKIP/CRASH counts per feature tag",
    )
    parser.add_argument("--binary", type=Path, default=DEFAULT_BINARY)
    parser.add_argument("--timeout", type=float, default=DEFAULT_TIMEOUT)
    parser.add_argument("--json", type=Path, help="write machine-readable results")
    parser.add_argument("--allow-failures", action="store_true", help="exit 0 even with failures")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args(argv)

    if args.self_test:
        with tempfile.TemporaryDirectory(prefix="lou-t262-smoke-") as tmp:
            root = Path(tmp)
            write_smoke_tree(root)
            binary = args.binary if args.binary.is_absolute() else ROOT / args.binary
            records = [run_one(binary, root, path, args.timeout) for path in discover(root, None)]
            print_summary(records)
            failures = [r for r in records if r["status"] in ("FAIL", "CRASH")]
            return 1 if failures else 0

    test262_dir = args.test262_dir
    if test262_dir is None:
        env_dir = os.environ.get("TEST262_DIR")
        test262_dir = Path(env_dir) if env_dir else ROOT / "tests" / "test262"
    root = test262_dir if test262_dir.is_absolute() else ROOT / test262_dir
    binary = args.binary if args.binary.is_absolute() else ROOT / args.binary
    if not root.is_dir():
        raise SystemExit(f"Test262 checkout not found: {root}")
    if not binary.is_file():
        raise SystemExit(f"Lou binary not found: {binary} (run `zig build`)")

    paths = discover(root, args.suite)
    if args.filter:
        paths = [p for p in paths if args.filter in str(p)]
    if args.feature:
        wanted = set(args.feature)
        paths = [
            p for p in paths
            if wanted.issubset(set(parse_frontmatter(p.read_text(encoding="utf-8", errors="replace"))["features"]))
        ]
    if args.limit > 0:
        paths = paths[: args.limit]
    if not paths:
        raise SystemExit("no test files found")

    records = []
    for index, path in enumerate(paths, 1):
        record = run_one(binary, root, path, args.timeout)
        records.append(record)
        if record["status"] != "PASS":
            print(f'[{index}/{len(paths)}] {record["status"]} {record["test"]}', file=sys.stderr)

    if args.json:
        args.json.write_text(json.dumps(records, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"report: {args.json}")

    print_summary(records)
    if args.group_by_feature:
        print_feature_summary(records)
    failures = sum(1 for record in records if record["status"] in ("FAIL", "CRASH"))
    return 0 if args.allow_failures or failures == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())