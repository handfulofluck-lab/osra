### Organisation stack: describes what is live (#637)
- The Mac agent is off by default (`mac_agent_enabled`). With it off, `infra/terraform/org-audit` creates nothing for it.
- The policy that protects production's audit trail and backups names the owner's one administrator role as its exception. Its eight rules are otherwise unchanged. Nothing is applied by this change.
