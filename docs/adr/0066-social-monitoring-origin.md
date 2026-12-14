# ADR-0066 — Server-owned origin for the social monitoring choices

- **Status** — Proposed by Claude on 14 December 2026 for [#1899](https://github.com/handfulofluck-lab/osra/issues/1899). [Lead decision](https://github.com/handfulofluck-lab/osra/issues/1899#issuecomment-7701448485) (Codex) and [boundary review](https://github.com/handfulofluck-lab/osra/issues/1899#issuecomment-7704689477). Fail-first fixtures: draft [#1904](https://github.com/handfulofluck-lab/osra/pull/1904). The schema and route change needs Ahmed's R3 before merge.
- **Related** — [#1142](https://github.com/handfulofluck-lab/osra/issues/1142) (every new child stores all canonical app keys ON), [#1882](https://github.com/handfulofluck-lab/osra/pull/1882) (`in_app_search` ON for new children only), decision 14 A (setup offers the apps pre-ticked, and does not force an uninstalled X), [ADR-0065](0065-android-search-in-both-editions.md).

## Context

Parent setup preselects the monitored apps from the child's installed-apps report. It must preselect only when the stored `socialMonitoring` map is still the server's initial value. Once a parent has saved a choice, that choice must stay. Today the Parent guesses this from the map's shape (`setup_monitoring_screen.dart:113-129`: all true and covering a catalog). The server's real new-child map adds SMS and `in_app_search`, leaves out Facebook and Facebook Lite, and can have search off. So the guess fails, and X is ticked for a fresh child even when X is not installed (#1899).

No other guess works:

- A pre-#1358 Parent build that saves all twelve visible switches ON stores **exactly** the fresh server map.
- `rulesVersion` rises on every rule write (`rules.ts:313,380`), so it says nothing about the social choices.

A fresh default and a saved "X on" are therefore indistinguishable in the current stored data.

## Decision

1. **New field.** `RuleSet.socialMonitoringOrigin` is a nullable text column with the values `seeded | submitted | unknown`.
   - It is server-owned. No request body field sets it directly.
   - The Parent response returns it next to `socialMonitoring`, never inside the map. Enforcement and capture keep reading only the map.
2. **Initial values.**
   - `newChildRuleSetRow` writes `seeded`.
   - A GET with no row returns `seeded` and writes nothing.
   - Every existing row stays `null`, which reads as `unknown`. A migration may add the column but never writes a value. There is no backfill and no guess from current booleans.
3. **Intent marker.** A rules write counts as an identifiable selection only when the request carries `socialMonitoringSelection: true`. Only the setup-monitoring Save and the Social screen Save send it.
   - The marker sets `submitted`, even when the map is unchanged.
   - It requires `expectedRulesVersion`, on PUT and on PATCH. A marker without a version gets 400.
4. **Writes without the marker.** The server compares the resulting map, after `withStoredInAppSearch` and the PATCH merge, with the stored map.
   - Same values: the origin is unchanged. This covers unrelated edits and generic full-ruleset round trips from other screens.
   - Different values: `seeded` and `unknown` become `unknown`; `submitted` stays `submitted`.
5. **Forward only.** Nothing writes `seeded` after creation. A forged marker can only move a row to `submitted`, which turns preselection off, never on.
6. **Same write.** The origin changes in the same upsert as the rules, inside the existing transaction and Child-row lock. A stale revision-checked save gets 409 `rules_version_conflict` and writes nothing, origin included. The client keeps the parent's edits and reloads.

6a. **First selection on a missing row.** A no-row GET returns `seeded` with no `rulesVersion`. A Parent that sees that combination sends `expectedRulesVersion: 0` with its first marked selection, and 0 means "no row expected". The server accepts 0 only while no row exists. If a row now exists, it returns 409 `rules_version_conflict` with no write or publish. A positive version must match the stored one and is rejected when no row exists. A response without `socialMonitoringOrigin` never yields 0. Reads, unmarked writes, device payloads and stored version numbering are unchanged. A row created by a marked write starts `submitted`. A row created by an unmarked write starts `seeded` if its map equals the no-row default, and `unknown` otherwise.
7. **Device boundary.**
   - `GET /v1/rules/:childId` also serves devices, and the Redis rules publish goes to devices. `filterAgentRules` strips the field on both paths.
   - Guardians keep today's read and write permissions (`rules` for writes). No new permission.
8. **Parent behaviour.**
   - `seeded` with an installed-apps report: preselect only the reported apps; an absent X stays unticked. This is decision 14 A.
   - `seeded` with no report yet: keep today's pre-inventory defaults and late-edit guards.
   - `submitted`: show the saved values, with canonical `twitter` read before legacy `x`.
   - `unknown`: show the saved values and never preselect.
   - Field missing (older API): keep the existing compatibility path. A missing field is different from an explicit `unknown`.
9. **Out of scope.** `in_app_search` keeps its own rules: the #1882 new-child default and `withStoredInAppSearch` for unversioned PUTs. The origin never changes it. No change to child collection, consent, disclosures or enforcement.

## Alternatives rejected

- **Infer from the map's shape, all-true values, app count or `rulesVersion`.** Disproved by the counterexample above.
- **Explicit per-app keys or a per-key "touched" set.** This changes the map that devices read, and it still needs a legacy-unknown state. It adds churn to 14 app families without settling more cases.
- **Treat any write containing `socialMonitoring` as a selection.** Every full-ruleset PUT from the rules editor and screen-time screens carries the map, so the first unrelated edit would end preselection.
- **Backfill existing rows as `seeded` or `submitted`.** Either guess silently erases a real choice or forces one.

## Consequences

- Existing children never get installed-app preselection again; they show their saved values. That is the safe direction.
- **Known limit.** A pre-#1358 Parent build that re-saves an unchanged all-on map sends no marker, so the row stays `seeded`. This only affects rows created after deploy and edited by an old Parent build. Testers are moving to current builds.
- Every client that saves the social choices must send the marker and a version. A client that forgets it moves the row to `unknown` on a real change, which only turns preselection off.
- One more column and one more response field to keep out of device payloads. The device-read and publish fixtures guard that.

## Verification

The fail-first fixtures originated in #1904; the API/schema implementation adds the real PostgreSQL race and migration checks. Parent UI support remains in #1904 and requires the API contract first. The fixtures cover:

- **Origins:** new and lazy rows, no-row GET, submitted X on and off, explicit and missing `unknown`.
- **Edits:** unrelated edit, generic round trip, unchanged explicit save, ambiguous full write, legacy `x` collision.
- **Concurrency:** stale save with zero write, and marker without a version giving 400.
- **Device boundary:** device GET and Redis publish without the field.
- **Setup:** absent inventory.

A control that treats every true X as explicit must fail.
