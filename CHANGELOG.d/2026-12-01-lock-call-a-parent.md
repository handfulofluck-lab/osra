### Child app (Android) — Lock screen "Call a parent" uses the shared parent-call policy (#1394 review)
- On the Lock/Pause overlay, only the **Call a parent** button now goes through `CallParentPolicy` and
  `CallParentChooser`, exactly as `BlockActivity` does: one parent is dialled directly, two or more open
  the chooser instead of guessing.
- The emergency control is untouched: it keeps `openEmergencyDialer` and `LockEmergencyDialPolicy`, and
  the plain `openDialer()` fallback is unchanged. A parent-policy failure cannot take the emergency call
  with it.
- No new strings; test pins both wires and that nothing parent-related leaks into the emergency path.
