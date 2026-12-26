# ADR-0093 — On Windows, the service owns the pairing file

- **Status:** proposed.
- **Date:** 2026-12-26
- **Deciders:** the scope is on #1133; Ahmed holds the R3 key. Claude drafted this record while building it.
- **Related:** #1133, #1132, ADR-0041 D6 (installer), #625.
- **Scope:** the Windows computer app. The reasons that concern security are in the private security repository, not here.

## Context

OSRA Kids on Windows is two programs. `OSRA.Service.exe` runs as SYSTEM. `OSRA.exe`, the tray program, runs in the account
of whoever is signed in and shows the windows. Until now the tray program paired the computer, wrote `agent.config.json`
beside the programs, and read it at each start to compare the PIN.

The installed folder can only be written by administrators (#625). So a tray program without administrator rights could not
finish a pairing: the parent allowed the computer on the phone, and then the file could not be written.

## Decision

1. **Only the service reads and writes `agent.config.json`.** Its list of permissions is SYSTEM and Administrators. The service
   puts an older file under the same protection at each start, before it reads it.
2. **The tray program holds nothing from the file.** It learns two things from the service, `paired` and `pinSet`, as the first
   message of each connection.
3. **The tray program asks.** `pin_check` gets a yes or a no. `pair` hands the code and the chosen PIN to the service, which
   talks to the server, writes the file and starts the protection. These are the only two messages that carry a PIN; they go to
   the service only, over the pipe whose two ends have already checked each other.
4. **No answer opens nothing.** After ten seconds, or at once without a connection, the page says that OSRA Kids isn't answering. An
   answer that comes later counts for nothing.
5. **A computer that is paired is not paired again from the window.** To connect it to another family, an administrator removes OSRA Kids first.
6. **A stored PIN hash with fewer than 120,000 rounds counts as no PIN.** OSRA has never written one.
7. **The PIN pages share one count, with Android's numbers** (`PinLockout.kt`). The service keeps it in
   `%ProgramData%\OSRA\pin-tries.json`, writes each try before it checks it, and measures a wait with Windows' running clock,
   never with the date. After a restart the wait that was left goes on. A file that is no count, or one that has gone,
   starts a new count with a wait of an hour, and the parents get a message of its own. While the file cannot be opened or
   written, no PIN is checked. An unlock from the parents' phone never asks for the count.
8. **The service decides which page about the times is due.** It uses its own rules, minutes and clock, and tells every tray:
   none, bedtime, the day is used up, or no page at all because the plan is paused or protection has ended. A tray only shows
   it, and keeps the last answer while the service is away. It gets no rules, sites or apps, because each person can read and
   change their own account's folder; a store that lies there is deleted at the next start.
9. **The file has a copy beside it, never older than the pairing.** Each change first deletes the copy, then writes the file, then
   the copy. The first file counts; a damaged or missing one is written again from the other. A parent is told when neither
   can be read.
10. **Times go by the time zone of the pairing.** The service keeps its name, not the hours, so summer time still comes by
   itself. An update from a version without one takes the zone of that moment, once; a new pairing takes its own,
   and so does protection that starts again after it has ended.
   When Windows says another zone later, the parents are asked which one counts, and their answer comes with the rules.
11. **A removal deletes the file and its copy, an update keeps them.** Windows Installer deletes it itself, so a removal that fails puts it back.
12. **The tray program reports once a second whether its page is in front.** The service confirms a Lock or a Pause to the server
    after that. A tray program that stops reporting is started again.

## Alternatives

- **The tray program asks for administrator rights to pair.** Windows would then ask for a password in the middle of pairing,
  and on a child's account the program would run as somebody else than the signed-in person, which the pipe refuses.
- **Only the permissions change, and the tray program gets a file of its own with the PIN hash.** That is the same question again, with two files.
- **Deleting the file in `--uninstall-cleanup`.** A removal that Windows takes back would leave an installed OSRA without its pairing.

## Consequences

- A pairing now works from an account without administrator rights.
- When the service is not running, the right PIN does not open the lock page either. The way out is a restart of the computer, and the page says so.
- The service checks one PIN at a time for each signed-in person.
- A pairing file that is there and cannot be read is neither a yes nor a no. The last known state stays, no PIN is checked, nothing is paired, and the service tries again. Only a missing file means "not paired".
- Known limit: two accounts signed in at once, sleep, hibernation, and a shutdown with Windows' fast startup, are not covered by an automatic test of the shared count. They are rows of the check by hand.
- A debug build does not protect the file, because a developer runs both programs without administrator rights.
