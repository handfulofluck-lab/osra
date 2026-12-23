### CI: a secret-scan finding fails only the branch that holds it
- Each pull request and `main` scan their own full history. A finding on another branch no longer fails every
  open pull request, as it did twice on 23 December.
- The new `secret-scan` workflow scans every other branch when it is pushed, and all branches together once a week.
- `scripts/check-secret-scan-scope.sh` proves both scopes on a throwaway repository in every `workflow-lint` run.
