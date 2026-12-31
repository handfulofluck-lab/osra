# Runbook: pausing protection after a failed payment (#2024)

**When to use it:** one of the five `service-pause-*` alarms fires, or a family says that it paid and is still paused.
**The rule behind it:** while anything is unclear, protection stays on. Only
`service-pause-trials-unexplained` can mean that children lost protection by mistake, so look at that one at once.

| Alarm | What it means | What to do |
|---|---|---|
| `service-pause-stopped` | More than 2% of paying families, or more than 5 if that is higher, would have been paused within 24 hours. The job stopped and pauses nobody. | Find out why. Check the store's status page and our last release. Release the job only when the payments really failed. |
| `service-pause-not-confirmed` | The store did not answer when it was asked at the moment of the pause. That family stays protected. | Check the server's access to the store. The job tries again by itself, during that hour and then each day at 10:00 in the family's time zone. |
| `service-pause-not-warned` | A parent's warning e-mail was not sent, so that family is not paused. There is no exception to this: every parent must be warned. | Check the e-mail service. If it works and only this address refuses, ask the family owner to correct that parent's address. |
| `service-pause-trial-not-plausible` | A free trial has no start, no end or lasts less than the 14 promised days. That family is neither warned nor paused. | The line in the log says how many there are and names one family. Correct the row, and find what wrote it. |
| `service-pause-trials-unexplained` | Within 24 hours more trials were paused than were made 14 days to 16 days and 2 hours before, plus 5. Nothing is stopped: each family had its 48 hours. It also comes on the first days after the pause is switched on, because trials that ended long before all pause then. | `--status` lists the paused families. Compare the dates of a few trials with the day the family was made. If they are wrong, end the pauses with `--resume`, or all of them by switching `PLAN_PAUSE_ENABLED` off. |

## Commands

Run them as a one-off ECS task from the API image.

- `node dist/ops/service-pause-cli.js --status` lists the paused and the announced families.
- `node dist/ops/service-pause-cli.js --release` lets a stopped job go on.
- `node dist/ops/service-pause-cli.js --resume <familyId>` ends a wrong pause at once. The same failed payment does not
  pause that family again.
- `node dist/ops/service-pause-cli.js --after-restore` is for a restored database only, see below.

## After a restore of the database, before the server answers again

Every pause and every end of one has a number, and a device ignores a pause whose number is not above those it heard. A
restore brings old numbers back, so every family's number is raised by 1,000,000. Whoever does the restore runs this,
while the API and its jobs are still stopped:

1. `node dist/ops/service-pause-cli.js --after-restore` changes nothing and prints how many families there are, how many
   have a row and how many have none. Compare `families` with the number expected from the backup.
2. `node dist/ops/service-pause-cli.js --after-restore --apply <families>` with that same number. It must print the same
   number again as `raised`. With another number it changes nothing.
3. Only then may the server answer.

A second start by mistake does no harm: the numbers only go higher. No family is paused or started by this.

A phone that was in a pause which began after the backup starts protecting again by itself, but only when it next reads
the rules, which can take up to six hours.
