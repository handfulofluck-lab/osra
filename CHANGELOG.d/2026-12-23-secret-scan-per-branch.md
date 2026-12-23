### CI: a secret-scan finding fails only the branch that holds it
- Each pull request and `main` scan their own full history. A finding on another branch no longer fails every
  open pull request, as it did twice on 23 December.
- The new `secret-scan` workflow scans every other branch when it is pushed, and all branches together once a week.
- Text that exists only in a merge commit is scanned too. It was skipped before.
- `scripts/secret-scan.sh` holds the scan arguments for both workflows, and `scripts/check-secret-scan-scope.sh`
  proves them on throwaway repositories in every `workflow-lint` run.
