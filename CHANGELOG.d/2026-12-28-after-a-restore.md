### Server — what a family deleted or withdrew stays that way after a restore from a backup
- Deletions, withdrawn consents, removed devices, ended sessions, changed passwords, a closed SOS and more, 32 kinds of
  acts in all, are written down by the database itself (migration 0107) and copied to a place outside it within seconds.
- After a restore the API stays closed until `restore-replay` has done all of them again. Used links and codes stay void,
  waiting Locks and Unlocks are not sent again, and an open SOS goes on.
- Off until `RESTORE_RECORD_BUCKET` names the place. No server has it yet.
