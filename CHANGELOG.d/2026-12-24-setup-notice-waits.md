### Server and Parent app: no "Protection tampered with" while a parent is still setting up the phone (#2167)
- When a step of the setup is still open, the parent now hears about it once, after 30 minutes, as the message always said. Until now the child's phone sent it in the second it was paired. If the setup is finished in time, only "Phone is protected" arrives.
- The notice is titled "Phone setup needs attention" in all seven languages, whether the phone or the server sent it.
- Once the setup was completed, nothing waits: a permission that is switched off or missing after an update is reported at once.
- A new check on every pull request finds alert types that have no title of their own in the Parent app.
- Not yet checked on a phone.
