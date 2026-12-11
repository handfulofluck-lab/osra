### Child Android — launcher always opens Child Home on paired phones; Parent settings behind PIN (#1647 Part 1)
- Opening OSRA from the launcher on a paired phone (including after leaving Step 3 of 3 "Your family rules" or Parent settings in the background) now lands on Child Home instead of the setup/status screen or Step 3 of 3.
- Opening Parent settings / Device setup & status from Child Home now requires the parent PIN first (`REASON_PARENT_SETTINGS`).
- When the final setup page is left unfinished (or required permissions are missing), Child Home shows a compact "Finish setup" row (also behind the parent PIN) that clears once setup is finished.
