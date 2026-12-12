### Parent app — "Undo" waits for a parent using a screen reader (#1733)
- With TalkBack or VoiceOver on, an **Undo** snackbar no longer disappears after four seconds: it stays until
  the parent taps it or leaves the screen, because four seconds is not enough time to reach the action.
- Nothing changes for parents without a screen reader: the four-second window, the replace-not-queue rule and
  the "leaves with its screen" rule are exactly as they were.
- No new text.
- "Mark as reviewed" (on an alert and on Home) tells the server only when its Undo closes. With a screen reader
  that Undo now stays **30 seconds** and then leaves the screen, and the review is sent. Before this fix it
  stayed for ever, so nothing was sent while the parent stayed on the page (#1738).
- If the app is put away while that Undo is showing (Home button, lock, switch app), the review is sent at once,
  with or without a screen reader. "Reviewed" is never shown and then not saved.
