### Organisation stack: guards read as live, applied in named steps (#637)
- With the Mac agent off, the four guard policies in `infra/terraform/org-audit` hold exactly the statements that are live.
- Exceptions for role names come from the private settings file; there are none by default.
- A plan of the whole stack stops unless `whole_stack_reviewed` is set for a trial plan. Nothing is applied by this change.
