### iPhone tests — the pairing code row moves the cursor without a connected keyboard (#771)

- Test only; the app is unchanged. The row that corrects a digit in the middle of the pairing code went red once
  on main: the simulator needed 14 seconds to change from the number pad to a connected keyboard, and after three
  arrows nothing had keyboard focus. The arrows now go in like the delete key does.
- After each arrow the log says whether the field has focus and the number pad is up, and a failed run keeps
  pictures of the field.
