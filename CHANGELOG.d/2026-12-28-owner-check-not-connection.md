### Parent app: "Remove device" no longer blames the connection when the unlock window was closed
- When the parent closes the phone's own unlock window, or the phone has no screen lock, nothing is sent. "Remove
  device" then said "Check your connection and try again", and "Remove child" said it could not confirm the removal.
  Both now say, right where the parent is looking, "Nothing was changed. Confirm it's you to save." or "Set a screen
  lock first". The typed password stays, so one tap repeats it. These are existing sentences in all 7 languages.
- The short message at the bottom of the screen for this is gone: it lay behind the dialog and left after four seconds.
- When the server answers "Remove device" with an error, the app says OSRA is not responding or that something went
  wrong. The sentence about the connection stays for a request that got no answer.
