### Parent app: closing a window by hand no longer closes the page below it (#1372)
- When the parent closes a sheet, dialog or page while its save is ending, the page below stays. What opened on top in the
  meantime stays too. This covers calls and texts, the date of birth, a new child, consent given and withdrawn, a place
  on the map, a new phone number, a new password, and the code and the end of a two-step reset.
- The consent page reads the consent again also when its question was closed before the answer came.
