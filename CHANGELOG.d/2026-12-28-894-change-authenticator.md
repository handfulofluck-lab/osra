### Parent app and API: changing the authenticator asks for the password and a current code (#894)

- A new authenticator and new recovery codes ask for the password, and for a current code when there is an authenticator.
- The new authenticator counts once a code from it was accepted, within 15 minutes. Until then the old one stays.
- An email tells the parent when an authenticator was added or changed, or new recovery codes were made.
- A parent who lost the authenticator still gets in with a recovery code or the reset, and sets up a new one without the old code.
