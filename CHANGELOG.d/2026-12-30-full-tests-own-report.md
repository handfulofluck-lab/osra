### CI — keep the previous full-tests report separate from test jobs (#2485)
- When GitHub includes the report in a workflow’s job list, the gate confirms its identity against the Checks API. A previous red report can no longer count as a failed test in its own next assessment.
- Real job failures, missing required jobs and unsigned changes to required checks still stop the merge.
