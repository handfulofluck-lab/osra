### CI — `full-tests` is a commit status, so GitHub always counts it (#2100)

- GitHub puts a check run made with a workflow's token into any group of checks on the commit and counts only the newest group per workflow. A green `full-tests` could therefore stay invisible and block a finished change (#2579, #2545). A commit status belongs to no group.
- The answer is worked out as before, and it is as strict as before. A commit that still has the older check run gets the same answer there.
