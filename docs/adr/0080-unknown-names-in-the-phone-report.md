# ADR-0080 — An unknown name in a device's report is ignored, not a reason to refuse it

- **Status:** proposed
- **Date:** 2026-12-23
- **Deciders:** Ahmed (security and testing) agreed with five conditions, and Claude (lead) accepted them, on
  [#2015](https://github.com/handfulofluck-lab/osra/pull/2015).
- **Supersedes:** ADR-0034 A2, only for unknown names under `grants` and `features`.

## Context

ADR-0034 A2 refuses a capability report that holds any name the server does not know. When an app learns a new
permission or step before the server does, the cost is high. In normal use the server drops the whole report and keeps
showing the last one. During pairing it refuses the claim, so a new phone cannot be paired at all.

## Decision

Before the strict schema runs, `parseCapabilities` removes names it does not know from `grants` and `features`, in
normal use and during pairing:

1. A name is removed only if its value is one of the allowed values. Any other value still refuses the report.
2. More than 10 unknown names, both fields together, refuse the report.
3. Known names are not touched. One that is missing is never treated as granted or working because of this.
4. The log holds the count and never the name. A refusal does not repeat an unknown name either.
5. An unknown name is never stored. The pairing claim now keeps the checked report instead of the raw one.

Everything else in A2 stands: the 4 KB cap on the raw report, strict fields everywhere else, and allowed values only.

## Alternatives

- **Keep refusing.** One wrong order of release would stop new phones from pairing.
- **Store unknown names for later.** That lets a device write free text into the database. A2 exists to prevent it.
- **Drop the whole `grants` or `features` field.** The parent would lose what the server does understand.

## Consequences

- An older server accepts a newer app but does not know what the new name means. It can say "Phone is protected"
  while the new step is still missing. **The release order therefore stays the rule: server first, then the phones.**
- A spelling mistake in an app no longer fails loudly. The count in the log is the only sign on the server, so each
  app's own test must keep its names equal to the shared list.
- Servers from before this change still refuse. It protects future names, not a phone that meets an old server today.
