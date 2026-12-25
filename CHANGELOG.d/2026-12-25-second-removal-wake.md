### API — a removed iPhone is woken a second time (#690)
- An iPhone lets go of its pairing only after the server has said "removed" twice, at least a minute apart. The server
  now wakes it again two minutes after the removal, so it doesn't have to wait until the child opens OSRA Kids.
- The second wake is sent once, and not when the iPhone was paired again in between. The push token needed for it is
  kept for at most ten minutes.
