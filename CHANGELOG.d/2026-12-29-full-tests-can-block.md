### Changed
- The check `full-tests` is now green, red or unfinished instead of always grey, so it can stop a merge once `main`'s protection asks for it. Whoever merges reads everything again right before with `--merge <number> --head <commit>`. Workflow-lint turns red when another workflow may write checks or uses that name (#2100).
