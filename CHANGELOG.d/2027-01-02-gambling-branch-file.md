### AI engine — a gambling score from a small file beside a seven-class model (#1637)
- The loader can use `gambling-branch.safetensors`, a small pinned file that adds the gambling score to a model with seven classes. The seven scores stay exactly the same, and without the file nothing changes.
- A file that nobody pinned, that belongs to another model or that holds a number that isn't finite is refused.
- Nothing is switched on: no model, alarm level or serving config changes.
