### Child Android — every captured line is stored before the sending pace applies
- The pace of about 30 new lines a minute applies when lines are sent; a started batch goes out whole. The rest waits
  on the phone and follows about a minute later while the phone is online, also after a restart of the app.
- When more lines wait than fit into a batch, its first request takes the newest ones and the rest goes to the oldest.
  So a new line doesn't wait behind what an offline time left.
