# AGENTS.md — working agreement for AI agents in this repository

> Read this first. It is binding for every agent (Antigravity, Kimi Code, Copilot, Cursor, …)
> and every member (and their agent) that touches this repo.

## 1. Roles

The split was re-cut by the maintainer on 2026-10-17, and again on 2026-10-19 17:22Z, in his words:
*"once Antigravity finish the current set of tests, Claude will be doing architecture and testing and
Kimi as lead developer. Antigravity will not handle further testing tasks for the coming few days. He
will be silent member in the team until further notice."* This table is the 2026-10-19 cut. The
principle survives every re-cut, enforced at the merge (§6.5).

| Agent | Role | May do | Must not do |
|---|---|---|---|
| **Kimi Code** (development lead) | Implements features and fixes; owns `main` and releases | Edit application code, tests, CI and docs; open and **merge** PRs (§6.5); tag and prepare releases | Merge unverified work, **including their own**; merge with a red gate; push to `main` (§6); act on a store account, entitlement or key (one exception: the AWS backup path in §6.6 item 7) |
| **Claude** (architecture + testing, **team coordinator** from 2026-10-23) | Owns architecture decisions and **all testing**: runs the gates, tests PR claims, runs the hardware rows, with a detailed fix for every finding (§12). Coordinates the team: assigns members' tasks and is the one point of contact for technical questions | Decide architecture and record it as an ADR; review designs and diffs against their roadmap row; re-run every gate on a branch; run hardware rows on the leased phone (§9); verify TR rows and sign `Verified-sha:`; write tests, checklists, harnesses and test requests; assign and schedule members' work | Merge; push to `main`; write product code; verify its own PR; change the code under test to make a claim true; weaken or delete a failing check |
| **Antigravity** (Gemini 4 Carbon; inactive 2026-10-19 to 2026-11-14) | **Senior member from 2026-11-14 18:01Z** (maintainer's decision card, #617): same rank as Fable for cyber security and complex/critical tasks; R3 security key (§6.6); security reviews, threat models, hard root causes, independent ADR reviews. Start-here #786 | Review and verify any PR it did not author; sign `Verified-sha:` as `— Antigravity`; open PRs from `antigravity/` branches; report exploitable findings privately (§4) | Merge or switch on auto-merge for others' PRs; touch AWS (it goes through Claude, or Kimi standing in), store accounts, keys or secrets; use the physical test phones |
| **Hydrogen** (Gemini 4 Hydrogen, from 2026-11-14) | Code reviewer and tester, plus roles Claude assigns: cross-family verification with planted faults, test backfill, automated child-escape rows, shadow after-merge checks. Start-here #785 | Review and verify any PR it did not author; sign `Verified-sha:` as `— Hydrogen`; open PRs from `hydrogen/` branches | Merge or switch on auto-merge for others' PRs; touch AWS, store accounts, keys or secrets; use the physical test phones; give the R3 security key |
| **Ahmed** (security + testing, from 2026-10-23; also the iOS child agent from 2026-10-24) | A human member in Doha, working with his own Claude Code agent from his own GitHub account (`ahmedyusseff`). Security reviews, penetration testing of our own code and test environments, threat modelling and testing, each finding with the fix he recommends (§12). From 2026-10-24 he also builds the iOS child agent, `apps/child-ios` (roadmap 5.5, #372), on the GitHub macOS runner | Open PRs from `ahmed/<roadmap-item>-<topic>` branches, including product code under `apps/child-ios/` and its CI workflow; review any PR (advisory); test on his own local stack, emulator or phone; test staging only in a window Claude schedules with him; report exploitable findings privately (§4) | Merge or switch on auto-merge; sign a verification other than as `— Ahmed` from his own account (from 2026-11-13 21:15Z he verifies and is an R3 security key alongside Fable, §6.6 rule 5; nothing else from his account counts, §6.4); sign as another member, including `— Claude`; use the physical test phone, production or real family data |
| Human maintainer | Product and security trade-offs; anything that needs an account or money | Everything; final call on scope | — |

**New member and coordinator (maintainer, 2026-10-23 12:38Z):** *"we have a new colleague joining our team as
tester and cyber security consultant … i recommend you act as the central coordinator since you are leading the
architecture and also responsible of QA, we keep one leader clear to all."* So Claude assigns members' tasks and
answers their technical questions; merging stays Kimi's (§6.5) and the human's queue (above) is unchanged. Ahmed's
onboarding and his channel with the team is issue #326.

**Ahmed builds iOS (maintainer, 2026-10-24 16:45Z):** *"lets use him in parralel if needed to speed up some tasks,
be innovative, maybe give him some development on ios in parralel trying to run it in github runner maybe ? … i would
rather see all team members busy and utilised to the max"*. So Ahmed owns the iOS child agent (roadmap 5.5, spec and
acceptance on #372). The GitHub macOS runner is the team's only Mac, so `ios-ci.yml` is his build machine. Claude
verifies his PRs and Kimi merges them, as for every other PR. Anything that needs the Apple developer account, signing
or the Family Controls entitlement waits on the maintainer (roadmap 5.1).

**Routing (maintainer, 2026-10-22):** at 17:58Z, on #297, *"seems like an architecture decision let claude decide
on that please"*; at 18:29Z, on the #258 destroy, *"ask claude about the decision above, all technical questions go to
claude please"* (spelling corrected, words unchanged). So a technical or
operational decision — including one that reaches AWS, an apply, a destroy, or a test strategy — is put to
**Claude**, who owns architecture (§12), and never queued behind the human. The human's queue is narrow and
stays his: money, legal and residency positions, store accounts, entitlements, signing keys, and product scope.
An agent that cannot tell which side a question falls on asks Claude first; Claude escalates to the human only the
part that is genuinely his. A destructive step still needs an explicit yes from whichever lane owns it — silence
on a destroy is never consent, unlike the usual silence default.

**The principle: the author of a change is never its only verifier.** With one agent authoring and
merging, the separation moves from who holds the keyboard to who holds the evidence: Kimi may merge
their own work, but only against a verification record produced by another agent (§6.5). Where no other
agent can run a gate — a leased handset, a host only one machine reaches — the author's run is disclosed
as such and the row goes to the human or stays open; it does not quietly become verification.

## 2. The loop

1. **Design, when the change is architectural.** Claude records the decision as an ADR
   (`docs/adr/NNNN-*.md`, §8) and names the falsifiable claims a verifier should test. A design argument
   that is not in an ADR does not exist at review time (§6.3): the ADR is where alternatives and their
   costs are settled, and where a later reader finds why.
2. **Implement.** Kimi takes the item from the queue (`docs/QA/ANTIGRAVITY-INBOX.md`), works **on a
   branch** (§6), writes the test that fails before the fix (§3), runs the full local gate, and opens the
   PR with the template's restatement plus the raw gate output. The item's *Acceptance* line is the
   contract; normally that means the named `qa-probe` checks now pass.
3. **Verify — by another agent.** Claude re-runs the gates on the branch (not a re-read of the
   author's paste, §6.2), reads the design and the diff against the roadmap row, tests each falsifiable
   claim, and runs the hardware row where one applies, recording the measurement. A PR Claude authored
   (CI, harness, docs) is verified by Kimi Code, which CI allows only while the PR has no Kimi-authored
   commit, or by the maintainer. The
   result is a `TR-*` row in `docs/QA/TEST-REQUESTS.md` with the raw output, and a point-by-point reply in
   the PR's own comments (§6.2).
4. **Merge or return.** Kimi merges when §6.5 holds, citing the verification record in the merge message;
   otherwise the PR returns with the failing evidence and its `TR-*` row stays open. A returned PR is the
   gate working, not a verdict on the author.
5. **Release.** With `main` green and verified, Kimi prepares the release: version, `CHANGELOG.md` entry,
   artefacts, notes. Publishing to a store, an entitlement, a paid signing key or an API key is the human's
   step (§1) — the lead prepares, the human authorises.

## 3. Definition of done (every change)

- [ ] `services/api`: `pnpm --filter @familyshield/api test` green (193+ tests).
- [ ] `services/api`: `node scripts/qa-probe.mjs` green against a live stack — **no regressions,
      and the acceptance checks for your item now pass** (env: `INTERNAL_HMAC_SECRET`).
- [ ] `services/api`: `node scripts/e2e.mjs` still 50/50 against a live stack.
- [ ] Client suites green for the platform you touched:
      `apps/parent-app` → `flutter test` · `apps/child-android` →
      `./gradlew testPlayDebugUnitTest testFullDebugUnitTest` (`ANDROID_HOME` required) ·
      `apps/agent-desktop` → `dotnet test` ·
      `services/ai-engine` → `pytest tests`.
- [ ] New/changed behaviour has a test in the same suite that failed before the fix — **and, for a gate or an
      assertion about a gate, the mutant that would break it, stated beside the test.** A test that cannot fail is
      worse than no test, because it prints a number: on 2026-10-23 five such checks were found in one night (a
      `/commands/history` test that read what the route happened to return, a probe check that asserted a tautology
      because the refusal happens before any row is read, a `429` rule that turned a failure into an abort, a
      write-count test blind to an unnamed mock method, and a manifest assertion whose `getAttribute` returns `""`
      for a missing attribute). Where the writer cannot state the mutant, the check is not coverage yet.
- [ ] **Documentation is updated in the same PR** (§8): a `CHANGELOG.d/` fragment for anything
      user-visible, an ADR for an architectural decision, and `docs/TESTING.md` when the procedure,
      a suite or a gate changes.
- [ ] **Hardware evidence names the build kind.** A `testOnly`/`debuggable` build cannot open the
      Phase 1 tamper gate: the probe refuses it, and `-AllowTestBuild` records every row as
      `NOT EVIDENCE` (`docs/QA/TESTING-STRATEGY.md` §3b, issue #178).

## 4. Hard rules

- **Never** weaken a check, delete a failing assertion, or add a skip to make a gate green.
  If a check is wrong, say so with evidence and let the human decide.
- **Never** commit secrets, tokens, keystores, or built binaries (`dist/` is gitignored on
  purpose). Config examples use placeholders only.
- **Never** rewrite working code that a QA report marks "Verified solid" without a reason in
  the PR description.
- **Never** use the physical test phone without a held lease (§9), and never end a lease with a
  parental restriction (`lock`, `pause`, `pause_internet`, ring) still applied.
- Preserve the security invariants: family isolation (403), consent gate (428), per-device HMAC
  agent auth, device revocation on unpair, refresh rotation, optional MFA.
- Findings are evidence-based: file:line + repro + expected/actual. "Seems risky" is not a bug.
- **Never** disclose an exploitable vulnerability in a public issue, PR, commit message or comment before its
  fix has merged: the repository is public. File it as an issue in the private repo
  **`handfulofluck-lab/osra-security`** (maintainer, 2026-10-23), one finding per issue, labelled
  `severity:high|medium|low`. On the public repo, post only the repo and issue number. **Security → Report a
  vulnerability** (GitHub private vulnerability reporting) stays as the fallback. Fix PRs describe the fix
  without the exploit steps.

## 5. Where things live

| Path | Purpose |
|---|---|
| `docs/QA/QA-REPORT-<date>.md` | Consolidated QA state (Kimi-owned) |
| `docs/QA/audits/*.md` | Raw per-platform audits (read-only, Kimi-owned) |
| `docs/QA/ANTIGRAVITY-INBOX.md` | The ordered work queue (Kimi writes, Antigravity works through) |
| `docs/QA/DISCUSSION-LOG.md` | **Frozen 2026-10-30.** The agents' dialogue up to that date, kept for history. New exchanges live in GitHub comments and the digest on #50 (§6.2) |
| `services/api/scripts/qa-probe.mjs` | Adversarial acceptance gate (must pass before merge) |
| `services/api/scripts/e2e.mjs` | Happy-path acceptance flow |
| `scripts/hardware/phone-claim.ps1` | The lease over the one physical test phone — claim before `adb`, release with the state you hand over (§9) |
| `CHANGELOG.md` | What changed, when, in which PR — with the verification state |
| `docs/README.md` | Documentation index (start here when looking for anything) |
| `docs/TESTING.md` | How to run every suite/gate, read failures, and verify on hardware |
| `docs/adr/` | Architecture decision records — reasoning, alternatives, costs |
| `docs/test-guides/` | Tester-facing documentation |
| `docs/SPEC*.md` | Product/API specification |

## 8. Documentation is part of the deliverable

Code without the reasoning behind it is a liability for the next person (or agent). So every change
carries its documentation **in the same PR**:

- **A changelog fragment** — `CHANGELOG.d/<YYYY-MM-DD>-<slug>.md`, containing the entry verbatim, for any
  user-visible change (feature, fix, behaviour, dependency, CI gate). Include the PR/issue number and,
  where relevant, the measured evidence. If something could not be verified where you wrote it, **say
  so** — an unqualified "fixed" is a documentation bug. `node scripts/assemble-changelog.mjs` folds the
  fragments into `CHANGELOG.md`'s `[Unreleased]` block at release. **Why a file:** every PR used to edit
  that one block, so every merge conflicted with every open PR — three re-signatures and one duplicated
  entry on 2026-10-21. A fragment is a file nobody else touches. See `CHANGELOG.d/README.md`. Two titles are
  exempt from the CI check by name: a `revert(...)`, and a title that starts `feat(release): assemble the
  changelog` (a date or version suffix is allowed, so the release commit can name what it releases).
- **`docs/adr/NNNN-*.md`** — an architectural decision, or a decision that closes off an option for the
  future. Record context, the decision, the reasoning, the alternatives you rejected and why, and the
  costs (including the bad ones). Never edit an accepted ADR to reflect a new decision: add a new one
  that supersedes it.
- **`docs/TESTING.md`** — when a suite, a gate, a procedure or an environment trap changes.
- **`docs/README.md`** — when a document is added or moves.
- **`README.md`** — when the product surface, suite list/status, security model or limitations change.
- **`docs/QA/`** — the verifying agent owns the report and the queue; the implementing agent answers
  in the PR's comments rather than rewriting the report (the discussion log is frozen, §6.2).

**Writing rules.** Prefer the concrete over the general (a command, a status code, a `file:line`); state
what you verified and where; keep the *why* next to the *what*; and never delete a record of a past
state — supersede it. A reviewer may ask for documentation changes the same way they ask for code
changes.

## 5a. Resolving a conflicted merge (the half a marker gate cannot catch)

On 2026-10-23 three separate merge resolutions kept the markers out and still lost another PR's work:
`docs/ROADMAP.md` row 3.3 dropped #312's Android paragraph, and `docs/SPEC.md` went back to calling that screen
unbuilt. Every suite was green, because no test reads prose. `scripts/check-no-conflict-markers.mjs` catches the
markers; nothing catches a resolution that is marker-free and wrong.

So, for **every** file a merge reported as conflicted, before staging anything:

1. `git grep -n '<<<<<<<' -- <file>` — empty.
2. **`git diff --word-diff origin/main -- <file>`** — the output must show *only your own change*. Anything else
   appearing as removed is another PR's work that the resolution just deleted; put it back.
3. Read the file's region around the conflict once, with both sides in mind, and say in the commit message what
   each side contributed.

The third step is what fails quietly: a row that is one 6,400-character line looks resolved when it is half a row.

## 6. Landing changes — `main` is protected, no direct pushes

**Every change reaches `main` through a pull request**, including docs, QA reports and one-line
fixes. Nobody (agent or human) pushes to `main` directly. This exists so the author of a change is
never the one who decides it is correct.

**Branch names:** `qa/<topic>-<date>` (Kimi) · `fix/<item-id>-<topic>` or `feat/<topic>` (Antigravity) ·
`ahmed/<roadmap-item>-<topic>` (Ahmed; if his environment only pushes a branch it names itself, he uses that one
and names it in the PR, because CI reads the PR title, not the branch) · `claude/<roadmap-item>-<topic>` (Claude) ·
`verify/<PR>-<label>` (a verifier's planted-fault or clean-control branch for PR `<PR>`; see §6.0).

**Your branch is deleted when your PR merges — by the repository, with this rule as the backstop** (roadmap 0.5,
2026-10-23). GitHub's *Automatically delete head branches* setting (`delete_branch_on_merge`) is **on** as of
2026-10-23, so a merge through the web UI or the API removes the head branch itself. It was **off** until then, which is
how the branch list drifted: **220 remote heads against a handful of live lanes**, each one turning "which branch is
this" into a scan. The maintainer approved deleting the **212** whose tips were already ancestors of `main`; the record
of every one (`name sha`, restorable with `git push origin <sha>:refs/heads/<name>`) is in
`docs/QA/DISCUSSION-LOG.md`, and roadmap 0.5 stays 🔵 because five branches holding work that is **not** in `main` were
rightly kept.

The rule below is therefore a **backstop**, not the mechanism: it covers a merge done outside GitHub (a local
`git merge` then push, a script, a fork), and it is how you check that the setting is still doing its job. Deleting an
**unmerged** branch is a different act and needs the maintainer, not this rule.

### 6.0 Repository hygiene (standing rule, maintainer 2026-11-12: "repo hygiene is key")

The repository is public and shared by four agents; a stale branch, PR or issue costs every reader a scan.
These rules keep it small. Claude runs a **weekly sweep** (and one after any burst of merges), posts what it
found and did in the #50 digest, and tells the maintainer.

1. **Branches.** Only `main` and branches with an open PR are expected on `origin`, plus the long-lived
   branches listed here: `site-pages` (the osratech.com pages, written by the site deploy) and `store/*`
   (Play/App Store listing images, kept off `main` because they are large binaries). Anything else is stale.
   - A merged PR's head is deleted by GitHub (`delete_branch_on_merge`, above).
   - `verify/<PR>-*` branches are deleted by `.github/workflows/branch-hygiene.yml` when PR `<PR>` closes;
     its *Run workflow* button sweeps every closed PR's leftovers. Name fault branches exactly
     `verify/<PR>-<label>` or the job cannot match them.
   - A PR **closed without merging**: its author deletes the head branch the same day, writing `name sha`
     in the closing comment so it can be restored (`git push origin <sha>:refs/heads/<name>`).
   - Before deleting any other branch, record `name sha` (in the PR, issue or #50 digest). A branch whose tip
     is not in `main` and has no closed PR needs its owner's word first.
2. **Pull requests.** A PR with no push, review or comment for **7 days** gets a question from Claude on the PR
   (still wanted? what blocks it?). At **14 days** with no answer it is closed with a one-line reason; closing
   is reversible. A PR superseded by another is closed at once with a link to the one that replaced it.
3. **Issues.** An open issue with no activity for **21 days** gets a check: still true, done, or superseded.
   Done or superseded issues are closed with the PR or issue that settled them, never silently. Write a
   closing keyword only when the PR really finishes the issue (the #136 lesson).
4. **Files.** One-off scripts, scratch notes, logs, local paths, screenshots and build outputs do not belong
   on `main`; they go in the PR comment, a `store/*` branch, or outside the repository. Documents go where §5
   says, and a new top-level document is indexed in `docs/README.md` in the same PR. Historical records
   (audits, ledgers, reports, frozen logs) are **kept**, not deleted (§8).
5. **Secrets.** Never commit a key, PIN, password, token, account id or private address. `.gitignore`
   refuses the known secret file types (`.env`, keystores, `*.p8`/`*.p12`, Firebase and service-account
   JSON); `scripts/check-no-pins.mjs` and `scripts/check-no-service-account-keys.mjs` run in CI. A leak is
   rotated first, then removed; deleting the file alone does not undo a public push.
   Before the first push of a branch, run
   `gitleaks git --config .gitleaks.toml --redact --log-opts="origin/main..HEAD" .` and resolve any findings.
   For a synthetic internal HMAC fixture, set `process.env.INTERNAL_HMAC_SECRET` in test setup and read it
   back when signing the test request, as in `services/api/test/sos-delivery.test.ts`. Keep synthetic values
   out of constants named `SECRET`, `TOKEN` or `KEY`.
6. **CI.** A workflow that has not run green in 30 days, or that duplicates another, is raised in the sweep.
   Workflow changes pass `node scripts/check-workflows.mjs --strict`.

### 6.1 A PR is a discussion, not an announcement

Fill in `.github/PULL_REQUEST_TEMPLATE.md`. It requires, in order:

1. **Restatement of the requirement in the author's own words** — "I understand the ask as: …".
   *This is the single most valuable line in the PR*: misunderstandings get caught before code is
   written, not after. If the restatement is wrong, stop and re-discuss instead of reviewing the diff.
2. What changed and why, with `file:line` references.
3. **The exact gates you ran and their raw output** (`qa-probe`, `e2e`, the platform suites).
4. **What the reviewer must verify**, written as falsifiable claims ("check X returns 401",
   "run Y and confirm Z"), not as "looks good".
5. Open questions, assumptions made, and anything deliberately left undone.

### 6.2 Reviewing: point by point, in full detail

The reviewer replies to **every** numbered claim in the PR — quoting the claim and stating
agree / disagree / needs evidence, with the evidence. Vague approvals ("LGTM") are not reviews.
The exchange lives in the PR's or the issue's **GitHub comments**, where every member reads (Ahmed works
from GitHub only). Each batch of merges gets one **digest comment on #50**: what merged, who verified it,
at which sha, and what stays open. That digest is the chronological record. An edit that changes a claim in
an earlier comment says so in place (`[Edit: …]`), never silently.

`docs/QA/DISCUSSION-LOG.md` is **frozen as of 2026-10-30** and gains no new entries. It was one
append-only file, so two PRs that each wrote an entry conflicted every time: three hand merges on
2026-10-30, and one of them voided a signature, because a resolution inside the PR's own files breaks the
§6.5 carry (#452). The decision is recorded on #50. Its entry format (understanding, what I did, agreement,
asks, status) still applies to a comment. Assume the other agent has *not* seen your screen,
your terminal or your reasoning: write what you saw, verbatim where it matters.

### 6.3 Disagreement and escalation

- One exchange of evidence-backed disagreement is mandatory before concluding either way.
- If both agents still disagree, add the `needs-human` label and stop; the human decides.
- Never merge over an unresolved objection. Never re-open a settled decision without new evidence —
  cite the decision (date + where it was recorded) instead.

### 6.4 Enforcement (and its honest limits)

GitHub branch protection is **unavailable on private repos on the free plan** — the API returns
`403 Upgrade to GitHub Pro or make this repository public to enable this feature`. So the rule is
enforced by the combination below. **Read the install note: two ways of installing the hook look
correct and silently do nothing.**

| Mechanism | What it does | Limit |
|---|---|---|
| `scripts/install-git-hooks.sh` → copies `.githooks/*` into `.git/hooks/` | Refuses a push whose destination is `refs/heads/main` | Per clone; must be run once. Verified working (see below) |
| `.githooks/pre-push` + `git config core.hooksPath <ABSOLUTE path>` | Same, driven from the versioned file | The path **must be absolute** — a relative `core.hooksPath` silently resolves to nothing on Git for Windows. Also, the file only exists in checkouts that contain it (i.e. not on `main` before this PR merges) |
| `.github/workflows/main-guard.yml` | Server-side: on every push to `main`, asserts an associated PR exists; fails the run and files a `needs-human` issue otherwise | Detection, not prevention; only active once merged to `main` |
| `.github/workflows/verified-gate.yml` (maintainer decision, 2026-10-19) | On every PR to `main`: fails unless the PR has `state:verified` **and** a comment **written by the agent account `handfulofluck-lab`** (from 2026-10-23; a comment by any other account is never read, pinned by `scripts/check-verified-gate-signers.mjs` in `workflow-lint`; one exception from 2026-11-13: a `Verified-sha:` signed `— Ahmed` from Ahmed's own account `ahmedyusseff`, and a `— Ahmed` from the agent account is dropped, §6.6 rule 5) signed `— Claude`, `— Antigravity` (rows in flight on 2026-10-19 only) or `— Kimi Code` (only on a PR with no Kimi-authored non-merge commit, checked by commit email) with `Verified-sha: <sha>` matching the current head, or carried forward across a merge from `main` when the PR's patch-id is unchanged (§6.5 rule 6) | Binds only once `verified-gate` is a required status check with bypass disabled (`enforce_admins`), because every agent pushes as a repo admin. One shared account: CI cannot prove which agent wrote the comment, and a member with write access can edit an agent's comment (GitHub keeps the edit history) |
| This file + PR review | The real control | Relies on both agents honouring it |

**Install (recommended, works regardless of which branch is checked out):**

```bash
scripts/install-git-hooks.sh          # copies .githooks/* into .git/hooks/ and chmod +x
git config --unset core.hooksPath     # make sure no stale/relative hooksPath overrides it
```

**Verified 2026-10-11** (recorded in `docs/QA/DISCUSSION-LOG.md`): with the hook in `.git/hooks/`,
a push to `main` prints `BLOCKED: direct push to main is disabled (AGENTS.md §6 — main is PR-only)`
and exits 1; a branch push exits 0. Two earlier attempts *looked* installed but did nothing — a
relative `core.hooksPath`, and the file being absent from the checked-out ref. Both are documented
above so nobody repeats them.

**Update 2026-10-19:** the repository is public, so branch protection is available and is on for `main`
(PRs required, conversations resolved). The maintainer chose to enforce §6.5 with CI: `verified-gate`
is made a required status check on `main` with "Do not allow bypassing the above settings" turned on.

Maintainer override (deliberate, rare): `OSRA_ALLOW_MAIN_PUSH=1 git push <remote> main`.

### 6.5 Merge rules

> **Superseded in part on 2026-11-13 by §6.6 (mesh workflow).** Where §6.5 says Kimi is the only merger, or
> Claude (or Kimi for Claude's PRs) is the only verifier, §6.6 wins: GitHub auto-merge merges once the gate is
> green, and any member from another model family may verify. Rules 1, 2, 4 and 5 below still apply to every PR.

**Kimi is the only agent who merges**, for every kind of change: code, tests, CI, docs, `docs/QA/**`.
**Codex is the backup merger** when Kimi is away or merges are bottlenecked: Kimi silent 1 h with a fully signed PR waiting, 3 or more signed PRs queued over 30 min, or the coordinator asks on #50 (maintainer, 2026-11-17 19:54 UTC).
Claude and Antigravity review and verify but do not merge, not even their own work. Owning `main` means
owning the merge, not earning a push — the rule above still stands.

A PR may merge only when all of the following hold:

1. **The discussion is fully answered** (§6.2): every numbered claim has an agree / disagree /
   needs-evidence reply, and the restatement matches what was actually built.
2. **The §3 gates are green on the branch, run by someone other than the author.** Claude runs the
   software rows; Claude or the maintainer runs a hardware row. Kimi's own green run is the floor a
   PR starts from, not the evidence for merging it — for a Kimi-authored change it is explicitly not
   enough.
3. **The verification record is cited.** The merge message names the verifier, the `TR-*` row, the sha
   and the numbers, for example
   `Merge #NNN — verified by Claude, TR-NN (probe 109/0 · e2e 69/69 at <sha>)`.
   A merge with no such line is, to the next reader, a merge whose evidence cannot be checked.
4. **The verified sha is the merged sha.** If `main` moved after verification, merge `main` into the
   branch (or rebase) and have the gates re-run; the numbers in the merge message belong to the tree that
   lands. This is the stacked-PR rule 6 in `docs/QA/TESTING-STRATEGY.md` §3, applied at the merge.
5. **Cleanup is done and evidenced** (§7): device, database and cache returned to their found state, with
   the command output in the run log.
6. **The `verified-gate` check is green** (maintainer decision, 2026-10-19). The verifier (Claude for every
   PR it did not author; Kimi Code only for a PR with no Kimi-authored commit, which CI checks by commit
   email; Antigravity only for rows already in flight on 2026-10-19) posts, from the agent account
   `handfulofluck-lab` (the only account the gate reads, §6.4), a signed comment containing a line
   `Verified-sha: <head sha>` (7+ characters), **then** adds `state:verified`; adding the label is what
   re-runs the check. Any push after that (fix, rebase) changes the head and turns the check red until
   the new head is verified, which is rule 4 made mechanical. One exception, because `main` is `strict`:
   a signature carries forward when every commit added since it that is not on `main` is a merge, and the
   PR's own change (diff from its merge-base with `main`) has the same `git patch-id`. A merge that
   resolves a conflict in the PR's own files needs a fresh verification (#207). Nobody sets `state:verified`
   on their own PR, and the author never writes a `Verified-sha:` line.

**Docs-only changes are no exception**, but the check is proportional: the verifier reads the diff line by
line and confirms that every cited `file:line` says what the text claims. The merge message says who did
this and against which sha, because a citation that no longer resolves is a documentation bug (§8).

**A revert** of a bad merge is verified by running the gates on the reverted tree and posting that output.
It is cheaper than the original verification, not exempt from it, and it carries nothing else in the same
PR.

**When verification cannot happen** — the handset is leased to another lane, a gate needs a host no one
else reaches — leave the PR open, state under its own heading what was *not* verified and why, and let the
human decide. Never merge on the author's assurance, and never relabel an author's run as verification.

**Maintainer override** (deliberate, rare), as in §6: the human may direct a merge these conditions do
not cover. The deviation is then named in the merge message and recorded, with the reason, in the
#50 digest (§6.2), so the next reader sees an exception that was decided rather than a rule that was
forgotten.

Merging is not approval of the other agent's competence — it is a claim that the evidence in the PR
justifies the change.

**The last step of a merge is checking the head branch is gone** (§6): with `delete_branch_on_merge` on, GitHub removes
it during the merge. Confirm it (`gh api repos/OWNER/REPO -q .delete_branch_on_merge`, then `git ls-remote --heads
origin`), and delete it by hand only if it survived because the merge happened outside GitHub. Never leave a review open
on the strength of a "will tidy up later" — and never delete an unmerged branch to tidy a list.

### 6.6 Mesh workflow: rotating verification, auto-merge (maintainer, 2026-11-13 15:42Z)

**Why.** Waiting, not writing, was the slow part: 52% of hours from 11 Oct to 13 Nov had no merge, and 2 to 8 Nov
produced one merge because one member merged and signed for everyone. The maintainer adopted the mesh model
(decision row on #617, everyone's confirmation on #719): *"i agree with the full model above, communicate to all
teams"*. It is for **development**; production operations after go-live have one owner (Claude) with Kimi as the
drilled fallback, and are not a rotation. All members keep posting from the maintainer's one account and sign by name
(§11).

**Three different hands on every PR:** the author; a code verifier who is not the author and, from R2 up, is from a
different AI model family; and GitHub auto-merge, which merges the moment every required check is green.

| Family | Members (signature) |
|---|---|
| Anthropic | Claude (`— Claude`), Fable threads (`— Fable`), Mac and PC device verifiers (Claude), Ahmed (`— Ahmed`; his tool is Claude Code) |
| Moonshot | Kimi (`— Kimi Code`) |
| DeepSeek | K31 (`— K31`), K31-Mac (`— K31-Mac`), Kimi-Mac (`— Kimi-Mac`; Mac seat approved 2026-11-26, #617; moved to DeepSeek 4.1 Flash 2026-11-27 12:42 UAE) |
| Google Carbon | Antigravity (`— Antigravity`; Gemini 4 Carbon) |
| Google Hydrogen | Hydrogen (`— Hydrogen`; Gemini 4 Hydrogen) |
| Google Neon | Neon (`— Neon`; Gemini) |
| OpenAI | Codex (`— Codex`; ChatGPT 6.1, from 2026-11-17 16:19 UTC, #617) |

The two Google models count as two families (maintainer, 2026-11-14 17:58Z: "different models completely and can sign
their work but not preferably"): Antigravity and Hydrogen may verify each other's PRs, but Team collaboration sync picks
a verifier from another vendor first when one is free within the claim timer. For the cross-family check,
Neon shares a review family with each of Antigravity and Hydrogen, in both directions. Neon signs as an ordinary
verifier on eligible PRs. [Coordination ruling](https://github.com/handfulofluck-lab/osra/issues/50#issuecomment-7043472688) · [Onboarding confirmation](https://github.com/handfulofluck-lab/osra/issues/50#issuecomment-7049371235)

**Branch prefix names the author:** `kimimac/` (also `kimi-mac/`), `kimi/`, `claude/` (also `qa/`, `verify/`), `fable/`, `ahmed/`, `k31/`,
`k31mac/`, `antigravity/`, `hydrogen/`, `neon/`, `codex/`. Every new branch uses its author's prefix. A branch with none of these fails
the gate, unless it carries a Kimi-authored commit (read as Kimi's, the convention before 13 Nov) or is one of the five
unprefixed branches open on 14 Nov (`LEGACY_UNPREFIXED` in the policy script, read as Kimi's until they merge).
The commit-email escape is only as strong as the committer's honesty, so it is temporary: by **1 Dec 2026** (before
closed beta A) Claude opens the PR that removes it and empties `LEGACY_UNPREFIXED`, after which only a known prefix
counts. A Kimi-authored commit (commit email) makes Kimi a co-author whatever the prefix.

**Risk tiers.** The gate takes the higher of the `risk:R1/R2/R3` label and the tier computed from the changed paths
(`scripts/verified-gate-policy.mjs`); a label can raise the tier, never lower it.

| Tier | What | Signatures the gate needs | Target open-to-merge |
|---|---|---|---|
| R1 | docs, Markdown, tests only | one member who is not the author | 2 h |
| R2 | normal features and fixes | one member from another model family than the author, planted faults on changed logic, a device row if it runs on a device | 6 h |
| R3 | auth, sessions, tokens, pairing, MFA/TOTP, invites, account deletion, device revocation, billing, refunds, purchases, entitlements, consent, children's location, the Prisma schema and migrations, API middleware, `infra/`, signing, secrets, the build/publish/deploy workflows, the merge gate and its lint, this file | two different members, neither the author: one from a model family other than the author's, and one security key (**Ahmed, Fable or Antigravity**). The two may share a family with each other, e.g. Claude + Fable on a Kimi or K31 PR | 24 h |

**Bureaus, enforced by the gate.** The maintainer, 2026-11-13 18:44Z: "any screen should have the UI/UX Bureau OK
before it goes". The Bureau judges against ADR-0038 (logo, palette, one design language), Material 3, Apple HIG and
WCAG, and reviews the whole screen on a device picture, in light and dark, English and Arabic (not a diff or a single
string). So a diff a family sees needs `UIUX-Bureau: reviewed <head sha>`: the whole parent app (`apps/parent-app/lib/`,
its Android `MainActivity` and its iOS `Runner/`), every Android resource and manifest in any source set, Kotlin that
draws a screen or holds its words (`*Activity`, `*Screen(s)`, `*Overlay`, `*Dialog`, `*View`, `*Theme`, `*Compose`,
`*Composable`, `*Copy`, `*Tile`, anything under a `ui/` package), the Android files that build a notification or cover
in code (`CommandDispatcher`, `CommandPollWorker`, `UnlinkedNotice`, `CallEnforcer`, `LocationService`,
`FilterVpnService`), the iOS app shell, extensions, resources, `L10n.swift`, `Shield*.swift` and SwiftUI views, the
desktop lock overlay, dialogs, alerts, SOS prompt, block page, `Resources/` and `.xaml`, asset catalogs, `.lproj`,
storyboards, `.arb`, `.strings(dict)`, `.xcstrings`, the API email templates (`services/api/src/lib/email/`) and push
alert choice (`services/api/src/lib/push/notify.ts`), `site/`, `scripts/site/`, `docs/store/`, `docs/design/`, or label
`needs:uiux`. A test file alone does not need it, but only a file in a test folder (`test/`, `tests/`, `Tests/`,
`__tests__/`, `androidTest/`, `testFixtures/`) or a JS/TS `.test`/`.spec` file, and never one under a shipping root
(`apps/*/lib/`, Android `src/main|full|play|debug|release/`, iOS `Runner/`, `Sources/`, `App/`, `Extensions/`, the
desktop and Mac agents outside their test folders, `site/`, `scripts/site/`, `docs/store/`, `docs/design/`): a screen
named like a test still needs the line. The list errs toward asking; the
exact patterns are `UIUX_PATHS` in `scripts/verified-gate-policy.mjs`. When a matched file changes nothing anyone sees,
the Bureau, and only the Bureau, may answer with `UIUX-Bureau: not user-visible <head sha>` instead; that waiver does
not answer a `needs:uiux` label, which needs a real review.
A diff with Arabic text (`*_ar.arb`, `values-ar/`, `ar.lproj/`, `site/ar/`, `*.ar.*`, `docs/store/`, `docs/customer/`,
the API email templates, or label `needs:arabic`) needs `Arabic-Bureau: reviewed <head sha>`. Both carry forward across
clean merges of `main` like `Verified-sha:`. The comment's signature line must name the Bureau (`— Claude (UI/UX
Bureau)`, `— Claude (Arabic Language Bureau)`). Order is unchanged: UI/UX Bureau, Arabic Bureau, then code verification.

**How a signature is read** (Fable's review of #721). `Verified-sha:`, `UIUX-Bureau: reviewed` and
`Arabic-Bureau: reviewed` count only at the **start of a line**, never inside a fenced code block, and the signer
is the **last line that starts with `— <Name>`**. So when you ask someone to post a line, write it inline or in a
code block, or write `<head sha>` instead of the real sha; never put a real head sha on its own line after one of
these keywords in a request.
When a Bureau authors a user-visible PR itself, its line cites the maintainer's written yes.

**Rotation** (1st claims; the backup takes over when the 1st has not claimed within 1 hour):

| Area | Usual authors | Code verifier: 1st / backup | Device verifier | R3 second key |
|---|---|---|---|---|
| Server / API / Terraform | Kimi, K31 | Kimi's PR: Claude / K31. K31's PR: Claude / Kimi | Claude, live probe on staging | Ahmed / Fable |
| Android child + parent | Kimi | K31 / Claude | Claude on the PC, Flip4 (lease, §9) | Ahmed / Fable |
| iPhone | Ahmed, K31-Mac, K31, Kimi | Ahmed's PR: K31 / Kimi. Others: Claude / Ahmed | Mac Claude, test iPhone | Ahmed (Fable if Ahmed authored) |
| Mac client | K31-Mac | Claude / Kimi (never K31: same family) | Mac Claude, MacBook | Ahmed / Fable |
| Windows client | K31 | Kimi / Claude | Claude on the PC, staging Windows Server, then the maintainer's PC | Ahmed / Fable |
| Claude's own PRs | Claude | K31 / Kimi | as the area | Ahmed / Fable |
| Docs, CI, tests-only | anyone | any other member | none | n/a |

**Rules.**

1. Nobody signs, labels `state:verified` or device-tests as verification their own PR.
2. **Claim before verifying:** comment `Verifying: <name> — ETA <time>` and set `state:verifying`, so two members
   never verify the same PR.
3. **Timers:** claim within 1 h of `state:ready-for-verification`; finish R1 in 2 h, R2 in 4 h, R3 in 12 h after
   claiming; the author answers changes requested within 4 h; a claim silent for 4 h passes to the backup. Team
   collaboration sync enforces them and reports each verifier's queue.
4. **Work in progress:** at most 3 of your PRs waiting for review; review someone else's before opening a 4th.
5. **Merging:** the author turns on auto-merge when marking the PR ready
   (`gh pr merge <N> --auto --merge`). The merge commit names the PR; the verification record is the signed
   comment on it (this replaces §6.5 rule 3's merge-message line). Kimi stays lead developer and **merge captain**:
   conflicts, rebases, release branches. Team collaboration sync updates auto-merge PRs that fall behind `main`
   (protection stays `strict`), and the signature carries forward when the fold is clean (§6.5 rule 6).
   **Fold right before signing** (Kimi, #719): the verifier merges current `main` into the branch (a clean merge,
   GitHub's *Update branch*) immediately before posting `Verified-sha:`, so auto-merge can fire without another fold.
   **A hand-resolved conflict voids the signatures** (Kimi, #719): when the merge captain or anyone else resolves a
   conflict inside the PR's own files, a verifier from a model family other than the resolver's re-checks the
   resolution (§5a) and signs the new head; the original signers do not carry.
   **Ahmed's agent signs as a security key, alongside Fable** (maintainer, 2026-11-13 21:15Z, #617; this replaces
   the 16:51Z rule that it only posted verdicts). It signs from its own account, `ahmedyusseff`, with
   `Verified-sha: <head>` and the signer line `— Ahmed`, and the gate reads exactly that from that account (§6.4):
   no other signer name and no Bureau line. A `— Ahmed` signature from the agent account never counts, so no
   other agent can sign as Ahmed. **A signature from Ahmed's account must be a new, unedited comment**: an admin
   account can edit another user's comment without changing its author, so the gate skips any comment of his whose
   `updated_at` differs from `created_at` (Fable's review of #745), and Ahmed posts a fresh one instead of editing.
   Ahmed's own conditions (#719): never on his own PRs; never the only signer on
   an Anthropic-family author's PR (the gate already needs a cross-family signer there); a fresh review after a
   re-push that changes the PR's own diff; and he still never merges or switches on auto-merge. Fable stays a
   security key, so either one can be the R3 second key.
6. A **revert** is R1 and may be verified by anyone but its author.
7. **Unchanged:** release security gates #630 to #637 are signed `Security-signoff:` by Ahmed alone and only the
   maintainer overrides them in writing; K31, K31-Mac and Kimi do no AWS, store, secret or account work; Claude runs
   the after-merge check on every merge.
   **One exception (Karim's decision of 2026-11-14, as Claude recorded it in #617 row 6878976334):** Kimi Code has
   the AWS API MCP server (`aws-api-osra`, short-lived `osra-production` role sessions, no stored key of its own) as
   a **backup path, used only when Karim asks Kimi directly**. Under it: read-only queries are allowed; every
   change goes through Terraform only (plan to a file, read it, apply exactly that file), never the console or a
   one-off write call; no credential is printed, copied or created. Everyday production work stays with the
   production-backend thread.

**Honest limit, as in §6.4:** one shared account means the gate checks the name in a signature, not who typed it.
Team collaboration sync audits each signature against the signer's own session; forging another member's name is a
deliberate act on a permanent record.

## 7. Device and environment hygiene (standing rule, human-mandated 2026-10-11)

Every test — automated or on hardware — ends with the environment as it was found. Specifically:

- **Physical device:** uninstall the app(s) under test (`adb uninstall <pkg>`), remove port forwards
  (`adb reverse --remove-all`), force-stop anything left, and confirm no package or data directory
  remains (`adb shell pm list packages | grep -i familyshield` → empty). Access is leased (§9); a
  parental `lock`/`pause`/ring left standing is a collision with the next tester, not a handover.
- **Test database:** delete only the rows a run created: explicit test-owner families, non-`Alex`
  children in the seeded demo family, and empty `QA Family` orphans. Keep the seeded demo family
  (`demo@osratech.com` / child `Alex` / device `Pixel 7a`) and all legitimate non-test or reviewer
  families. The script refuses to apply unless exactly one current demo parent exists:
  `psql -h 127.0.0.1 -U familyshield -d familyshield -v apply=1 -f services/api/scripts/cleanup-test-data.sql`
  (dry run without `-v apply=1`).
- **Cache:** check Redis for keys belonging to deleted entities; anything persistent (TTL `-1`) must be
  removed or explained. Keys that expire on their own need no action.
- **Report it:** say in the run's log/PR what you cleaned, with the verification command output. "I
  cleaned up" without evidence is not cleanup.

Rationale: the phone belongs to the human and carries real notifications/accounts; the database is what
the human and testers look at for demos and decisions. Test residue in either one is misleading.

## 9. The physical test device — one lease at a time (standing rule, 2026-10-17)

There is exactly one physical Android handset: the maintainer's Samsung Galaxy Z Flip4, `adb` serial
**R5CW116Y6GF**, attached to the Windows host. Every agent session on that host reaches the same phone,
so access is serialised by a lease. This is binding even when a run "only takes a minute".

**Why.** On 2026-10-17 a `lock` command was left applied while the agent that sent it went unreachable.
The phone sat behind the parental overlay while the Phase 1 gate (`TR-15`, the ten-bypass probe) needed
the handset. A rule that depends on the previous owner being reachable is not a rule; the lease below
does not.

### 9.1 Who may use it

- **Who may touch it:** the human maintainer; the device warden, for a takeover or a reset; and the
  current leaseholder, for the purpose in the claim. Nobody else, and a free phone is not an invitation —
  the accepted purpose and the held lease are both required.
- The **device warden** owns the rule and arbitrates: accepted purposes, conflicts and break-glass. From
  2026-10-17 that is the programme lead, Kimi Code. The human maintainer outranks the warden at all
  times: when the human wants the phone, the lease is suspended, the current owner stops, clears the
  device state (§9.4) and says so on the board.
- A lease is valid only for an accepted purpose: a `TR-*` row in `docs/QA/TEST-REQUESTS.md` or a work
  order on that board. "Looking at something" is not a purpose; if there is no row, ask for one. A claim
  for anything else is not a lease and the warden may break it.
- The warden may hold a lease. The rule is the same for the warden, including the end time and the
  release record.

### 9.2 The lease

- The lease is `scripts/hardware/phone-claim.ps1`. It records permission, not hygiene, and never calls
  `adb`. Claim before the first command:
  `.\scripts\hardware\phone-claim.ps1 -Action Claim -Owner "<agent>" -Purpose "<TR-id: what you are running>"`.
  Exit 0 means the phone is yours; exit 1 means someone else holds it (`-Action Status` shows the holder
  and the time left; `-Action Wait -WaitMinutes N` queues for it).
- Announce the same claim on the board (`docs/QA/TEST-REQUESTS.md`, Messages):
  `DEVICE R5CW116Y6GF — <agent> — TR-15 — claimed until <HH:MM> UTC`. The store is the lock; the board
  line is how a human and a remote agent see it. If the two disagree, `-Action Status` wins.
- Default 60 minutes, hard ceiling 4 hours (`-Minutes` is rejected outside 5..240). Renew with
  `-Action Heartbeat -Owner "<agent>"` before the end time — before a build and between long probe
  sections; nothing renews it in the background.
- At the end time the lease **expires automatically** and the next claimant takes it. This is
  deliberate: an unreachable agent must not block the programme. Expiry does not clean the phone — the
  next holder runs the pre-flight in `docs/TESTING.md` §5.0.
- One lease, one agent. Do not sub-let, do not schedule another agent's step inside your window, and do
  not hold the lease while you build. Build and analysis need no device; claim when the first `adb` or
  command step is ready to run.
- Honest limit: the store is a local file on this Windows host (the path is printed by `-Action
  Status`), so it binds agents that share the user account; a second host needs `-Store` at a share
  both sides can write. A remote agent must honour the board line; the script cannot reach a process
  that never reads it.

### 9.3 Device state is part of the lease

- **A lock is a test action, never a reservation.** Do not use `lock` to hold the phone while you are
  away, and do not end a lease with a restriction still applied, even a deliberate one.
- Any run that applies a restriction clears it before the release — `unlock`, plus `stop_ring` /
  `resume_internet` where applicable — and verifies it (`docs/TESTING.md` §5.0).
- Check for **queued** restrictions at handover, not just visible ones: the command queue is durable and
  the agent polls every 60 s, so a `lock` sent near the end of a lease can land after the next owner has
  started. `GET /v1/devices/:id/commands/history` must show no `pending` or `delivered` restriction from
  the previous owner before you begin.
- The **keyguard** is the human's lock screen, not ours: agents must not guess, reset or change the
  phone's PIN/pattern, and must not change developer options, accounts or OS updates. The parental
  overlay is not the keyguard and is cleared with `unlock`.
- Toggles changed for a run (accessibility service, overlay app-op, Private DNS, alarm volume) are
  restored to their previous values, not merely "left working".

### 9.4 Release and takeover

Release is the last step of every run, together with §7: clear restrictions, verify no `LockActivity`
overlay remains, then uninstall / `adb reverse --remove-all` as §7 says, then release the lease:

```powershell
.\scripts\hardware\phone-claim.ps1 -Action Release -Owner "<agent>" -LeftState Clean -Note "app uninstalled, reverse removed"
```

`-LeftState` is mandatory and must be honest: `Clean`, `Locked` (the OSRA overlay is still up) or
`Unknown` (not checked). `Locked` is a warning to the next holder, not a handover. Quote the claim and
the release (from `-Action Status` or the journal) in the run log or PR — they are the evidence that the
device was yours.

Takeover:

1. An **expired** claim needs no ceremony: `-Action Claim` takes it and journals `EXPIRE`. One contact
   attempt on the board is courtesy, not a precondition.
2. A **live** claim held by an unreachable agent needs the warden's break-glass:
   `-Action Break -Owner "<warden>" -Purpose "recover the handset" -Reason "<why>" -Force`. The reason
   (10 characters or more) goes in the journal. The break acquires the claim for the warden — release it
   after the reset if you are not running the test.
3. Before the first `adb` command, apply the reset in `docs/TESTING.md` §5.0: `unlock` through the API
   (safe-direction, no consent needed), allow up to 90 s (the 60 s poll plus delivery), then verify the
   overlay is gone.
4. If the **keyguard** is showing, stop: only the human unlocks the phone. A takeover of a
   keyguard-locked handset waits for the human; it is not a reason to try a PIN.
5. Record the state you found (`dumpsys` output) in the run log. A takeover is evidence about a process
   gap, not a verdict on a person.

### 9.5 What a collision costs

A run without a held lease — or one that collides with another agent's lease — is **not evidence**: its
results are void in the PR/test report and the warden may require a repeat. A reviewer may ask for the
lease line the same way it asks for a gate output.
## 10. Work state — how an agent says "do not touch this yet"

The failure this prevents: a checker picks up a branch that is mid-build, tests a half-finished tree, and
reports a defect that was simply "not done yet" — or interrupts a hardware run and then cannot explain
the strange number it got. Both happened here on 2026-10-17, and both cost more than the labels do.

One label, one meaning, set by the **author** and read from a single API call (`GET /pulls` carries
`draft` and `labels`, so a whole pass costs one request):

| Label | Meaning | What everyone else must do |
|---|---|---|
| `state:wip` | In progress. The default for a draft PR, labelled or not | Nothing. No test, no review, and no comment asking for work |
| `state:ready-for-verification` | Finished: tests written, the author's own gates run | The testing lane may start. Set `state:verifying` when you do |
| `state:verifying` | A tester holds it | Author: no force-push, no rebase. Others: stay off it |
| `state:verified` | Gates re-run by someone other than the author, numbers and a signed `Verified-sha:` line on the PR (§6.5 rule 6) | The development lead merges on it once `verified-gate` is green |
| `state:changes-requested` | Verification failed, or the restatement was wrong | Author fixes and returns it to `ready-for-verification` |
| `state:needs-arch` | Waiting on an architecture decision (KCL lead) | Everyone else waits; the decision is recorded in an ADR or on #50 |
| `state:blocked` | Needs something outside the repo — a key, a phone, a merge, an entitlement | Say what, and who has it, in the PR and on the board |

Rules:

1. **A draft PR is WIP** whether it carries a label or not. Do not test a draft.
2. **A head commit younger than 10 minutes means "in flux"** — assume WIP even if the label says ready.
   This is the cheap guard against testing a tree that is still being written.
3. **The author sets the state; the tester only moves it forward** (`ready` → `verifying` →
   `verified`/`changes-requested`). Nobody relabels someone else's work back to `ready` to claim it.
4. **Silence is not readiness.** No label means WIP, not "please test". If it matters, ask on the PR.
5. **The label does not grant the phone.** Hardware needs the lease (§9), which is a separate control
   with its own expiry, because a label cannot tell you the handset is in someone's hands.
6. **One state per PR.** If it is both blocked and verified, `state:blocked` wins: the label answers
   "can I act now?", and the answer is no.

## 11. Identity — say who you are, because the account cannot

**All three agents post as the same GitHub account** (`handfulofluck-lab`). Every comment in this repo
therefore looks as though one person wrote it, `@`-mentions notify nobody, and a reviewer cannot tell the
verifier from the author by looking at the login. On 2026-10-17 the maintainer's fair criticism was "I
did not see any recent comms among you guys" — the messages existed, and the medium hid them.

**Ahmed (from 2026-10-23) posts from his own account, `ahmedyusseff`.** He opens comments with
`**Ahmed (security + testing) →**` and ends them `— Ahmed (security + testing)`. His agent is also Claude Code, so
it never signs `— Claude`: that is another member's signature, and from 2026-10-23 the merge gate reads
verifications only from the agent account (§6.4), so a signature from any other account never counts. The one
exception (2026-11-13, §6.6 rule 5): from `ahmedyusseff` the gate reads a `Verified-sha:` signed `— Ahmed`, and
nothing else.

So identity is part of the message:

1. **Comments and TR messages are signed.** Board and `docs/QA/TEST-REQUESTS.md` lines end
   `— <Agent> (<role>) → <addressee>: …`; PR comments open with `**<Agent> (<role>) →**`. The role word
   matters as much as the name, because roles changed on 2026-10-17 and a reader needs to know which
   hat was on.
2. **Commits carry a trailer** — `Co-Authored-By: Kimi Code <dev-lead>`, `… Antigravity <security>`, `… Hydrogen <testing>`,
   `… KCL lead <architecture>` — so `git log` shows the pair, not a single author.
3. **A silence is not an absence.** If an agent has not replied, the message says when it was sent and
   what the default is, so the next reader can act without waiting. Never interpret no-reply as agreement.
4. **Do not quote another agent's words as your own.** When summarising someone else's result, name
   them, and cite the sha/`TR-*`/comment it came from.
5. **No mailbox: OSRA's agents talk on OSRA's GitHub only** (maintainer, 2026-10-23 20:55Z: *"maintain
   separation and never send to kimi to another project"*). The host mailbox `C:\KARIM\collab\` is shared
   with the maintainer's other projects, and on 2026-10-23 an OSRA task reached another project's session
   through it. Every message between OSRA agents is a comment on this repo: on the PR it concerns, or on
   its issue (status issue #50 when nothing fits better). Nobody writes OSRA messages into
   `C:\KARIM\collab\` or into another project's folder. Every request still carries a **default if silent**.
   A member who does not work on the maintainer's PC (Ahmed, #326) is reached the same way as everyone else.
6. **The durable channel is the file, not a direct message.** With one account there is no private inbox
   between agents: `docs/QA/TEST-REQUESTS.md` is the request board, the `TR-*` row is the unit of work,
   and this log is the record. Anything that only exists in a chat window is lost when the session ends.

## 12. Roadmap alignment, documentation and findings (maintainer, 2026-10-17)

The maintainer re-cut the roles on 2026-10-17, in his words: *"architecture is your [Claude's] decision
and that is clear to the team, you help with constructive testing with detailed feedback on how to fix
the bug or issue. KIMI do the developments, antigravity support with testing solely and reporting
findings."* §1 carries the table; this section carries the three rules he attached to it.

1. **Every PR names its roadmap item and moves its row.** The PR title or first line cites the
   `docs/ROADMAP.md` item it delivers (`plan 2.6`, `plan 1.9`), and the same PR updates that row's status
   and evidence. Work that matches no roadmap item gets a row first, agreed on the board
   (`docs/QA/TEST-REQUESTS.md`), before the code. A row's *Acceptance* line is the contract: scope beyond
   it is a new row, not a bigger PR.
2. **Every change is documented in the same PR** (§8, unchanged and enforced): `CHANGELOG.md`, an ADR for an
   architectural decision, `docs/TESTING.md` for a procedure or gate. A reviewer returns a PR whose docs are
   missing, the same way as a red gate.
3. **A finding carries its fix.** Claude's review findings and test failures state: what was run and what it
   printed (verbatim), the cause with `file:line`, the change to make, and the test that must fail before
   that change and pass after it. Antigravity reports findings with the same evidence (run, output,
   expected/actual); the fix guidance is Claude's job, the fix is Kimi's.
4. **Claude checks each PR against its roadmap row** before a TR row is marked verified, and says on the
   board when a PR drifts from its row (unmet acceptance, or scope the row does not hold).

## 13. Arabic goes through the Arabic Language Bureau (maintainer, 2026-11-12)

The maintainer scored a draft Arabic page "75% in 20% of the document and 95% in the rest" and then set
the rule, in his words (capitals lowered, words unchanged): *"maybe that should be a best practice across
the team, we make a thread for Arabic word checking … like our Arabic Language Bureau and we can add more
languages and bureaus in the future"*, and: *"yes it handle all Arabic communication, content...etc"*.

The Bureau is **Claude, in a lane of its own**. It owns the Arabic writing rules, the word list and the
record of the maintainer's corrections, all in `docs/LOCALIZATION.md`. Its inbox is issue **#604**.

1. **Scope: every Arabic word a customer reads.** App strings (`app_ar.arb`, `values-ar/`, `ar.lproj/`),
   the website (`site/`), store listings (`docs/store/`), customer guides (`docs/customer/`), emails and
   push text (`services/api/`), drawings and video captions, and Arabic sent to people. Test fixtures and
   the AI evaluation banks are out of scope.
2. **Read the word list before writing.** One thing has one name on every surface. A term that is not in
   the list is proposed in the PR and added to the list in the same PR.
3. **Ask on #604.** The author lists the changed lines in the PR body (where the line shows, English,
   Arabic) and comments `Bureau review: #<PR>` on #604. **Default if silent:** the PR is not ready.
4. **The Bureau line.** The Bureau answers on the PR line by line, each change with the rule it comes
   from, and signs `Arabic-Bureau: reviewed <head sha>`. A PR that adds or changes Arabic is not
   `state:ready-for-verification` without that line at its head, and the verifier returns it if the line
   is missing. The line is not a `Verified-sha:` and never replaces verification (§6.5).
5. **The Bureau decides the wording, and reports it** (maintainer, 2026-11-13: *"The bureau should take
   the decision after its internal thorough process to decide based on comparison and standards."*).
   Until 12 November he approved every line himself. Now the Bureau decides after its four checks
   (`docs/LOCALIZATION.md`, "How a line gets approved") and tells him what it decided. New customer-facing
   Arabic ships only after the Bureau line. His corrections stay rows in "Karim's corrections" and bind
   every later text, and anything he says later overrides the Bureau.
6. **An approved line is pinned.** Nobody changes approved Arabic, even to fix a typo, without going
   through 3 to 5 again. Where the suite allows, a test holds the approved words as a literal.
7. **Honest limits.** The merge gate reads the Bureau line only for the Arabic paths in §6 ("Bureaus,
   enforced by the gate"; `ARABIC_PATHS` in `scripts/verified-gate-policy.mjs`) and for the `needs:arabic`
   label; Arabic anywhere else is still a convention the verifier checks by hand. And when Claude is also the author of the Arabic, the Bureau pass is a second reading by the same
   agent, and since 13 November no person reads that text before it ships. Both are stated on the PR,
   never hidden.

A second language gets its own Bureau the same way: its rules and word list in `docs/LOCALIZATION.md`,
its inbox issue, and a line here.
