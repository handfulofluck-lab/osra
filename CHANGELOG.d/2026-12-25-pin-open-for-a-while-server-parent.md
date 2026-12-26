### Added
- **After the parent PIN, the Parent app shows how long the phone stays open** (issue #2248). Home and the device page
  say "Open until 18:20", or that a parent has to lock it again, and "Locked again at 18:20" once the phone reports it;
  from then on **Unlock** is there again. If the phone hasn't reported five minutes after the end, the app says that it
  isn't confirmed. The alert about the unlock names the time too.
- Server: `POST /v1/devices/:id/pin-unlock` takes `openMinutes`, the new `POST /v1/devices/:id/pin-relock` reports that the
  time is over, and the phone gets one silent push at the end of its time. The end is counted by the server's clock. A
  parent's later Lock, Unlock, Pause or Resume ends the opening. New table `PinOpening` (migration 0099).
