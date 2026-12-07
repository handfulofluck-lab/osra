### iOS CI — the simulator test job gets 45 minutes
- After the ring tests (#1582), the job on `main` used its whole 30 minutes and was cancelled before its final app-bundle check. No test is skipped or removed.
