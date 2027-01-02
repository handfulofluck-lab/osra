# Maya’s day on the OSRA website

The illustrations in `site/art/run/` are rendered with Blender. Each scene
produces a single transparent PNG. The packer turns the PNGs into WebP files.

| File | What it does |
|---|---|
| `kit.py` | Shared shapes, houses, trees, phones, lighting and camera |
| `kid.py` | Characters, poses, clothing and furniture |
| `day.py` | Nine scenes from wake-up to the closing picture |
| `scenes.py` | Two opening pictures and seven smaller guide and plan illustrations |
| `pack.py` | Softens floor shadows and writes the WebP files |

Work in this folder, with Python 3.13 and `pip install bpy numpy pillow` in a virtual environment. `mkdir out tex` first. `tex/` holds the app screens as PNG, made from the WebP files in `site/art/` with the same names. The final pictures use scale 0.8 (`d`) or 1 (`m`) and 48 samples. `out/` and `tex/` stay out of the repository.

## Maya scenes for #2659

Run `python check_recipes.py` before rendering. This checks the drawing calls,
including the screen language and clock hands, with the standard library alone.
It cannot check lighting, materials or overlaps. Review the rendered pictures
with the page copy in both directions.

- Use `day.py` for wake, school, link, chat, ai, sos, ask, sleep and close.
  Run each with both layouts (`d` and `m`) and languages (`en` and `ar`). For example, `python day.py ask d en .5 16`
  creates a draft. Keep the two renders separate so the clock still reads
  19:20 in Arabic and the mark always opens at the upper right.
- Use `scenes.py` with m for duo, rules, plan1, plan2, first, switches and pair.
  The two plan pictures show three and ten children and use the same
  English image in both languages. Screen textures come from
  the corresponding language in `tex/`. Check all screen text at full resolution.
- The Guide and How it works openers use `scenes.py setup` and `scenes.py two`.
  Render both layouts and both languages as for the day scenes. Use the
  matching parent-code texture for setup. Check that the code is visible,
  that the two handsets touch the arch in two, and that desktop text has
  clear space on the left in English and the right in Arabic.

Run `python pack.py <existing-preview-directory>` to inspect the packed files
before replacing any pictures. Without a destination the script writes into
`site/art/run/`. The packer mirrors the English versions of `link`, `chat` and
`sos` for Arabic. For other day scenes and both openers, check that the
Arabic PNG exists first. If it is missing the packer reuses the English image.
