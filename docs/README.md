# Documentation index

Start here. This page is the map: what each document is for, and which one to read when.

## Orientation

| If you are… | Read |
|---|---|
| New to the project | [`../README.md`](../README.md) → [`../docs/SPEC.md`](SPEC.md) |
| Deciding who does what | [`../AGENTS.md`](../AGENTS.md) §1 — the live split: Kimi Code implements and merges, Claude (KCL lead) decides architecture, Antigravity verifies, the maintainer holds the trade-offs and the final call |
| Setting the test environment up | [`TESTING.md`](TESTING.md) → [`test-guides/INSTALLATION-GUIDE.md`](test-guides/INSTALLATION-GUIDE.md) |
| Running or interpreting tests | [`TESTING.md`](TESTING.md) |
| Starting a live two-device test | [`testing/pre-test-checklist.md`](testing/pre-test-checklist.md) — all eight start gates must be green for every child device |
| Needing the one physical test phone (Galaxy Z Flip4, `R5CW116Y6GF`) | [`../AGENTS.md`](../AGENTS.md) §9 — who may hold it, the lease and its expiry, release and takeover → [`TESTING.md`](TESTING.md) §5.0 — claim text, pre-flight checks and reset commands → [`QA/DEVICE-REGISTER.md`](QA/DEVICE-REGISTER.md) — the durable per-device register, run checklist and recovery order; local helper [`../scripts/hardware/phone-claim.ps1`](../scripts/hardware/phone-claim.ps1) |
| Touching an agent (human or AI) | [`../AGENTS.md`](../AGENTS.md) — roles, definition of done, PR rules, hygiene |
| Implementing a change | [`ROADMAP.md`](ROADMAP.md) for the item → [`../AGENTS.md`](../AGENTS.md) §3 (definition of done) → [`TESTING.md`](TESTING.md) for the gates that must be green before review |
| Retesting a combined build on a handset | [`QA/retest-2026-12-06-android.md`](QA/retest-2026-12-06-android.md) — Android-only checklist for the 6 Dec combined build (Parent 1601 / Child 1601), including the build-kind rule that decides whether a gate row counts |
| Verifying a change | [`TESTING.md`](TESTING.md) → [`QA/TESTING-STRATEGY.md`](QA/TESTING-STRATEGY.md) → the open rows in [`QA/TEST-REQUESTS.md`](QA/TEST-REQUESTS.md) |
| Wondering **why** something is built this way | [`adr/`](adr/README.md) — decision records with the rejected alternatives |
| Fixing a known defect | [`QA/ANTIGRAVITY-INBOX.md`](QA/ANTIGRAVITY-INBOX.md) — the prioritised queue with per-item acceptance criteria (the filename is historical; the queue is worked by the development lane) |
| Auditing security/quality | [`QA/QA-REPORT-2026-10-11.md`](QA/QA-REPORT-2026-10-11.md) + [`QA/audits/`](QA/audits/) |
| Tracking what changed and when | [`../CHANGELOG.md`](../CHANGELOG.md) |
| Preparing a store release | [`test-guides/PUBLISHING-READINESS.md`](test-guides/PUBLISHING-READINESS.md) — the checklist, its owner per row, and the verification a release cites |
| Explaining setup to a customer (download, pairing, several devices for one child) | [`customer/getting-started.html`](customer/getting-started.html) (English and Arabic in one page) — draft until [`customer/GUIDE-GAPS.md`](customer/GUIDE-GAPS.md) is closed |
| Comparing against competitors | [`COMPETITIVE-ANALYSIS.md`](COMPETITIVE-ANALYSIS.md) |
| Implementing the FINAL legal/production pack | [`legal/final/OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md`](legal/final/OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md) → [`legal/final/OSRA-IT-IMPLEMENTATION-AND-REPOSITORY-RELEASE-LETTER.md`](legal/final/OSRA-IT-IMPLEMENTATION-AND-REPOSITORY-RELEASE-LETTER.md) → [`legal/final/TECHNICAL-EVIDENCE-MANIFEST.md`](legal/final/TECHNICAL-EVIDENCE-MANIFEST.md); roadmap 5.14 |

## FINAL legal and production implementation — 29 November 2026

These are the reviewable source-of-truth copies of the client-approved FINAL text. The client has approved immediate core-app implementation and production release processing through verified gates. The client states that counsel has read the pack; no counsel identity, US admission, written opinion or C22 signature is supplied or assumed. **US Chat Check and US own-model AI learning remain OFF / NOT CLEARED.** Final text is not evidence of deployment, legal clearance or restricted-feature activation.

| Document | Controlling contents |
|---|---|
| [`legal/final/OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md`](legal/final/OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md) | Complete FINAL Terms, Privacy Policy and Schedules 1–15: maximum lawful OSRA protection, two independent parent approvals, OSRA-owned AWS model controls, anonymization, retention, release gates and repository instructions |
| [`legal/final/OSRA-IT-IMPLEMENTATION-AND-REPOSITORY-RELEASE-LETTER.md`](legal/final/OSRA-IT-IMPLEMENTATION-AND-REPOSITORY-RELEASE-LETTER.md) | Binding IT/developer implementation instruction; requires exact-build E-01–E-18 evidence to be produced and shared with the OSRA Legal Review Team and responsible OSRA counsel |
| [`legal/final/TECHNICAL-EVIDENCE-MANIFEST.md`](legal/final/TECHNICAL-EVIDENCE-MANIFEST.md) | Public non-sensitive evidence index, owners, initial `NOT SUPPLIED — GATE OPEN` states, confidential handover and feature decisions; no family data, secrets or exploitable detail |
| [`legal/final/RELEASE-MANIFEST.json`](legal/final/RELEASE-MANIFEST.json) | Version/date, base and text commits, final-text and Word-distribution SHA-256 hashes, feature states, approval requirements and verification state |

Word distribution copies are named `OSRA_Final_Production_Implementation_Pack.docx` and `OSRA_IT_Implementation_and_Repository_Release_Letter.docx`; their hashes are locked in the release manifest. They are distribution copies, not substitutes for independent repository review. Sensitive evidence belongs in OSRA’s approved confidential legal-release evidence channel, using `handfulofluck-lab/osra-security` where designated for security records—not in this public repository.

## Specification

| Document | Contents |
|---|---|
| [`SPEC.md`](SPEC.md) | Product and API specification: data model, endpoints, invariants, platform contracts |
| [`SPEC-ADDENDUM-WORLD-CLASS.md`](SPEC-ADDENDUM-WORLD-CLASS.md) | The 29 world-class features and their implementation contracts |
| [`SPEC-CONTENT-SAFETY.md`](SPEC-CONTENT-SAFETY.md) | Track 1 — web/YouTube content filtering and search interception |
| [`SPEC-AI-CONCERN-ENGINE.md`](SPEC-AI-CONCERN-ENGINE.md) | Track 2 — multimodal concern engine, monitored apps, encrypted snippets |
| [`COMPETITIVE-ANALYSIS.md`](COMPETITIVE-ANALYSIS.md) | Feature-by-feature comparison with Qustodio / Google Family Link |

## Engineering practice

| Document | Contents |
|---|---|
| [`TESTING.md`](TESTING.md) | Every suite and gate: how to run it, what it covers, how to read failures, the hardware procedure, environment traps |
| [`LOCALIZATION.md`](LOCALIZATION.md) | English/Arabic UI: the ARB layout, how to add a string or a language, the RTL rules, and exactly which screens are translated. Also the **Arabic Language Bureau**: the Arabic writing rules, the word list, Karim's corrections, and what each phone calls its settings in Arabic |
| [`../services/ai-engine/EVAL.md`](../services/ai-engine/EVAL.md) | The child-safety scorer measured per category and per language, with the generated table and how to read it (plan 4.3) |
| [`../services/ai-engine/eval/README.md`](../services/ai-engine/eval/README.md) | The labelled evaluation set: where the text comes from, the content rule, how to run or add a bank (plan 4.2) |
| [`test-guides/CI-SECRETS.md`](test-guides/CI-SECRETS.md) | Every secret CI and deployment read from the environment, and what happens when one is missing |
| [`ROADMAP.md`](ROADMAP.md) | The KCL plan (Phases 0–5, five gates, 20 weeks) item by item with acceptance lines and current status; mirrored on issue #50 |
| [`superpowers/plans/2026-11-13-windows-w1-service-tray.md`](superpowers/plans/2026-11-13-windows-w1-service-tray.md) | Approved Windows W1 implementation plan (#623): two hosts, session supervision, the typed pipe, configuration, pairing and capability boundaries, tests and unsigned artifact |
| [`superpowers/plans/2026-11-29-parent-email-verification.md`](superpowers/plans/2026-11-29-parent-email-verification.md) | #1305 item 12 implementation plan: durable tokens, non-enumerating registration, confirmation/recovery, enforcement, Parent UI and the staging-only QA fixture |
| [`ops/ci-cost-2026-11.md`](ops/ci-cost-2026-11.md) | Measured 31-day GitHub Actions usage and the 2026 USD cost model behind the cheaper-CI workflow changes (#613) |
| [`ops/runbook-rds-failover.md`](ops/runbook-rds-failover.md) | What to do when the database fails over or reboots: confirm, check API recovery, force a redeploy if needed, record it; quarterly drill (1 Dec 2026 load test) |
| [`adr/`](adr/README.md) | Architecture decision records — context, decision, reasoning, rejected alternatives, costs |
| [Consented staging own-model scoring](adr/0046-consented-staging-own-model-scoring.md) | #1144 staging-only analyzer routing, quotas and rollout guards |
| [Parent email verification](adr/0051-parent-email-verification.md) | #1305 item 12: uniform registration, durable single-use links, legacy migration, recovery and server-side verification guards |
| [Bounded Mac metadata access](adr/0043-bounded-mac-metadata-access.md) | Proposed implementation record for #893; reviewed inputs, operating limits and private evidence prerequisites |
| [`../CHANGELOG.md`](../CHANGELOG.md) | What changed on which day, with the PR/issue that carried it, and the verification state |
| [`../CHANGELOG.d/`](../CHANGELOG.d/README.md) | One changelog fragment per change — where entries are written now, and why the shared `[Unreleased]` block was replaced |
| [`../AGENTS.md`](../AGENTS.md) | Binding working agreement: the role split and the merge rule (§1), definition of done (§3), hard rules (§4), PR/review protocol (§6), device hygiene (§7) |
| [`../.github/PULL_REQUEST_TEMPLATE.md`](../.github/PULL_REQUEST_TEMPLATE.md) | The restatement-first PR contract |

## Quality assurance

| Document | Contents |
|---|---|
| [`QA/QA-REPORT-2026-10-11.md`](QA/QA-REPORT-2026-10-11.md) | Consolidated QA state: method, results, limits, priority order |
| [`QA/own-model-ms-cleanup-v12-manifest.md`](QA/own-model-ms-cleanup-v12-manifest.md) | Own-AI-model Malay (`ms`) noisy-row clean-up audit and next-retrain (`v12`) ~20k checked-row manifest (#1206, offline draft) |
| [`QA/TESTING-STRATEGY.md`](QA/TESTING-STRATEGY.md) | The agreed verification strategy: layers and ownership, the **environment matrix**, the rules each lane holds, cadence, and the anti-pattern checklist |
| [`QA/SCENARIO-SUITE.md`](QA/SCENARIO-SUITE.md) | The real-device parent/child scenario suite: the test bed and device pairs, the scenario catalogue by phase (`SC-*`, roadmap rows S0–S5), the plan for making runs fast, who does what, and how a run is recorded (#665) |
| [`QA/pre-test-checklist.md`](QA/pre-test-checklist.md) | Operational pre-flight, live-window, and post-test checklist (`PT-01`–`PT-21`) for live swap and staging full-function runs (#1024) |
| [`QA/own-model-alarm-levels.md`](QA/own-model-alarm-levels.md) | Live `#1137` per-language own-model alarm cut-offs, opt-in `v11`/`v11b` swap-prep per-language routing (`serving-v11-swap-prep.json`), French GPT OSS hybrid metadata, and pre-swap gates |
| [`superpowers/specs/2026-11-15-scenario-runner-design.md`](superpowers/specs/2026-11-15-scenario-runner-design.md) | The `scenario.ps1` manifest runner design: safe subprocess boundaries, before/after restore, evidence, measurements and no-device dry-run tests (#667; design approved with five additions) |
| [`superpowers/plans/2026-11-15-scenario-runner.md`](superpowers/plans/2026-11-15-scenario-runner.md) | The fail-first scenario-runner implementation plan, including serial/lock/admin safeguards, in-memory OSRA-only PNG crops and all nine restored values (#667; plan approved with four further additions, implemented and ready for review) |
| [`QA/TEST-REQUESTS.md`](QA/TEST-REQUESTS.md) | Open test requests (`TR-nn`) from the architecture lead to the testing lane, with pass criteria; replies quote the id with the raw gate output and go to the discussion log |
| [`QA/ANTIGRAVITY-INBOX.md`](QA/ANTIGRAVITY-INBOX.md) | The prioritised defect queue with per-item acceptance criteria (historical filename; the queue is worked by the development lane) |
| [`QA/audits/`](QA/audits/) | Raw per-platform audits (`API`, `ANDROID`, `WINDOWS`, `FLUTTER`, `IOS-MACOS`) with `file:line` evidence |
| [`QA/KCL-2026-10-16/`](QA/KCL-2026-10-16/README.md) | The 16 Oct readiness assessment from the external architecture lead: Android, API/AI/parent-app and iOS/Windows/macOS audits plus the competitor landscape. Copied here from the `KCL` branch on the maintainer's word (2026-10-23) rather than merged, so five documents did not bring a branch's commit history into `main`; the file blobs are unchanged |
| [`QA/security/authz-matrix.md`](QA/security/authz-matrix.md) | Plan 2.7: every API route against every caller (owner, co-parent, guardian, another family, own and sibling device, revoked device, expired and wrong-purpose tokens, no token), with the expected status read from the guards at the cited lines, the HMAC signer table, and the decisions on them (F2–F4) |
| [`QA/security/server-threat-model.md`](QA/security/server-threat-model.md) | Release security gate #637, box 1: what the API and its production stack protect, who could attack them, and for each threat the control and the test, Terraform line or probe row that shows it holding. Open items are cited by number only; their detail stays in the private repository |
| [`QA/DISCUSSION-LOG.md`](QA/DISCUSSION-LOG.md) | The append-only, full-detail dialogue between the implementing and verifying agents |
| [`QA/VERIFICATION-LEDGER-2026-10-18.md`](QA/VERIFICATION-LEDGER-2026-10-18.md) | The 2026-10-18 batch (31 merges) in one table: merged sha, who ran which gate, the exact numbers claimed, and whether it is tester-verified, author-run or unverified — plus the debts the table exposes and the risk-ordered re-run list with this machine's commands |
| [`QA/VERIFICATION-LEDGER-2026-10-19.md`](QA/VERIFICATION-LEDGER-2026-10-19.md) | The 2026-10-19 ledger in three batches: the continuation after `f2437a9` (13 merges, `162a3e4` → `4e56410`), **18 more up to `025be5b`**, and **11 more up to `01c98a9`** (42 rows total, **0 tester-verified in this file** — the programme's only tester-verified row, #125, is in the 2026-10-18 ledger). Per-row merged sha, head, the gate numbers quoted, and a verdict that promotes nothing; a section on what is now **blocked rather than pending** on hardware (the Flip4's stale Knox admin row, the covered camera, the missing five-minute human test); **§18 on the new `verified-gate` process gate** — what it enforces (label + signed `Verified-sha:` of the current head, last signature, Kimi ignored on a PR with Kimi commits), that it is **not a required check** (measured via branch protection), and what binding it would cost with today's verifier availability; the reviews that arrived before a merge and what the tree still does not do; and the risk-ordered re-run list with this machine's commands — API authorization and session/MFA state first, the Android manifest gate next, and **every earlier tamper PASS now explicitly not evidence** (#200: gate rows need a release-signed APK) |
| [`QA/BRANCH-PRUNE-2026-10-17.md`](QA/BRANCH-PRUNE-2026-10-17.md) | Plan 0.5: every remote branch with the PR that carried it and whether its tip is merged — the list to delete from, once the maintainer gives the go (nothing is deleted by the document) |
| [`QA/DISCUSSION-LOG.md`](QA/DISCUSSION-LOG.md) | The append-only, full-detail dialogue between the lanes: implementation, architecture and verification |
| [`test-guides/OSRA-REVIEW-RESPONSE-2026-09-18.md`](test-guides/OSRA-REVIEW-RESPONSE-2026-09-18.md) | Mapping of an external code review to the fixes that answered it |

## Tester-facing guides

| Document | Contents |
|---|---|
| [`test-guides/README-TESTERS.md`](test-guides/README-TESTERS.md) | What the test release contains and what is deliberately unsupported |
| [`test-guides/INSTALLATION-GUIDE.md`](test-guides/INSTALLATION-GUIDE.md) / [`.html`](test-guides/INSTALLATION-GUIDE.html) | Step-by-step setup for testers (host PC → tunnel → parent → child → checklist) |
| [`test-guides/SHIP-NOTES.md`](test-guides/SHIP-NOTES.md) | Per-feature test recipes for a test session |
| [`test-guides/WORLD-CLASS-CHANGELOG.md`](test-guides/WORLD-CLASS-CHANGELOG.md) | Feature-level changelog for the world-class batch |
| [`test-guides/PUBLISHING-READINESS.md`](test-guides/PUBLISHING-READINESS.md) | What is still required before a store release, who owns each row, and the verification a release cites |
| [`test-guides/IOS-CI-TESTING.md`](test-guides/IOS-CI-TESTING.md) | How the headless iOS CI works and how to run it locally on a Mac |
| [`test-guides/CHROMEBOOK-KINDLE-PATH.md`](test-guides/CHROMEBOOK-KINDLE-PATH.md) | Roadmap for the Chromebook/Kindle paths |
| [`../apps/child-ios/QA-IOS.md`](../apps/child-ios/QA-IOS.md) | iOS status, limitations and what still requires a Mac |
| [`../apps/child-ios/MacAgent/README.md`](../apps/child-ios/MacAgent/README.md) | The Mac's background agent (5.9 step ii): what it does, its commands, and the test-Mac rows |
| [`QA/swap-test-2026-11-24.md`](QA/swap-test-2026-11-24.md) | Plain-language numbered walkthrough for Karim's Tue 24 Nov 2026 swapped-role live test (Flip4 parent, iPhone child 1, Android child 2; #1024) |

## Conventions

- **Dates in filenames** mark point-in-time records (audits, reports, changelogs). They are not
  updated in place; a later state gets a new file, and the old one stays as history.
- **Every claim of the form "fixed" or "verified"** states where it was verified and what was *not*
  verified. An unqualified claim in these docs is a documentation bug — please report it.
- **Open questions are recorded, not hidden**: probe targets in `QA/ANTIGRAVITY-INBOX.md`, gaps in the
  audits, and unresolved decisions in the changelog's "verification state" notes.
- **`AGENTS.md` §1 is the live role split.** Where an older document, or a dated section of one,
  describes the split differently, `AGENTS.md` wins and the older text stays as history.
- **No merge without a verifier's word.** The development lane owns `main` and merges, but only work —
  its own included — that the testing lane has verified; the merge cites the run (`AGENTS.md` §1 and
  §6.5). A merge that cites nothing is a process bug, not a shortcut.
