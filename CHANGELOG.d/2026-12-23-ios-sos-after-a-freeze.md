### Child iPhone — an SOS that iOS froze is still sent (#2030)
- If iOS freezes OSRA Kids during the 5-second countdown, the SOS is sent as soon as the app runs again, for up to 24
  hours after the tap. Before, a freeze of more than 30 seconds cancelled it. Decided by Ahmed (security + testing).
- The alert carries the time of the tap, also for the 24-hour limit and the key that stops duplicates. The position
  keeps its own time. A tap on Cancel before the freeze still means nothing is sent.
- Every try tells the server how long the SOS has waited (`waitedMs`), counted by a clock that includes sleep and ignores
  the phone's date. After a restart, or when the date was corrected in between, it is left out.
- The 24-hour limit uses the same clock, so correcting the phone's date no longer ends a waiting SOS.
- When the phone is unpaired or paired anew, and at every launch, OSRA Kids takes back from iOS every upload of an SOS
  that is no longer saved and deletes its file, which holds the position.
- Known limit: iOS does not start an app again that a person has closed. Its SOS waits until OSRA Kids is opened.
