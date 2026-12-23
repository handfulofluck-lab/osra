#!/usr/bin/env bash
# Proves the two secret-scan scopes on a throwaway repository:
#   own scope (--full-history HEAD): a finding fails the branch that holds it, also after a later commit
#     removes it, and does not fail another branch;
#   all scope (--full-history --all): a finding on any branch fails.
# Usage: bash scripts/check-secret-scan-scope.sh <path to gitleaks>
set -euo pipefail

GL="${1:?usage: check-secret-scan-scope.sh <path to gitleaks>}"
CONFIG="$(cd "$(dirname "$0")/.." && pwd)/.gitleaks.toml"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
cd "$DIR"

git init -q -b main .
git config user.name fixture
git config user.email fixture@local
echo base > base.txt
git add . && git commit -qm base

# Assembled from chunks, so this file never matches the scan it tests.
probe="$(printf '%s-%s-%s-%s' '9Q7mZ2vX' '4nL8wR3j' '6bH5cF1g' '8pK2xN9q')"
git checkout -qb leaky
printf 'const unapprovedProbeKey = "%s";\n' "$probe" > leak.ts
git add . && git commit -qm "add a probe"
git rm -q leak.ts && git commit -qm "remove the probe"
git checkout -q main
git checkout -qb clean
echo clean > clean.txt
git add . && git commit -qm clean

# Exit 0 is clean, 3 is a finding. Anything else is a broken scan and must not pass as either.
scan() { "$GL" git --config "$CONFIG" --redact --no-banner --log-level error --exit-code 3 --log-opts="$1" . >/dev/null 2>&1; }
bad=0
expect() { # name, branch, log options, wanted exit code
  git checkout -q "$2"
  local got=0
  scan "$3" || got=$?
  if [ "$got" -eq "$4" ]; then echo "PASS  $1"; else echo "::error::$1: exit $got, want $4"; bad=1; fi
}
expect "a branch without a finding passes while another branch has one" clean "--full-history HEAD" 0
expect "the branch with the finding fails, although a later commit removed it" leaky "--full-history HEAD" 3
expect "the scan of all branches fails from the clean branch" clean "--full-history --all" 3
exit "$bad"
