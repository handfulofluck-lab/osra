### iPhone tests — the pairing code row says where it loses the keyboard (#771)

- Test only; the app is unchanged. The row that corrects a digit in the middle of the pairing code went red once
  on main: the number pad left the screen after the first arrow, and after the third nothing had keyboard focus.
  The cause is not found, and it did not happen again in 30 runs in a row.
- After each arrow the row now checks that the field has focus and logs focus, number pad and value. A failed run
  keeps pictures of the field.
