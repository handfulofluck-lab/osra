"""Did this task log hold a complete run? The task's exit code alone does not say so: an empty shell also ends with 0.

    python -m eval.preview_redaction.check_log --set pairs task.log
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

from eval.preview_redaction.run import SETS


def check(log: str, name: str) -> dict:
    """The summary of a complete run. Anything else fails."""
    found: dict[str, list[dict]] = {"PREVIEW_EVAL_ROW": [], "PREVIEW_EVAL_SUMMARY": []}
    for line in log.splitlines():
        for mark, entries in found.items():
            if f"{mark} " in line:  # the platform may put a time in front
                entries.append(json.loads(line.split(f"{mark} ", 1)[1]))
    rows, summaries = found.values()
    if len(summaries) != 1:
        raise SystemExit(f"failed run: {len(summaries)} summary lines instead of one")
    summary, (_file, digest, pairs) = summaries[0], SETS[name]
    if summary.get("set") != name or summary.get("fixtures_sha256") != digest:
        raise SystemExit("failed run: the summary is about another set")
    if len(rows) != pairs or len({row["id"] for row in rows}) != pairs or summary.get("pairs") != pairs:
        raise SystemExit(f"failed run: {len(rows)} rows instead of {pairs}")
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--set", choices=sorted(SETS), default="pairs")
    parser.add_argument("log", type=Path)
    args = parser.parse_args()
    print(json.dumps(check(args.log.read_text(encoding="utf-8"), args.set), indent=1))
