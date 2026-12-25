### OSRA Kids for Android: chat lines are no longer lost while the phone is offline
- A chat line waiting to be checked was deleted after eight failed tries, which a phone without internet used up in roughly an hour. A try that fails on the way (no connection, server fault, "too many requests", or a phone clock that is wrong) no longer counts. Only a line the server itself refuses is dropped after eight tries. Lines older than 48 hours are still deleted, as before.
- The app now stops at the first failed try instead of trying every waiting line, waits longer after each failure, and sends everything at once when the phone is online again. A large backlog keeps going until it is sent, and it no longer keeps out the lines that arrive in that minute.
- One line the server cannot handle no longer holds up the others.
- When consent is withdrawn, or the phone is unpaired or paired again, waiting lines are deleted at once and never sent.
