### API: the nightly summary of app minutes goes child by child (#2297)
- The job read one whole day of app use of all families at once. It now takes one child after the other, 500 entries at a time. The stored minutes are exactly the same.
- A child whose summary fails no longer stops the others. The run still counts as failed and is repeated.
