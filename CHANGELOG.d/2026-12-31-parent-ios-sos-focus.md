### Parent app on iPhone: an SOS may sound during a Focus
- The server already marks an SOS as time-sensitive. The app now has Apple's permission key for it, so an SOS can come
  through a Focus such as Do Not Disturb, unless the parent has switched off time-sensitive notifications for OSRA.
- `scripts/check-parent-ios-push.mjs` fails if the key goes missing.
