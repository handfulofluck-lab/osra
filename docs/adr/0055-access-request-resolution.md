# ADR-0055: Access-request decisions change rules and resolve once

- Status: accepted
- Date: 2026-12-01
- Scope: #1299; Android child, API and parent app
- Supersedes: the Keep-blocked and lifecycle clauses of ADR-0048

## Context

ADR-0048 let Keep blocked acknowledge an alert without changing a rule. If an earlier Allow or Apps-screen change had allowed the app, the later Keep-blocked action therefore left it usable while presenting a blocked outcome. Grouping could also merge an ordinary attempt into an old access request, inherit its request marker and make the request actionable again.

Claude's ruling on #1299 (comment 7319095269) requires one durable outcome across caregivers and a distinct identity for each genuine child request.

## Decision

1. Both Allow and Keep blocked freshly read the child's rules, upsert the target app rule, save before acknowledgement, preserve unrelated rules, and require `rules` plus `alerts` authority. Keep blocked writes `action: block`; it never means acknowledgement alone.
2. An additive `AccessRequestResolution` records `alertId`, `action` (`allowed` or `kept_blocked`), `actorName`, `actorParentId` and `resolvedAt`. The alert relation cascades on deletion. A rules PUT/PATCH resolves matching open app/domain access alerts in the same transaction as the rule write: removal or explicit allowance means `allowed`; explicit block means `kept_blocked`. The first resolution wins. Alerts are acknowledged with that receipt, and family events publish only after commit.
3. The parent consumes the server-owned `accessRequestResolution` receipt. Existing metadata remains a legacy fallback. A failed rule save never acknowledges the request; a failed acknowledgement after a successful rule save leaves safe, retryable actions.
4. Ordinary blocked attempts never inherit `requestType: access` or its request identity. Every genuine child request carries a child-generated UUID. `(childId, target, requestId)` identifies one request: retries with that identity fold into its open row, while a new request after resolution creates a distinct row.

## Reasoning

The rule and its receipt must describe the same outcome. Server reconciliation covers decisions made from the Apps screen as well as the alert action, and the transaction prevents two caregivers from producing competing receipts. Request identity separates a retry from a deliberate new request without treating every later blocked attempt as a request.

## Alternatives considered

- **Acknowledgement-only denial:** rejected; it can leave the app allowed while claiming otherwise.
- **Restore an implied pre-request rule:** rejected; existing alerts contain no prior-rule snapshot.
- **Client-only alert invalidation:** rejected; refetching an unresolved server row does not resolve it for any caregiver.
- **Reuse the time-request receipt:** rejected; its action and minutes model describes a different decision.
- **Keep the old request open for later ordinary attempts:** rejected; those attempts contain no new request act.
- **Infer provider delay from the repeated presentation:** rejected; no delivery evidence establishes that hypothesis.

## Consequences

- The additive migration and rules transaction are R3 changes and need independent cross-family and security review.
- Rule writes and the final client acknowledgement remain separate HTTP calls, but the rules transaction itself writes the durable receipt and acknowledgement. A client retry therefore reads the existing outcome instead of creating another decision.
- Actual child enforcement still depends on the subsequent rules sync and needs device evidence. Provider-delay diagnosis is not delivered by this decision.
- No new user-facing copy or Arabic text is introduced; the existing block-failure and resolution copy is reused.

## Evidence

The implementation records fail-first and final API, Android and parent results on its PR. Device enforcement and delayed/duplicate delivery evidence remain separate and are not asserted here.
