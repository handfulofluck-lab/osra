### OSRA Kids for iPhone: waiting commands are fetched on a new position too (#1179)
- When iOS wakes OSRA Kids for a new position, the app also looks for commands that wait on the server, such as Lock or Pause. Before, it did that only on a push or when it was opened.
