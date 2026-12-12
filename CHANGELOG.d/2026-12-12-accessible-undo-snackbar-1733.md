### Parent app — "Undo" waits for a parent using a screen reader (#1733)
- With TalkBack or VoiceOver on, an **Undo** snackbar no longer disappears after four seconds: it stays until
  the parent taps it or leaves the screen, because four seconds is not enough time to reach the action.
- Nothing changes for parents without a screen reader: the four-second window, the replace-not-queue rule and
  the "leaves with its screen" rule are exactly as they were.
- No new text.
