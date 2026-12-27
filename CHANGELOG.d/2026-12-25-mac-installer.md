### Mac: an installer package (#628)
- One package with the app, the web filter, the daemon and the menu, for Apple silicon and Intel. CI builds it unsigned and checks what is in it. Signing it needs the team's certificates.
- The live server's address is set only by the installer's script. Every other build stays on staging.
