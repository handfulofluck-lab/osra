### Server — what a family deleted or withdrew stays that way after a restore from a backup
- Deletions, withdrawn consents, removed devices, ended sessions, changed passwords and more, 22 kinds of acts in all, are written
  down by the database itself (migration 0107) and copied to a place outside it within seconds.
- After a restore the API stays closed until `restore-replay` has done all of them again. The run can be repeated.
- Off until `RESTORE_RECORD_BUCKET` names the place. No server has it yet.
