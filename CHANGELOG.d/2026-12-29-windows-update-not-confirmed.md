### Added
- **A parent is told when an update of OSRA Kids on a Windows computer isn't confirmed** (#624). While the app is replaced, nothing on
  the computer can say that something went wrong. So the computer registers the update with the server first, and the
  version that runs afterwards confirms it. After ten minutes without that, the parents read "Update not confirmed on
  {computer}". The message closes by itself when the computer reports back. Tries that fail one after the other are one message.
- Server: `POST /v1/devices/:id/update-start` and `POST /v1/devices/:id/update-confirmed`, a check once a minute, and the table
  `ComputerUpdate` (migration 0110). No computer sends this yet; that comes with the Windows updater.
