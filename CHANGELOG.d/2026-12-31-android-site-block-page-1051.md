### Changed

- **Android child: a blocked website's page that is already in front is covered by the OSRA block page** (#1051,
  way A). When the browser in front shows a page of a site the parent blocked — the video itself may come from a
  shared server the DNS filter leaves open — the block page comes to the front, with the address the app already
  reads; nothing else is cut. An allowed site stays open, and the block page never comes over SOS, a Ring or a Lock.
- **Leaving the page:** the child sees the existing "Exit to Home screen" button, and Back does what Home does — it
  goes to the launcher, never back to the blocked page. No new words (existing localized strings only).
- **The page lifts by itself** when protection is paused or ended, and also when the parent unblocks the site (or
  allows it) while the page is showing.
