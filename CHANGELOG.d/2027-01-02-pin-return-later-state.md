### Kids on iPhone and server: the parents see when a returned Lock is over (#2248)
- After the time chosen with the parent PIN, the phone now also tells the server when it lifts the returned Lock or
  paused internet by itself, and when the internet is paused again after an Unlock that came in between. Before, the
  Parent app could read "locked" for an open phone, or "internet on" for a paused one.
- The report of the return says which of the two came back.
- Server: new `POST /v1/devices/:id/pin-state`. It must be live before an iPhone build with this change.
