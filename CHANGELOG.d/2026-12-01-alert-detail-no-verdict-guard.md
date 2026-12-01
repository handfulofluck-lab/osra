### Parent app — legal guardrail: no score, ranking or diagnosis on the alert surface (#1375)
- Test-only change for WP5 of the legal pack (Sched 6.1-6.2): the alert detail must not present a
  score, a ranking or a diagnosis to the parent, in English or Arabic.
- The test paints the detail for a social-concern alert and fails if any painted text matches
  \bscore\b, \branking\b or \bdiagnos(is|ed|tic)?\b; a severity label is unaffected.
- Mutant: adding a "Risk score: 82" line to the detail makes it fail. No copy, no Arabic, no layout
  was added by this PR.
