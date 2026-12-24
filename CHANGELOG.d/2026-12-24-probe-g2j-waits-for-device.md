### Tests: the pairing race row waits until the new device is listed
- `G2j` in the live probe read the device list right after the phone's first report. The server marks the device as
  paired just after it answers, so the list was sometimes still empty and the row failed for no fault of the server.
  It now asks again for up to 5 seconds, only while a good answer is empty. The first list with a device in it decides,
  and a right one is read once more. The row is stricter than before: a failed request fails it, and the one device
  must be the one that won the race.
