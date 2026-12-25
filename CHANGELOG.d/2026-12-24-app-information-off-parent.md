### Parent app and server — say when a phone's app list and screen time are off (#442)
- When nobody has agreed in OSRA Kids yet, the app picker, the Social page and the screen time page say that the app list
  and screen time are off, which phone it is and how to turn them on, instead of "No apps reported yet" or zero minutes.
- An earlier list stays usable, with a line that it may be out of date.
- The server stores what the phone says (`Device.appInfoShared`, migration 0093). A phone that has never said, such as an
  older app or an iPhone, looks as before.
