### SOS: the parent sees when it was pressed, also when it arrived late (#2027)
- An SOS can wait on a phone without internet. Until now the notification, the opened alert and the email showed when it arrived. Now they show when the child pressed.
- From 2 minutes on they add "It arrived late.", in all 7 languages.
- The phone measures how long the SOS waited, with a clock that counts sleep and ignores changes of the time of day. The server works out the time of the press from it.
- After a restart of the phone, or without a usable value, the arrival time is shown and nothing says "late". An SOS never looks older than we know it is.
- A waiting SOS is thrown away 24 hours after the press. The same clock now decides that, so a date that jumps forward no longer throws away a fresh SOS. After a restart, and for an SOS from an older version, the date decides, as before.
- Repeats and their 24 hours still count from the arrival.
- On Android, an opened notification now shows its whole text, for every alert. Before, Android cut it after two lines, so with large text the time of an SOS or "It arrived late." was missing.
