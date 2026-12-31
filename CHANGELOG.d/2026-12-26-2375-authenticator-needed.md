### Parent app — a clear page for parents who use text-message codes only (#2375, #2379)
- **Remove device**, **Delete child** and **Reset PIN** need a code from an authenticator app. A parent without one now
  reads "For this step you need an authenticator app. Set it up once, then come back here." with a button that opens
  two-step verification. The pages used to ask for a code that this parent cannot have, and then said the password or
  code was wrong. Reset PIN also says that a PIN can be reset 24 hours later.
- **Delete account** in the app shows the same text and button before the password is asked.
- Two-step verification now offers this parent "Set up authenticator" instead of "Replace authenticator".
- Nothing changes on the server, or for a parent who has an authenticator or no two-step verification.
