# Android agreement progress at 200% text

These three raw PNGs show the Arabic agreement screen built from `bcdfda63b5354feee0107780d442ec15ed9e4d23` for OSRA pull request #1340.

The capture used the production agreement composable and resources in an isolated API 35 Full Debug fixture. The fixture supplied synthetic rules and the calls and texts granted state. It had no network or pairing. The 320×568 dp viewport was rendered at 320 dpi and 200% text, producing 640×1136 px PNGs.

Both initial views show the complete green progress message, including «الآن.», above the done line and Finish. The scrolled dark frame shows the explanatory text and the start of the family rules card while those three footer elements stay in place. This is rendering evidence for the agreement screen. The Redmi permission warning and hardware testing are separate.

## Image SHA-256

```text
403bcd8d186ec0e6df3134dfa672a8e3f982ff7a4724af57fa0a41d45bb3b832  ./320-ar-dark-scrolled.png
78f788add5d090d0f9a046abea2b9e1b52af322c618840f9eacccf74a94fe955  ./320-ar-dark.png
c5eaa5f28543ca761fe9d6d3403524fcb568092dcfffe4900f893d44ca655d8d  ./320-ar-light.png
```
