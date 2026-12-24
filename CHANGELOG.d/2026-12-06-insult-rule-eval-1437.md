### AI — directed insults and short threats: a measured rule proposal (#1437)
- Adds a 24-case English findings fixture (8 directed insults, 4 short threats, 12 safe look-alikes) and `python -m eval.run_findings` to score it before and after a proposed rules-layer addition.
- Rules floor on the fixture: insults 1/8 → 8/8, threats 0/4 → 4/4, safe look-alikes 0/12 → 0/12. The patterns live in `eval/run_findings.py::PROPOSED_RULES`, not in `model.py`, because #1437 rides r14 and nothing goes live before that retrain's evaluation.
- Measures the rules floor only: the hosted model and the real holdout need the checkpoint or AWS, so the authoritative model "after" is a rescore on the r14 candidate, not this table.
