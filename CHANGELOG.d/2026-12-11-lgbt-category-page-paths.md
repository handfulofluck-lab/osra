### Web filter — an optional LGBT category, and pages inside a site (like a subreddit) can be blocked (#1657)
- On the Flip4 (11 Dec), Reddit in Chrome opened an LGBT subreddit and the parent got no alert: the DNS filter only
  sees `reddit.com`, and no category covered the page.
- New optional **LGBT** category in the web filter (Parent app, all 7 languages). It is off by default and is not
  part of "Recommended protection"; a parent turns it on per child.
- The blocklist pack (version 2) can now list pages by `host/path` (`reddit.com/r/lgbt`). The Android agent checks
  the page in the browser's address bar (Chrome, Samsung Internet and the other listed browsers), leaves a blocked
  page with Back (Home if Back does not leave it), shows "This page is blocked by your parent." and sends the
  parent the usual "Blocked site opened" alert. The page path never leaves the phone.
