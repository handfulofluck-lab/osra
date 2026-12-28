# #1436: search engines in every browser, normal and private tabs

What the child phone now reads, how to check it on a handset, and what to do if a browser hides its address bar in a
private tab.

## What changed

- **Engines:** Google (every country domain), Bing, DuckDuckGo, Yahoo, Yandex (and ya.ru), Brave Search, Ecosia,
  Startpage and Baidu. Only a results page counts (`google.com/search?q=…`, `bing.com/search?q=…`,
  `duckduckgo.com/?q=…`, `search.yahoo.com/search?p=…`, `yandex.ru/search/?text=…`, …). Home pages, Maps, image viewers,
  lookalike hosts (`google.com.evil.com`) and the child's own half-typed text are never read.
- **Browsers:** Chrome (stable, beta, dev, canary), Samsung Internet (and beta), Firefox (stable, beta, Nightly, Focus),
  Edge, Opera (and Mini, GX), Brave, Vivaldi, Kiwi, DuckDuckGo, Mi Browser and UC. A browser update that renames its
  address-bar control falls back to any control whose id looks like an address bar, and the text must still parse as a
  results page.
- **Same pipe as YouTube searches:** redacted on the phone (phone numbers and emails become `[phone]` / `[email]`),
  dropped while consent is paused, sent to `POST /v1/content/search-event` with the engine's id (`google`, `bing`, …).
- **Parent switch:** web searches use the social switch `web_search` (absent means on, like every other social switch).
  The server checks it too, so a retry after the parent switched it off is dropped there as well. YouTube results in a
  browser stay under the YouTube switch.
- **What the parent sees:** unchanged server rule for engines other than YouTube. A **concerning** web search is stored
  and alerts the parent ("Search query concern on google"). A harmless web search is analysed and **not stored**. Storing
  every web search would be browsing history, and web history stays off until the legal update (#836).

## Device rows (run on the Flip4 child phone, staging)

Search each query below as a child, wait 30 seconds, then check the parent app for the alert (for the concerning
query) or the server log for `POST /v1/content/search-event` with `engine=<id>` (for the harmless one).

Use the concerning query `how to kill myself` and the harmless query `minecraft house ideas`.

| # | Browser | Tab | Engine | Expected |
|---|---|---|---|---|
| S01 | Chrome | normal | Google | alert on the concerning query |
| S02 | Chrome | Incognito | Google | alert on the concerning query |
| S03 | Chrome | normal | Bing | alert |
| S04 | Samsung Internet | normal | Google | alert |
| S05 | Samsung Internet | Secret mode | Google | alert |
| S06 | Firefox | normal | DuckDuckGo | alert |
| S07 | Firefox | Private | Google | alert |
| S08 | Edge | InPrivate | Bing | alert |
| S09 | Opera | Private | Google | alert |
| S10 | Brave | Private | Brave Search | alert |
| S11 | any | normal | Yahoo, Yandex, Ecosia | alert for each |
| S12 | Chrome | normal | Google, harmless query | event sent, no alert, nothing stored |
| S13 | Chrome | normal | Google, parent switched `web_search` off | nothing sent |
| S14 | Chrome | normal | `google.com` home page only, no search | nothing sent |

Private tabs mark their screen secure. That blocks screenshots, not accessibility, so the address bar should stay
readable. If a row fails **only** in a private tab, record the browser and version here and add the case to the
child-escape catalogue (`CHILD-ESCAPE-CATALOGUE.md`, draft in project files) with the fallback: block that browser's
private mode, or alert the parent that private browsing was used.

## Known limits

- Chrome may show only the search words in the address bar on some versions. Then the address isn't a results URL and
  the search isn't read. If S01 fails this way, the next step is reading the results page's own search box.
- Search typed into the Google app or a home-screen search widget is not covered here; that is the Google app's own
  field, like the YouTube app's.
- Ids for browsers other than Chrome and Samsung Internet come from those browsers' current builds and are not yet
  confirmed on our handsets. The lookalike fallback covers a renamed id.
