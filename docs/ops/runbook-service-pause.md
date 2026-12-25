# Runbook: pausing protection after a failed payment (#2024)

**When to use it:** one of the three `service-pause-*` alarms fires, or a family says that it paid and is still paused.
**The rule behind it:** while anything is unclear, protection stays on. None of these alarms means that a child lost
protection by mistake, so there is time to look first.

| Alarm | What it means | What to do |
|---|---|---|
| `service-pause-stopped` | More than 2% of paying families, or more than 5 if that is higher, would have been paused within 24 hours. The job stopped and pauses nobody. | Find out why. Check the store's status page and our last release. Release the job only when the payments really failed. |
| `service-pause-not-confirmed` | The store did not answer when it was asked at the moment of the pause. That family stays protected. | Check the server's access to the store. The job tries again by itself, during that hour and then each day at 10:00 in the family's time zone. |
| `service-pause-not-warned` | A parent's warning e-mail was not sent, so that family is not paused. There is no exception to this: every parent must be warned. | Check the e-mail service. If it works and only this address refuses, ask the family owner to correct that parent's address. |

## Commands

Run them as a one-off ECS task from the API image.

- `node dist/ops/service-pause-cli.js --status` lists the paused and the announced families.
- `node dist/ops/service-pause-cli.js --release` lets a stopped job go on.
- `node dist/ops/service-pause-cli.js --resume <familyId>` ends a wrong pause at once. The same failed payment does not
  pause that family again.
