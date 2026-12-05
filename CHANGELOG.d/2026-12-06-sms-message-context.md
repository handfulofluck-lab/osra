### Child Android — SMS staging context (#1566)
- Restores the staging-only SMS recorder, actual SMS direction and durable receipt binding on top of #1563. SMS uses the existing bounded source-scoped context and consent gates; production remains off (#1479).
