### OSRA Kids for Android: a position is stored and sent once after a restart of the app (#1867)
- Without a connection, each start of the app stored the phone's last position once more, and both went up later. The
  phone now recognises a position that is stored already. Seen on a simulated phone.
- After a push the upload now ends by itself after 7 seconds, so what didn't arrive is saved at once. Before, it was cut
  off after 8 seconds and stayed in memory until the next try.
