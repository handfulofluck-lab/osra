# Cheaper CI — a proposal for review

Surveyed at `ffa4c100` (30 Nov 2026). Every claim below cites the file and line in that tree. This
document proposes; it changes nothing. Any workflow edit would be a separate PR, reviewed line by line.

## Headline

1. **There are no nightly runs.** Seven workflows carry a `schedule:`, and all seven are **weekly,
   Monday**: six at `11 2 * * 1` and `ios-ci.yml` at `23 1 * * 1` (`ios-ci.yml:25`). They were moved
   from daily to weekly on 13 Nov by `#613`. `scripts/check-ci-cost-guardrails.mjs:130-137` now fails
   the build unless each file carries exactly that one weekly Monday cron, so returning any of them to
   daily is not a quiet edit — it is a red build. **The "trim the 7 nightly runs" lever is already
   spent**, and deleting all seven would save roughly 12 jobs and ~26 runner-minutes a week.
2. **The money is per-run macOS.** 176 macOS job executions and ~1,427 macOS minutes a week come from
   *events* (pull requests, main pushes, manual dispatches), not from the Monday crons:
   135 from `ios-ci.yml` (three macOS jobs at `macos-core:54-56`, `test-ios:126-129`,
   `live-api:385-387`) and 41 from `parent-app.yml`.
3. **Today GitHub charges $0** for standard runners because the repository is public
   (`docs/ops/ci-cost-2026-11.md`). macOS becomes **10×** Linux the day the repo goes private for
   closed beta, and the numbers below are priced at the private rates in that document so they mean
   something when it starts costing. What is real today is runner-minutes and macOS queue time.

## Proposed trims, in order of value

| Job (`file:line`) | Today | Proposed | Saving (private rates) | Risk and mitigation |
|---|---|---|---|---|
| `live-api` (`ios-ci.yml:385`) | every PR + main + weekly | main push + weekly + a `ci:live-api` label | **~29 jobs, 380 min/wk, ≈ $101/mo** | a live-API regression reaches main before it is caught; weekly + label runs remain, and the failure is not user-visible while the suite is unchanged |
| `macos-core` (`ios-ci.yml:54`) | every PR + main + weekly | main push + weekly; move the 233-test count pin to the Linux `identifiers` job | **~29 jobs, 175 min/wk, ≈ $47/mo** | a macOS-only break waits for main; the pin staying on PRs keeps the signal where it is cheap |
| `test-ios` (`ios-ci.yml:126`) | every PR + main + weekly | **keep** — the only PR-time iOS build and test | 0 | — |
| `parent-app-ios` (`parent-app.yml`) | main pushes that touch iOS inputs **and every `workflow_dispatch`** | add an `ios` dispatch input, default false | **up to ~30 jobs, 120 min/wk, ≈ $32/mo** (upper bound) | a manual release run silently skips the only real iOS build; mitigated by a stamped summary line in the run |
| the seven Monday crons | weekly | leave as they are | 0 | deleting them saves ~2% and removes the only check that catches a toolchain or image break nobody caused |

**Total if the three trim rows are taken** (the `test-ios` row and the Monday crons save zero, so they
are not counted as savings): **up to ~88 macOS job executions and ~675 macOS runner-minutes a week
less — about half of macOS spend, taking 176 → ~88 macOS jobs/week.** At this document's rates that is
≈ $181/month, which is what the three rows add up to ($101 + $47 + $32, rounded per row).

## What must not change

- **Workflow file names and consolidation.** Play `versionCode` is `github.run_number`
  (`parent-app.yml:44-46`, `child-android.yml:32-34`); renaming or merging workflows renumbers builds.
- **Secrets, required status checks and branch protection.** None of the proposals needs a secret or a
  check renamed; none should be attempted as part of a cost trim.
- **The Monday crons' cadence guard.** If the team ever wants a different cadence, change the guard and
  the workflows in one reviewed commit, not by editing a cron alone.

## Open questions for the lead

1. Is the `live-api` label the right gate, or would "main + weekly only" be enough?
2. Do we want the `parent-app-ios` dispatch input before the repo goes private, or after?
3. The 41 macOS executions from `parent-app.yml` are measured from 30 days of runs; if the manual runs
   are staging-APK proofs rather than releases, the dispatch input is the cheapest fix in the list.

— K31
