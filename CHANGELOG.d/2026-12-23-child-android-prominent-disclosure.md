### Child Android — a disclosure before Accessibility, location and the web filter (#442, #1068)
- OSRA Kids now shows a full-screen explanation with "Agree and continue" and "Not now" before it opens Android's
  Accessibility settings, asks for location, or sets up or reconnects the web filter (ADR-0021 decision 6).
- Every route goes through it: the setup steps and list, the parent settings buttons, and Reconnect on the block
  screen. "Not now" and Back never open Android's screen; from a setup step they go to the setup list.
- Agreement is not remembered, so the screen shows each time, also after a restart.
- `DisclosureTopic` is the one place to add a topic; the message alerts (#1981) will use it for notification access.
- Not yet run on a physical phone.
- The Accessibility text and the setup page now say what is read and sent: app use, screen text, web addresses and
  searches, what is hidden, and what a parent can see. The setup page no longer says "Risky messages only".
- The Accessibility description and setup lines say the same: screen text and searches, unless a parent turned that off.
- Each screen has a line for whoever holds the phone, because a parent often does the setup. The tap is not recorded as
  anyone's consent.
- The two search texts are also true when searches in other apps start switched on (#1882; replaces #1898).
