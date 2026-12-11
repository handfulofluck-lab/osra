### Child Android — launcher always opens Child Home on paired phones (#1647 Part 1)
- Opening OSRA from the launcher on a paired phone (including after leaving Step 3 of 3 "Your family rules" or Parent settings in the background) now lands on Child Home instead of the setup/status screen or Step 3 of 3.
- Opening Parent settings / Device setup & status from Child Home now requires the parent passcode gate first (`REASON_PARENT_SETTINGS`).
- When the final setup page is left unfinished (or required permissions are missing), Child Home shows a compact "Finish setup" row (also gated behind the parent passcode) that clears once setup is finished.
