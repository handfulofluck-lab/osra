# ADR-0063: Foreground website alert and child-scoped block action

Status: proposed for #1817. Design and acceptance are recorded on the issue.

## Context

A parent needs to see when a child opens a website that may be unsuitable and to add the site to that child's rules. Android's VPN sees DNS names, which include background requests and prefetch. A resolution alone is insufficient evidence that a page opened. Named browsing data also has an existing launch gate under #836.

## Decision

1. Android takes a hostname from a visible, unfocused, listed address control in the foreground browser, after the existing category guard. The app discards the path, query and fragment and drops private and excluded hosts. It gates submission on both rule flags and checks the enrollment and consent again before the request. It holds recent hostnames in bounded memory to coalesce repeated reads.
2. The device endpoint authenticates the same enrollment with its device token and per-device v2 signature. The API verifies current consent and requires both `SITE_NAMES_ENABLED=true` and `SUGGESTIVE_SITE_ALERTS_ENABLED=true`. Both flags must be explicitly enabled after the disclosure review.
3. The server compares the validated hostname with a separate alert-only catalog and may score it through the configured, budgeted web analyzer. The classifier receives no page content and the server never requests the website. An eligible warning uses server-owned copy and one row per child, hostname and family-local day. Classification uncertainty means no warning.
4. The Parent submits the alert ID for the block action. The API derives the domain and child from the authorized alert and updates the existing child rules transactionally. The current rule list owns the state shown on the card. Rule publication and device refresh reuse the existing fan-out. Undo remains removal from that child's blocked-sites list.
5. Android supplies the first visit source. Windows and iPhone already consume the child's custom blocked-domain list. This change adds no browse collection to Windows, Mac or iPhone. Introducing additional foreground sources is separate from applying a domain rule.

## Reasoning

The foreground address control provides a stronger visit signal than DNS. The double gate limits handling to the existing consented and disclosed scope. A server-owned alert and a permission-checked action keep the domain tied to one child and allow multiple caregivers' updates to coexist. Reusing rule publication keeps supported devices on the same rule revision.

## Alternatives considered

- Detect a visit from DNS alone. This would alert on prefetch, service requests and other addresses the child never opened.
- Fetch the page to classify it. This would disclose requests to arbitrary domains, broaden the processing scope and create an outbound network dependency.
- Have Parent replace the rules with its local copy. Concurrent changes could be lost, and the alert would no longer be the authority for the domain.

## Consequences

- A hostname alone provides limited classification evidence. Hosted pages on broad shared domains may need a separately approved signal. Chrome 158 and Google app or Images handoff coverage are tracked in #1819 and #1815.
- Rule save and device enforcement are separate events. A device with delayed sync or an unavailable platform capability may apply the rule later.
- The curated catalog can start empty pending reviewed entries. The local fixture exercises a synthetic catalog and model response. No new staging or production activation accompanies the draft.
- Disabling the flags stops new ingestion and classifying. Rollout, disclosures, retention and user-visible copy require the project's existing reviews.

## Evidence required

The independent review verifies consent, two device credentials, host sanitization, classifier outcomes, dedupe, concurrent rule changes, rule application and the Parent action. See [the test procedure](../TESTING.md#suggestive-website-alert-and-block-action-1817).
