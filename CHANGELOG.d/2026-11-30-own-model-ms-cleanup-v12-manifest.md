### AI Engine & QA (Offline Draft — Do Not Merge Before 14:00 Test)

- Add offline Malay (`ms`) noisy-row clean-up audit and next-retrain (`v12`) ~20,000 checked-row manifest (`docs/QA/own-model-ms-cleanup-v12-manifest.md`, `services/ai-engine/manifests/v12-retrain-manifest.json`), plus reusable pre-judge/post-judge QC and governance validator (`services/ai-engine/retrain_qc.py`, `services/ai-engine/tests/test_retrain_qc.py`) under #1206. Zero changes to live `v9`/`v9b` models, serving configs, routing, or cut-offs.
