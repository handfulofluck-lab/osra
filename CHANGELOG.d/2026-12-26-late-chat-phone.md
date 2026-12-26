### Android Kids app — a chat that is opened late, and the time of a message
- A line of an open WhatsApp chat that may have been read before tells the server so (`maybeReadWithinMs`). The server then
  shows it to the parent without notifying a second time (ADR-0096). Other apps don't say how many lines a chat has, so
  there nothing changes.
- Every message says how long ago it was read (`capturedAgoMs`) and, when its app gave one, its own time (`messageAt`).
  Both are kept with a message that waits (`maybeReadSince`, `writtenAt` in `pending_scans`).
