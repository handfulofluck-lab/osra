# Install drawings for osratech.com/android (ADR-0039 D6)

`scenes.html` draws the one part of the phone's screen that matters in each of the five install steps, in English and
Arabic. `render.mjs` turns them into `site/android/img/<scene>-<lang>.webp`:

```bash
NODE_PATH=$(npm root -g) node scripts/site/full-install-art/render.mjs "$PWD"
```

They are illustrations, not screenshots: Android's own words differ by version and maker, so the page's text names the
buttons too. Change `scenes.html` (both languages) and render again; never edit the pictures by hand.

`site/android/img/qr-<lang>.svg` holds the address of the page in that language (`https://osratech.com/android/` and
`https://osratech.com/ar/android/`), error level M, dark on white in both themes so that every camera reads it.
