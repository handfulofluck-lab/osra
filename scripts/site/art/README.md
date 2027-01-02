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

## Maya scenes for #2659

Run `python check_recipes.py` before rendering. This checks the drawing calls,
including the screen language and clock hands, with the standard library alone.
It cannot check lighting, materials or overlaps. Review the rendered pictures
with the page copy in both directions.

- Use `day.py` for wake, school, link, chat, ai, sos, ask, sleep and close.
  Run each with d and m, then en and ar. For example, `python day.py ask d en .5 16`
  creates a draft. Keep the two renders separate so the clock still reads
  19:20 in Arabic and the mark always opens at the upper right.
- Use `scenes.py` with m for duo, rules, plan1, plan2, first, switches and pair.
  The plan pictures have three and ten children. Screen textures come from
  the corresponding language in tex/. Check all screen text at full resolution.
- These recipes write single transparent PNGs. The old layered animation
  packer cannot build their home page metadata.
- The Guide and How it works openers use `scenes.py setup` and `scenes.py two`.
  Render both layouts and both languages as for the day scenes. Use the
  matching parent-code texture for setup. Check that the code is visible,
  that the two handsets touch the arch in two, and that desktop text has
  clear space on the left in English and the right in Arabic.
