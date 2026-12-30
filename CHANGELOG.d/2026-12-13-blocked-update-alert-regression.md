### QA & Tests — distinguish a blocked Android update from a decline (#1833, #1834)

- Added an enrolled-device regression check for a system-blocked update when a decline already exists for the same build. The blocked alert retains its own title, guidance, and deduplication key.
- Nine related API tests passed. A separate loopback API and Parent feed check confirmed that retrying the blocked update reused only the blocked alert. Signed Redmi verification is pending.
