### Server — a smaller body limit without a valid token (#637)
- A request without a valid token may bring 64 KB instead of 1 MB, decided before the body is read. What our apps
  send without a token (sign-in, pairing, one signed alert) is a few kilobytes. With a token nothing changes.
- One device has one large app report at a time on a server task. A repeated report takes the place of its own
  unfinished one.
