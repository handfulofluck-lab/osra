### Android child app: a wrong clock no longer stops a reset from the parent (#1108)
- When a parent resets the PIN, the child's Android phone now judges the 15 minutes by the server's time, not by its own date. Before, a phone whose clock was wrong by more than 15 minutes refused the new PIN. The iPhone does the same in its own change.
