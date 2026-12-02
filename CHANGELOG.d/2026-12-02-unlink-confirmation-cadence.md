### Child Android — deleted-child confirmation no longer waits for the periodic poll
- #1412: the follow-up poll now runs with its wake flag and preserves its original deadline, and a pending revocation shortens only the in-service poll interval so it stays inside the existing confirmation window. The two-answer, 60-second safety check is unchanged.
- Regression coverage proves the worker configuration, pending-revocation cadence and service/policy wiring. Actual handset timing remains a separate device-verification row.
