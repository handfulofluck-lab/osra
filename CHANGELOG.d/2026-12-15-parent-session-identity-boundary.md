### Parent app — family session state ends when the signed-in identity changes (#1913)
- Replaces the root provider container and router at account, family and server boundaries, with generation-fenced token refresh and WebSocket setup so old asynchronous work cannot populate the new session.
- Preserves same-account bootstrap, token rotation and direct sign-in progress; synthetic controls cover A→B→A, process recreation, retained navigation, refresh races, notification wakes, account-cache cleanup and delayed old-generation writes. Independent verification is still required before release.
