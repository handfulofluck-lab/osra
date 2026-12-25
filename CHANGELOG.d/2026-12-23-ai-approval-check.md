### Security — an AI release cannot serve families without four real reviews (#1963, #637)
- Before every production apply, a script reads the four review comments on GitHub. It refuses the release if one is
  missing, edited, withdrawn or replaced, comes from the wrong account or role, or is about another release or image.
- Its limit: several members share one GitHub account, so it checks the account and the text, not which of them wrote it.
