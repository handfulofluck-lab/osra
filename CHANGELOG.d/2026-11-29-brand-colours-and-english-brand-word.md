### All apps — brand colours on every screen, and no Arabic «أسرة» on English screens (Karim's screens review, epic #1305 F3/F4)
- Parent app (Android and iPhone): the theme moves from indigo on white to the brand in the approved UX final
  (OSRA-UX-Final-Decisions p. ii): primary #096A62, ink #153B36, soft surface #F4F8F6 with white cards. The P-14
  level pills use the brand tints: Urgent #FBE9ED, Check soon #FFF0D2. Dark mode uses the same teal family.
  Colours only; no behaviour changes. New tests pin the brand values and check 4.5:1 contrast for text on page,
  card, primary and both level tints.
- Child Android: `docs/design/tokens.json` takes the exact brand values (page, ink, muted, primary, ok, the
  needs-attention box; dark primary teal instead of blue), regenerated into `OsraTokens.kt`. The website reads the
  same tokens, so `site/style.css` and every page's light `theme-color` follow (check-site-design stays green).
- iPhone child: the app tint and the shield button use brand teal instead of system blue (`BrandColors`).
- English text says OSRA only: the parent sign-in tagline and seven child Android strings (setup, checklist,
  paired, PIN gate, both pause screens, the title suffix) drop `· أسرة`; the setup brand line is OSRA in English
  and keeps «OSRA · أسرة» in Arabic. Tests in both apps refuse Arabic letters in English strings.
