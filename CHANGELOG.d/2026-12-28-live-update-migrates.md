### Infrastructure: a live server update runs the new migrations (#637)
- `up.sh` registered only the API's new task before the migrations. The task that runs them kept the old image, would
  have found nothing to do, and the new server would then have refused to start. Both are registered now, and `up.sh`
  stops before the backup when their images differ.
- A migration on the live database gives up after 5 seconds on a table that somebody holds.
- `up.sh` no longer takes a state it can't read for a first installation: a plan made that way could have removed the
  running service. The very first installation says so with `OSRA_PROD_FIRST=yes`.
