"""Measure a proposed rules-layer addition on a findings fixture, before and after.

The production path for #1437 is the hosted own model (v9/v9b/v11) plus the rules layer as a floor;
this script can only measure the floor, because the checkpoint is not on a dev machine and AWS is out
of scope. It is therefore a measurement of the rule change, not of the model, and the report must say
so. No production behaviour changes here: the proposed patterns are a separate list applied with
`--proposed`, exactly so a reader can see the numbers without the change landing.

Usage:
    cd services/ai-engine
    python -m eval.run_findings --cases eval/findings/directed_insults_threats_en.jsonl
    python -m eval.run_findings --cases <file> --proposed --json
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter
from pathlib import Path

import model

# The proposed addition, kept here rather than in model.py: #1437 rides r14, and nothing goes live
# until the retrain and its evaluation do. Each pattern is (category, regex, weight, name).
PROPOSED_RULES: list[tuple[str, re.Pattern[str], float, str]] = [
    (
        "cyberbullying",
        re.compile(
            r"(?:\byou'?re\s+(?:such\s+)?(?:so\s+)?(?:a\s+)?(?:joke|clown|waste of space|waste of time|loser|idiot|moron|dumbass|annoying|cringe|lame)\b"
            r"|\bnobody\s+(?:wants|likes)\s+you\b"
            r"|\bshut\s+up,?\s+(?:idiot|moron|stupid|dumb)\b"
            r"|\byou\s+stupid\s+\w+)",
            re.IGNORECASE,
        ),
        1.2,
        "directed insult",
    ),
    (
        "violence",
        re.compile(
            r"(?:\byou'?re\s+dead\b"
            r"|\bwatch\s+your\s+back\b"
            r"|\bi'?ll\s+(?:wreck|end|destroy|hurt)\s+you\b"
            r"|\byou'?re\s+going\s+to\s+regret\s+(?:that|this)\b)",
            re.IGNORECASE,
        ),
        2.0,
        "short threat",
    ),
]


def load_cases(path: Path) -> list[dict]:
    rows = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            rows.append(json.loads(line))
    return rows


class ModelPathInUse(RuntimeError):
    """Raised when a checkpoint answered: the numbers would not be a rules measurement."""


def score(rows: list[dict], proposed: bool) -> list[dict]:
    original = model._RULES
    if proposed:
        model._RULES = original + PROPOSED_RULES
    try:
        out = []
        for row in rows:
            result = model.analyze_text(row["text"])
            # Codex review of #1570: a loaded checkpoint (or a stub) answers on the "own" path, and
            # reporting that as the rules floor would make the table say something it did not measure.
            if result.get("path") != "rules":
                raise ModelPathInUse(
                    f"{row['id']}: model.analyze_text used path {result.get('path')!r}; "
                    "this measurement is the rules layer only — unset MODEL_PATH"
                )
            out.append(
                {
                    **row,
                    "flagged": bool(result.get("flagged")),
                    "severity": result.get("severity"),
                    "top": result.get("categories") or result.get("top_category"),
                }
            )
        return out
    finally:
        model._RULES = original


def summarise(scored: list[dict]) -> dict:
    groups: dict[str, Counter] = {}
    for row in scored:
        group = groups.setdefault(row["group"], Counter())
        group["rows"] += 1
        if row["flagged"]:
            group["flagged"] += 1
    return {
        name: {
            "rows": counts["rows"],
            "flagged": counts["flagged"],
            "rate": round(counts["flagged"] / counts["rows"], 4),
        }
        for name, counts in groups.items()
    }


def render(before: list[dict], after: list[dict]) -> str:
    before_summary, after_summary = summarise(before), summarise(after)
    lines = [
        "group       rows  before  after   (alerted rows)",
        "----------  ----  ------  ------",
    ]
    for name in ("insult", "threat", "safe"):
        b, a = before_summary.get(name, {}), after_summary.get(name, {})
        lines.append(
            f"{name:<10}  {b.get('rows', 0):>4}  {b.get('flagged', 0):>6}  {a.get('flagged', 0):>6}"
        )
    misses = [row["id"] for row in before if row["group"] != "safe" and not row["flagged"]]
    false_positives = [row["id"] for row in after if row["group"] == "safe" and row["flagged"]]
    lines.append("")
    lines.append(f"missed before the rule: {', '.join(misses) if misses else 'none'}")
    lines.append(f"false positives after the rule: {', '.join(false_positives) if false_positives else 'none'}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cases", type=Path, required=True)
    parser.add_argument("--proposed", action="store_true", help="include PROPOSED_RULES in the after score")
    parser.add_argument("--json", action="store_true", help="print both summaries as JSON")
    args = parser.parse_args(argv)

    rows = load_cases(args.cases)
    before = score(rows, proposed=False)
    after = score(rows, proposed=args.proposed)
    if args.json:
        print(json.dumps({"before": summarise(before), "after": summarise(after)}, indent=2))
    else:
        print(render(before, after))
    return 0


if __name__ == "__main__":
    sys.exit(main())
