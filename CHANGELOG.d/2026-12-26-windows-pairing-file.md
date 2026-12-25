### Windows — OSRA's service keeps the pairing file (#1133; draft)
- Connecting a computer and checking the parent PIN now go through OSRA's service. The file that says which child the computer belongs to can only be opened by Windows itself and by administrators.
- When the service does not answer, the lock page and the window that connects the computer say so and tell the family what to do. Nothing opens without an answer.
- Each lock page keeps its own reason: bedtime and screen time close only their own page.
- Removing OSRA Kids also deletes that file. An update keeps it, and the PIN stays the same.
