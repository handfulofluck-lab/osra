### Child iPhone — protection ends cleanly on the device
- When the server says that protection is off for a child, OSRA Kids ends every rule, shield, schedule and parent command
  on the phone. Only a signed-in read of the rules or commands decides. It is remembered across a restart.
- The server's answer must carry its own mark (`protectionEnded`). Any other answer, a fault or no network releases nothing.
- While protection is off, a parent's Unlock, resume, resume internet and stop ring still work.
- After a final end the app gives its Screen Time permission back.
- The activity extension asks the server too, so the end does not depend on a push or on opening the app.
- When protection starts again, the rules apply again after the next sync. A parent's Lock does not come back by itself.
