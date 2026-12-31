# OSRA video kit

The code that drew the OSRA launch film (English and Arabic). Every frame is an HTML page at time `t`, filmed with headless Chromium and encoded with ffmpeg. No editor, no stock footage.

## Set up
1. `pip install playwright pillow numpy scipy && playwright install chromium`. You also need `ffmpeg`.
2. Copy `site/fonts/*.woff2` from the osra repo into `fonts/` in this folder.

## Use
| Command | What it does |
|---|---|
| `python3 still.py en out/check.png 5 12 20` | Contact sheet of the frames at those seconds. Look at these before any render. |
| `python3 cues.py` | Reads the sound cue times out of the film |
| `python3 sfx.py en` | Makes the sound effects track (no music) |
| `python3 render.py en 0 1050 out/en1.mp4` | Renders frames 0 to 1049 at 30 fps. Run two or three parts side by side. |

Join the parts, add `out/sfx_en.wav`, and encode at about CRF 22.5: 80 seconds came to about 30 MB, which still previews in chat.

## Where things are
- `film.js`: helpers first (`set`, `cap`, `chip`, `note`, `phone`, `bg`), then one block per scene, then the background and `seek(t)`.
- `strings.js`: all words, `en` and `ar`. Arabic mirrors the stage through `M`.
- `icons.js`: Lucide icons (ISC licence). `icons.py` rebuilds it from the `lucide-static` npm package.
- `sfx.py`: each effect is a few lines of numpy.
