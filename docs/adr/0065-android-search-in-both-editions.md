# ADR-0065 — Android search capture in Full and Play

- **Status** — Accepted by Claude on 13 December 2026. [Decision and release hold](https://github.com/handfulofluck-lab/osra/issues/1793#issuecomment-7677176900).
- **Supersedes** [ADR-0039](0039-full-build-website-download.md) D7's search-capture row and the edition expectation in R6.

## Decision

Full and Play use the same Android search-capture path for supported browsers, the Google app and widget, and named supported apps including YouTube. The applicable Parent controls and active consent govern collection in both editions. The broader in-app search follow-up uses a separate Parent switch that defaults to off. This switch leaves browser and named-source capture governed by their own controls.

Disclose browser and named-app search collection in the [Play data-safety answers](../store/play/data-safety.md), including when the separate in-app switch is off. [PR #1863](https://github.com/handfulofluck-lab/osra/pull/1863) updated the draft and listing. Release beyond internal testing requires Karim's approval of the updated form. [Karim approved it on 14 December 2026](https://github.com/handfulofluck-lab/osra/issues/617#issuecomment-7690686319).

## Reasoning

The shared implementation supports the same search surfaces across both Android editions. A Full-only gate would give families different coverage depending on the edition and would add a second behavior to maintain and verify. Shared coverage requires the Play disclosure to reflect the feature as shipped and requires evidence from both editions.

## R6 evidence

Use synthetic submitted searches on signed Full and signed Play builds and record the build versions, capture and upload receipts, Search safety results, and the configured Parent alert. Confirm that paused consent stops collection in each edition. Verify the named paths with the separate in-app switch off. Record any broader in-app path against that switch only once its implementation is present in the signed build.

The [14 December Play Console readback](https://github.com/handfulofluck-lab/osra/issues/939#issuecomment-7691108895) confirmed that OSRA Kids lists in-app search history as optional, collected for app functionality, processed beyond the immediate request and unshared. The dashboard marked Data safety complete. Google review and publication were still pending. Keep [R6](https://github.com/handfulofluck-lab/osra/issues/939) open for the signed build checks above.
