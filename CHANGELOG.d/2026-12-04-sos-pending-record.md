### Child app — an SOS queued during an outage survives a force-stop (#1507, S2)
- The alert is written to the app's own storage at tap time and re-queued on app start and boot, so a MIUI force-stop that drops the WorkManager job no longer loses the SOS; the same dedupe key keeps the server from paging twice.
