# ADR-0069 — In-app search switch defaults on for newly created child profiles

- **Status** — Accepted per Karim's decision on 14 December 2026 ([decision record](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7690680184)).
- **Supersedes** only the default-off clause for `in_app_search` on newly created child profiles in [ADR-0065](0065-android-search-in-both-editions.md). All other clauses of ADR-0065 — including shared Full/Play search capture, active consent, the separately approved Play data-safety disclosure, and [R6](https://github.com/handfulofluck-lab/osra/issues/939) release gates — remain in force unchanged.

## Context

[PR #1863](https://github.com/handfulofluck-lab/osra/pull/1863) shipped the dedicated `socialMonitoring.in_app_search` switch defaulting to `false` for all profiles, alongside the Play data-safety disclosure separately approved by Karim ([14 Dec 2026](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7690686319)). On 14 December 2026 Karim decided that newly created child profiles should start with `in_app_search` turned on by default, while existing child profiles must stay untouched and legacy rows without the key must remain off until a parent turns them on.

## Decision

1. **Write `in_app_search: true` only at child creation.** `POST /v1/family/children` (`services/api/src/routes/family.ts`) seeds the initial `RuleSet` row via `newChildRuleSetRow(childId)` (`services/api/src/lib/defaultRules.ts`), which copies `DEFAULT_RULESET.socialMonitoring` and sets `in_app_search: true`.
2. **Keep missing-key and lazy-upsert defaults strictly `false`.** `DEFAULT_IN_APP_SEARCH_ENABLED = false`, `DEFAULT_RULESET`, and `defaultRuleSetRow(childId)` remain `false` so every existing child profile without a `RuleSet` row (lazy upserts in controls, time requests, and website alerts) and every persisted row missing the `in_app_search` key continues to resolve `false` on both Parent readback and Child `GET /v1/agent/rules`.
3. **Preserve existing explicit values.** Any existing child profile's stored `in_app_search: true` or `in_app_search: false` survives unchanged, and a parent's subsequent `PATCH /v1/rules/:childId` for unrelated social apps preserves the stored `in_app_search` value while an explicit toggle turns it off or on.

## Alternatives rejected

- **Flipping `DEFAULT_IN_APP_SEARCH_ENABLED` or missing-key fallback to `true`:** rejected because any legacy profile whose `RuleSet.socialMonitoring` JSON predates `#1863` (lacking `in_app_search`), or any existing child hitting a lazy `defaultRuleSetRow` upsert, would silently opt in without parent action.
- **Backfilling existing `RuleSet` rows in a migration:** rejected because it violates Karim's explicit rule that existing child profiles remain unchanged.

## Consequences

- Newly created child profiles get reviewed-list in-app search protection out of the box without silent opt-in for existing families.
- Two distinct row-builder helpers (`newChildRuleSetRow` vs `defaultRuleSetRow`) must remain separate so future callers for existing profiles never accidentally opt legacy children in.
- The Play data-safety draft (`docs/store/play/data-safety.md`) reflects the new-child default while preserving the separately approved live Play disclosure and `#939` R6 release hold.

## Clarification (2026-12-24)

Decision 2 above names the child rule-read path as `GET /v1/agent/rules`. The actual route served by the API and called by the child agent is **`GET /v1/rules/:childId`** (`services/api/src/server.ts:177`, `services/api/src/routes/rules.ts:350`, `apps/child-android/app/src/main/java/com/familyshield/agent/network/ApiService.kt:32`). No product behavior or decision clause changes; recorded here per `AGENTS.md` §8 following `#1882` verification (`#1882#8040269731`, `#1882#8040344365`).
