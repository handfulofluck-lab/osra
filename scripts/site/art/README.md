# The website's town

The pictures in `site/art/run/` are rendered with Blender from these four files. No picture is drawn by hand or taken from anywhere else.

| File | What it does |
|---|---|
| `kit.py` | The parts: track, houses, trees, ring, phones, light, camera |
| `kid.py` | Maya, her family and her room: `kid()` with a pose, a face, hair and clothes, `bed()`, `quilt()`, `lamp()` |
| `day.py <scene> <d or m> <en or ar> <scale> <samples>` | **Version 2: the child's day, without the ball.** `wake` and `chat` are the models |
| `scenes.py <name> <d or m> <en or ar> <scale> <samples>` | One scene, composed for a computer (`d`) or a phone (`m`), without the ball; the ball as its own picture; and its way in per cent |
| `marble.py` | The single ball used in lists |
| `pack.py` | WebP files for the site and `scripts/site/marketing/scenes.json` |

Run them in this folder, with Python 3.13 and `pip install bpy numpy pillow` in a virtual environment. `mkdir out tex` first. `tex/` holds the app screens as PNG, made from the WebP files in `site/art/` with the same names. The final pictures use scale 0.8 (`d`) or 1 (`m`) and 48 samples. `out/` and `tex/` stay out of the repository.
