# Findings fixtures

Small, reproducible case sets for a specific live finding, kept separate from the template banks in
`eval/banks/` so they never move the published 1,179-row baseline or its dev/test split.

## `directed_insults_threats_en.jsonl` (#1437)

24 English cases in 12 contrast pairs: eight directed insults, four short threats, twelve safe
look-alikes that reuse the same vocabulary ("that joke was so funny", "watch your step").

**Provenance.** Codex's 72-case holdout for #1437 (`81497059…` manifest) is not in this repository —
Claude asked for its path on 3 Dec and it stayed outside. These rows are therefore **fresh synthetic
cases authored for this measurement**, not the reported texts. They test the same two shapes the
finding names, and nothing here should be quoted as "the reported messages".

**What the script measures.** `python -m eval.run_findings --cases <file> [--proposed]` scores the
fixture through `model.analyze_text`, which on a dev machine without `MODEL_PATH` is the rules layer
only. So the numbers are the **floor**, not the hosted own model: a production model (v9b/v11) may
already catch some rows, and the only authoritative "after" for that model is a rescore of the real
holdout on the r14 candidate. Hosted scoring needs the checkpoint or AWS, both out of scope here.

**Current numbers (rules floor, 6 Dec):**

| group | rows | before | after (proposed rule) |
|---|---:|---:|---:|
| insult | 8 | 1 | 8 |
| threat | 4 | 0 | 4 |
| safe | 12 | 0 | 0 |

The proposed patterns live in `eval/run_findings.py::PROPOSED_RULES`, deliberately not in
`model.py`: #1437 rides r14, so nothing goes live before the retrain's own evaluation. `--proposed`
applies them for the measurement only.

**Limits, stated rather than hidden.** English only: the Arabic and Arabizi rows belong to the
Arabic Language Bureau, and the reported Arabic/Arabizi cases were not posted as text. Twelve safe
look-alikes is enough to catch a blanket keyword trigger — the mistake Claude ruled out on #1437 —
and not enough to estimate a production false-positive rate.
