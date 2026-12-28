### Security — a daily check for known findings in the packages we ship (#637)
- `scripts/check-package-findings.mjs` turns red on a high or critical finding that nobody has read against our
  code. Accepted ones are in `scripts/package-findings-accepted.json`, each for one version and with an end date.
