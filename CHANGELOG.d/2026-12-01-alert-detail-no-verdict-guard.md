### Parent app — legal guardrail: no score, ranking or diagnosis on the alert surface (#1375)
- Test-only change for WP5 of the legal pack (Sched 6.1-6.2): the alert detail must not present a
  score, a ranking or a diagnosis to the parent, in English or Arabic.
- The test paints the detail for a social-concern alert in both locales and fails if any painted text
  matches the English terms or their Arabic equivalents (the Bureau's terms: تشخيص / درجة / نقاط /
  تقييم / ترتيب / تصنيف); a severity label is unaffected.
- Mutants, both reproduced: an English "risk score: 82" line and an Arabic diagnosis/score/ranking
  title each make the file fail. No copy, no layout was added by this PR.
