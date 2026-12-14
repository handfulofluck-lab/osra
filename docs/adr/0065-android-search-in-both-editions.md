# ADR-0065 — Android search capture in Full and Play

- **Status** — Accepted by Claude on 13 December 2026. [Decision and release hold](https://github.com/handfulofluck-lab/osra/issues/1793#issuecomment-7677176900).
- **Supersedes** [ADR-0039](0039-full-build-website-download.md) D7's search-capture row and the edition expectation in R6.

## Decision

Full and Play use the same Android search-capture path for supported browsers, the Google app and widget, and named supported apps including YouTube. The applicable Parent controls and active consent govern collection in both editions. The broader in-app search follow-up uses a separate Parent switch (`in_app_search`) that is on for newly created child profiles while existing and legacy profiles without the key stay off ([Karim decision, 14 Dec 2026](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7690680184)). This switch leaves browser and named-source capture governed by their own controls.

Disclose browser and named-app search collection in the [repository Play data-safety draft](../store/play/data-safety.md), including when the separate in-app switch is off. [PR #1863](https://github.com/handfulofluck-lab/osra/pull/1863) owns the draft and listing changes. Karim must approve the updated live Play data-safety form before any build with this capture is released beyond internal testing.

## Reasoning

The shared implementation supports the same search surfaces across both Android editions. A Full-only gate would give families different coverage depending on the edition and would add a second behavior to maintain and verify. Shared coverage requires the Play disclosure to reflect the feature as shipped and requires evidence from both editions.

## R6 evidence

Use synthetic submitted searches on signed Full and signed Play builds and record the build versions, capture and upload receipts, Search safety results, and the configured Parent alert. Confirm that paused consent stops collection in each edition. Verify the named paths with the separate in-app switch off. Record any broader in-app path against that switch only once its implementation is present in the signed build.

Keep [R6](https://github.com/handfulofluck-lab/osra/issues/939) open until the signed Play artifact and the live Play form have been checked. Record Karim's approval before release beyond internal testing.
