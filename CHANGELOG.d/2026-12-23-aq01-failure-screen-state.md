### Child Android tests — the AQ01 SOS check says what was on screen when it fails (#741)
- When the SOS button does not appear on `SosActivity`, the AQ01 countdown test now reports the foreground package, the focused window, whether a "not responding" dialog is showing, and the SOS, Lock and Ring state. Before, it reported only that the button was missing.
- Test code only. The assertion, its 10 s wait and the app are unchanged, and the cause of the intermittent failure is still open.
