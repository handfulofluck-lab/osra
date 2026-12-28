### Hosting — small repairs after the live server's first days (#637)
- The restore drill renews its sign-in, which lasts one hour. Before, a slow restore could leave a copy of the database
  running. It now says "deleted" only when AWS answers that the copy is gone and the restore job has ended.
- The database helper task no longer looks up Prisma's update server, which rang the alarm for refused names.
- The allowed names carry the dot at the end that AWS adds, so a plan shows no change there.
- The README says what is true today: backups are kept 14 days, the copy to another account is off, the live database
  has 176 usable connections, and how sending e-mail is stopped.
