### Mac: a removal is confirmed twice before the device lets go, also after it was switched off (#690)
- When the server refuses the Mac's secret for a reason that a removal can cause, the daemon also asks whether the Mac was removed: at start and then every five minutes. Two such answers end the pairing; a good answer in between starts again.
- A removed Mac also ends its web filter and its internet pause. If that fails, it is tried again on every cycle and at the next start.
