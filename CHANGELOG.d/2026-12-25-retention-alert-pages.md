### API: the nightly cleanup reads old alerts in small portions (#2297)
- The job that takes the location out of alerts older than 30 days read every old alert at once. It now asks the database only for alerts that still have a location, 500 at a time.
- One alert that fails no longer stops the others. The run still counts as failed and is repeated.
- A change made to an alert while the job runs is kept. The 30 days are unchanged.
