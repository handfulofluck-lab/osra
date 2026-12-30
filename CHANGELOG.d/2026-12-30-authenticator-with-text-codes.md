### API and Parent app: adding an authenticator when you sign in with text-message codes (#894)
- A parent who signs in with text-message or WhatsApp codes adds an authenticator, or makes new recovery codes,
  with the password and a code from a message. One unused recovery code works in its place.
- The message says what the code is for. It counts for this one step, on the phone that asked, for 10 minutes.
- A phone number added less than 24 hours ago gets no code for this yet. In all seven languages.
