### AI engine and API — accept a model with gambling as its eighth class, next to today's seven (#1637)
- A serving config can name the checkpoints that have eight classes (`labels_by_tag`). All others stay on seven, so
  old and new models can serve different languages at the same time. Both merged configs and their digests are unchanged.
- Each language needs its own gambling cut-off for an eight-class model. A missing one, an extra one, or a checkpoint
  whose classes differ from the config is refused, as before.
- Gambling alone gives a warning, never a critical alert, the same as the search rule.
- Nothing changes for families yet: no trained model has the eighth class. Release order: API first, then the engine.
