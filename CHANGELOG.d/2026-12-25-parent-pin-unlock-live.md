### Fixed
- **An open Parent app shows at once that the phone was opened with the parent PIN.** The device card and the command
  history kept saying "Lock" until the parent refreshed. The server now sends the same message as when the phone
  confirms a command (issue #2249).
- That Unlock no longer has "Couldn't send the command" in red below it. The Parent app shows a reason only for a command
  that failed.
