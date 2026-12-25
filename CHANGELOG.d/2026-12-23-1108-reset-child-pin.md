### Parent app — reset the PIN on a child's Android phone (#1108, #894)
- A parent who forgot the PIN on a child's phone chooses **Reset PIN** in that device's menu, types a new one twice and
  confirms with their password (and authenticator code when it is on). The child's phone takes the new PIN within
  15 minutes and shows "Your parent reset the PIN".
- The screen says what happened to that one request: waiting, changed, not delivered, refused by the phone, or could not
  be confirmed. It never claims a change the phone did not confirm. The command history shows the same words.
- Every parent in the family gets an alert when a reset is sent. A reset is refused for 24 hours after the account's
  password or second factor changed, and that is reported to every parent too.
- A command the phone received but never confirmed now reads "Not confirmed by the device" in the history. It used to
  look like one that was still waiting.
- iPhone, Windows and Mac say "Not supported on this device yet".
- New routes: `POST /v1/devices/:id/reset-pin` and `GET /v1/devices/:id/commands/:commandId`. Design: ADR-0079.
