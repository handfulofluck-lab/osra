### CI — a report whether the test results allow a merge, blocking nothing yet

- New grey check `full-tests` on pull requests: it reads the results of iOS CI, Child Android, Agent desktop and Parent app for exactly the tree that would merge. Until now `verified-gate` read only the label and the signatures.
- A missing, skipped, cancelled or red required job, an older head, another tree, an emulator-only or filtered run and a run on `main` never count. The newest full run decides, and the answer is given again each time a run ends.
- `scripts/full-test-jobs.json` lists the jobs a pull request owes. `workflow-lint` fails when a workflow gains, loses, renames or switches off a job and the list doesn't follow.
- An iOS run started by hand says in its title whether it was full or filtered.
- Asking less of the tests than `main` (a job, matrix value, condition, scope or step gone or changed) shows as "would block" by itself. An exception names one exact case (head, tree, run and attempt, job, failed rows, number of passed rows, expiry) and needs two independent members, one of them a security key. The red result stays visible.
- A pull request run counts only when its own log says that it tested this pull request, this head and a base commit that the head contains. A cancelled repeat and a branch behind `main` answer "waiting".
