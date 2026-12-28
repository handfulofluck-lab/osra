### Child app — "Call a parent" opens the dialer with a verified parent's number (#1394)
- The rules sync now carries `parentCall.contacts`: up to two verified parent phone numbers, owner first (`services/api/src/lib/ruleSync.ts`).
- On the child home screen and the C-02 blocked screen, one number opens the dialer pre-filled; two numbers show a chooser with name over number; none keeps the empty dialer. The child still presses call (#1305).
- Lock and emergency paths are unchanged. Built by K31-Mac.
