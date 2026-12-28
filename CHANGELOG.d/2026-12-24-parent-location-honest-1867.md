### Parent app — the map catches up after a dropped connection, and a position's age keeps counting (#1867, #1357)
- When the live connection comes back, the app reads the latest positions once. Before, a position that arrived
  while the connection was down stayed unseen until the child's phone sent the next one. Nothing is asked of the
  child's phone.
- "Updated just now" now counts up by itself on an open screen and turns to the warning after 30 minutes. Before,
  it stayed as it was until something else redrew the screen.
- With several children, the list under the map shows how old each child's place is, not only the place.
- An open app keeps trying to reconnect once a minute. Before, it stopped after ten tries, about three minutes. On
  Android, coming back to the app now also restores a lost connection, as on the iPhone.
