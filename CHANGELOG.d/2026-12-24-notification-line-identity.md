### Android child app: a shortened notification is not checked twice after a restart
- Every line of a message notification keeps the same mark when Android drops the older lines above it. Before,
  the remaining lines looked new after a restart of the app and were checked again.
- A line is used as context for later messages only after the phone's own list confirms that it is new.
- After the update, a line that already has a mark from the earlier version is not checked again. A message with a
  later time is always new, also when its words are the same.
