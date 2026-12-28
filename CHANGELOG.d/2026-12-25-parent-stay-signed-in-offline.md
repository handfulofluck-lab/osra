### Parent app — it stays signed in when it opens without internet (#2243)
- Opened without internet, or while OSRA doesn't answer, the app says so on a page of its own with "Try again",
  instead of showing the sign-in page. "Sign out" is there when OSRA answers with an error, not without internet. The
  app keeps trying and goes on by itself when the connection is back or when the app comes to the front.
- A renewal of the sign-in that surely didn't use the renewal token (no connection, a busy server) no longer deletes the
  saved sign-in. A refused renewal, or one that may have used the token, still does.
- The sign-in page shows only when no sign-in is saved or the server refuses it.
