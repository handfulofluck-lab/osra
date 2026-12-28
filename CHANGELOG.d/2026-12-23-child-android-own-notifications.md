### Child Android — OSRA Kids checks that its own notice can be seen (#442)
- A paired phone always shows one quiet notice, "OSRA Kids is on", also when location and the web
  filter are off. If it is swiped away it comes back.
- Setup asks for the notifications in a step of its own, in both editions. "Not now" closes the step; it stays open in
  the list, the parent sees it, and OSRA Kids asks again.
- When notifications or that notice's channel are turned off later, the child sees one screen with a button to the
  right setting, and the parent gets one alert per loss with the time it started. A state that cannot be read counts
  as off.
- The phone reports `notifications` and `notificationsOffSince`. The server must know both first (#2016).
- Nothing is paused while the notice is off (Karim, 23 Dec, #617). Every check keeps running and the parent is told.
- A tap on the notice opens "What OSRA checks", the same card the first page shows.
- Not yet run on a physical phone.
- App blocking and time limits do not wait for the notifications: a paired phone where only they were refused stays
  protected.
