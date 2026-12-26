### AI engine — paired evaluation of redacted message previews, prepared and not run (#1981, ADR-0076)
- 22 made-up messages in English and Arabic, each as written and as the phone would shorten it, with a run sheet and an offline runner that uses OSRA's own checkpoints only.
- A text the model could not judge is reported as inconclusive, never as a pass. No result is included, and no model, alarm level or setting changes.
