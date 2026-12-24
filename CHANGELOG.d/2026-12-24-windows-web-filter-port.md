### Windows — the web filter keeps its place on the computer (#624, ADR-0083; draft)
- Port 53 on the computer is kept for the OSRA service, also while it restarts. It is free again when protection ends, while the family's plan is paused, and after removal. This closes no connection.
- The rule that lets OSRA reach other DNS servers now also asks for the service's own account.
- A computer that is very busy no longer counts as a broken filter.
- When another program already uses port 53, the service's own log names it. The parent's message is unchanged.
