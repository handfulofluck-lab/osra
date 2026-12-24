#!/usr/bin/env bash
# The one place that says how the git history is scanned for secrets. `workflow-lint`, `secret-scan` and
# `check-secret-scan-scope.sh` all call it, so the test runs the arguments the workflows run.
# Usage: bash scripts/secret-scan.sh <path to gitleaks> <HEAD | --all> [exit code for a finding]
set -euo pipefail

GL="${1:?usage: secret-scan.sh <path to gitleaks> <HEAD | --all> [exit code for a finding]}"
SCOPE="${2:?HEAD or --all}"
FOUND="${3:-1}"
CONFIG="$(cd "$(dirname "$0")/.." && pwd)/.gitleaks.toml"
case "$SCOPE" in HEAD|--all) ;; *) echo "::error::unknown scope: $SCOPE"; exit 2 ;; esac

# --full-history walks both parents of every merge. Plain `git log -p` prints no patch for a merge, so text
# that exists only in the merge commit was never scanned. `--diff-merges=remerge` prints what a person
# changed on top of the automatic merge; what a parent brought in is scanned in that parent's own history.
# Git prints no such patch for a merge of three or more branches, so one is refused instead of skipped.
octopus="$(git rev-list --full-history --min-parents=3 --count "$SCOPE" --)"
if [ "$octopus" -ne 0 ]; then
  echo "::error::$octopus merge(s) of three or more branches in $SCOPE can't be scanned; merge one branch at a time"
  exit 2
fi
"$GL" git --config "$CONFIG" --redact --no-banner --exit-code "$FOUND" \
  --log-opts="--full-history --diff-merges=remerge $SCOPE" .
