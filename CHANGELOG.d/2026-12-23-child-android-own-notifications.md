### Child Android — OSRA Kids checks that its own notice can be seen (#442)
- A paired phone always shows one quiet notice, "OSRA Kids is working on this phone.", also when location and the web
  filter are off. If it is swiped away it comes back.
- Showing notifications is its own required setup step in both editions. The location step no longer asks for it.
- When notifications or that notice's channel are turned off later, the child sees one screen with a button to the
  right setting, and the parent gets one alert per loss with the time it started. A state that cannot be read counts
  as off.
- The phone reports `notifications` and `notificationsOffSince`. The server must know both first (#2016).
- Nothing is paused while the notice is off (Karim, 23 Dec, #617). Every check keeps running and the parent is told.
- A tap on the notice opens "What OSRA checks", the same card the first page shows.
- Not yet run on a physical phone.
- Setup asks for the notifications, but app blocking and time limits do not wait for them: a paired phone where only the
  notifications were refused stays protected.
