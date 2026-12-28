### Hosting: a place for what a restore must not undo (#637)
- Production can now get its own storage for the record of deletions and withdrawals: files are written once, nobody can change or delete them, and they go after 21 days. It works behind the closed internet exit and rings when the record is late or doesn't fit.
- Off by default. Nothing changes on any server until it is switched on.
- Only the server itself may read these files.
