### Infrastructure: staging's e-mail identity and API role are in the code (#584)
- The `infra/terraform/email/` stack, applied on staging since 12 Nov: the osratech.com identity with 2048-bit DKIM, a
  bounce subdomain so that SPF aligns, DMARC in monitor mode, and the role `osra-staging-api-task`.
- `env/` looks that role up instead of creating it a second time, which would have stopped a staging apply halfway.
