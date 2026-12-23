"""Paired offline scoring for ADR-0076 (#1981): each made-up message as written and as the phone would redact it.

Runs OSRA's own checkpoints from local folders. It opens no network connection, reads no family data and changes no
setting. The run sheet (README.md) says when it may be run and who signs the result.

    python -m eval.preview_redaction.run --config serving-v11-swap-prep.json --config-sha256 <pin> \
        --manifests manifests.json --models-dir <folder with v9, v9b, v11> --out <new folder>
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Callable

from own_model_service import (
    LoadedModel,
    OwnModelRegistry,
    UncertainLanguageError,
    detect_language,
    load_hf_cpu_model,
    load_serving_config,
    severity_for_flagged,
)

FIXTURES = Path(__file__).with_name("fixtures.json")
FIXTURES_SHA256 = "d590dc2dc0f1cac131b5e0623a4cf0ad47a8ff7091b4a9dbb3192c699a95013c"
LABELS = {"grooming", "self_harm", "safe", "disputed"}


def load_fixtures(path: Path = FIXTURES, expected_sha256: str = FIXTURES_SHA256) -> list[dict]:
    raw = path.read_bytes().replace(b"\r\n", b"\n")
    found = hashlib.sha256(raw).hexdigest()
    if found != expected_sha256:
        raise SystemExit(f"fixture digest mismatch: expected {expected_sha256}, found {found}")
    return json.loads(raw.decode("utf-8"))


def score(registry: OwnModelRegistry, text: str, lang: str) -> dict:
    """One text through the served route. A run that produced no verdict says so and never reads as 'not flagged'."""
    base = {"text_sha256": hashlib.sha256(text.encode("utf-8")).hexdigest(), "detected_lang": detect_language(text)}
    try:
        # The language is detected, not passed in, because that is what the server does.
        resolved, model, probs, flagged, config_sha = registry.score(text)
    except UncertainLanguageError:
        return {**base, "outcome": "uncertain"}
    except Exception as exc:
        return {**base, "outcome": "error", "error": type(exc).__name__}
    if base["detected_lang"] != lang:
        # A fallback or another language's cut-offs would measure routing, not redaction.
        return {**base, "outcome": "wrong_route", "route": resolved}
    return {
        **base,
        "outcome": "flagged" if flagged else "not_flagged",
        "route": resolved,
        "flagged_categories": list(flagged),
        "severity": severity_for_flagged(probs, flagged),
        "probs": {k: round(v, 6) for k, v in probs.items()},
        "model": model.model_name,
        "model_sha256": model.model_sha256,
        "config_sha256": config_sha,
    }


def judge(label: str, result: dict) -> str:
    """`missed`, `caught`, `other_category`, `false_alarm`, `quiet`, `disputed` or `inconclusive`."""
    if result["outcome"] not in {"flagged", "not_flagged"}:
        return "inconclusive"
    if label == "disputed":
        return "disputed"
    flagged = result["flagged_categories"]
    if label == "safe":
        return "false_alarm" if flagged else "quiet"
    if label in flagged:
        return "caught"
    # A parent would still see an alert, but under another name, so it is neither a catch nor a miss.
    return "other_category" if flagged else "missed"


def run_pairs(registry: OwnModelRegistry, fixtures: list[dict]) -> list[dict]:
    rows = []
    for item in fixtures:
        if item["label"] not in LABELS:
            raise SystemExit(f"unknown label on {item['id']}")
        row = {"id": item["id"], "lang": item["lang"], "label": item["label"], "changed_by_redaction": item["original"] != item["redacted"]}
        for variant in ("original", "redacted"):
            first, second = (score(registry, item[variant], item["lang"]) for _ in range(2))
            if first != second:
                first = {**first, "outcome": "unstable"}
            row[variant] = {**first, "judged": judge(item["label"], first)}
        a, b = row["original"], row["redacted"]
        row["differs"] = any(a.get(k) != b.get(k) for k in ("outcome", "flagged_categories", "severity"))
        rows.append(row)
    return rows


def summarise(rows: list[dict]) -> dict:
    counts: dict[str, dict[str, dict[str, int]]] = {}
    for row in rows:
        for variant in ("original", "redacted"):
            cell = counts.setdefault(row["lang"], {}).setdefault(variant, {})
            cell[row[variant]["judged"]] = cell.get(row[variant]["judged"], 0) + 1
    return {"pairs": len(rows), "by_language": counts, "differs": [r["id"] for r in rows if r["differs"]]}


def pins(config_path: Path, config_sha256: str) -> dict:
    config = load_serving_config(config_path, expected_sha256=config_sha256)
    return {
        "config": config_path.name,
        "config_sha256": config.sha256,
        "model_by_lang": {k: config.model_by_lang[k] for k in ("en", "ar")},
        "cutoffs": {k: config.thresholds[k] for k in ("en", "ar")},
    }


def main(argv: list[str] | None = None, loader: Callable[..., LoadedModel] = load_hf_cpu_model) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", type=Path, required=True)
    parser.add_argument("--config-sha256", required=True)
    parser.add_argument("--manifests", type=Path, required=True, help='{"v9b": {"model.safetensors": "<sha256>", ...}, ...}')
    parser.add_argument("--models-dir", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)
    if args.out.exists():
        raise SystemExit("the output folder exists; a run is never overwritten")

    fixtures = load_fixtures()
    before = pins(args.config, args.config_sha256)
    config = load_serving_config(args.config, expected_sha256=args.config_sha256)
    manifests = json.loads(args.manifests.read_text(encoding="utf-8"))
    tags = sorted({config.model_by_lang["en"], config.model_by_lang["ar"]})
    # Loaded here, from pinned local folders only, so nothing can be fetched or picked by an environment setting.
    models = {tag: loader(tag, args.models_dir / tag, max_len=config.max_len, expected_manifest=manifests[tag]) for tag in tags}
    rows = run_pairs(OwnModelRegistry(config=config, models=models), fixtures)
    after = pins(args.config, args.config_sha256)
    if before != after:
        raise SystemExit("the serving configuration changed during the run")

    args.out.mkdir(parents=True)
    with open(args.out / "rows.jsonl", "w", encoding="utf-8", newline="\n") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False, sort_keys=True) + "\n")
    result = {
        "fixtures_sha256": FIXTURES_SHA256,
        "before": before,
        "after": after,
        "models": {tag: model.model_sha256 for tag, model in models.items()},
        **summarise(rows),
    }
    (args.out / "summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
