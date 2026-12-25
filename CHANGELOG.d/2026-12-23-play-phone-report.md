### OSRA Kids Android (Google Play) sends its phone report again (#442)
- Since 3 December (#1425) the Google Play build sent no regular phone report: no battery level, screen time,
  permissions or rules version. It asked Android whether it may install apps, and Android answers that with an error when
  an app does not declare the permission. The Play build does not, on purpose. The error threw the whole report away.
  Pairing builds the same report first, so by the code it could not finish either.
- Now only the Full build asks. If any check fails, the report goes out without the permission part, and nothing is
  reported as missing that was not checked.
- Three new emulator tests read what the Play build really sends, pairing with a code included. Seen on the Android 14
  emulator, not on a phone.
