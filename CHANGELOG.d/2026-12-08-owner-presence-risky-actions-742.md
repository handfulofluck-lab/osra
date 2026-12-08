### Parent — the phone's owner is asked before the two irreversible actions (#742)
- Unpairing a device and deleting a child now ask for the phone's own biometric or device credential (never the app's PIN) before the request is sent. Rule saves, pause, lock, ring and time grants stay one tap, per Karim's 26 Nov "only risky actions" decision.
- A dismissed prompt or a phone with no screen lock sends **nothing** and says so; nothing is cached between actions, and no identifier is logged.
- The child-PIN reset row is not in this change: its #894 route does not exist on main yet. The policy lists the exact call shapes, so adding it later is one line plus a test.
