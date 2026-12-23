#!/usr/bin/env bash
# Proves `scripts/secret-scan.sh` on a throwaway repository:
#   own scope (HEAD): a finding fails the branch that holds it, also after a later commit removes it, and
#     does not fail another branch;
#   all scope (--all): a finding on any branch fails;
#   both: text that exists only in a merge commit is scanned, after a clean merge and after a conflict.
# Usage: bash scripts/check-secret-scan-scope.sh <path to gitleaks>
set -euo pipefail

GL="$(realpath "${1:?usage: check-secret-scan-scope.sh <path to gitleaks>}")"
SCAN="$(cd "$(dirname "$0")" && pwd)/secret-scan.sh"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
# Assembled from chunks, so this file never matches the scan it tests.
probe="$(printf '%s-%s-%s-%s' '9Q7mZ2vX' '4nL8wR3j' '6bH5cF1g' '8pK2xN9q')"

commit() { git add -A && git commit -qm "$1"; }
leak() { printf 'const unapprovedProbeKey = "%s";\n' "$probe" > "$1"; }
unleak() { git rm -q "$1" && git commit -qm "remove the probe"; }
new_repo() { # name: two branches from one base that change the same line
  mkdir "$DIR/$1" && cd "$DIR/$1"
  git init -q -b main .
  git config user.name fixture
  git config user.email fixture@local
  echo base > shared.ts && commit base
  git checkout -qb side && echo side > shared.ts && echo side > side.txt && commit side
  git checkout -q main && git checkout -qb clean && echo clean > clean.txt && commit clean
}

bad=0
expect() { # name, branch, scope, wanted exit code. 0 is clean, 3 a finding, 2 refused; the rest is a broken scan.
  git checkout -q "$2"
  local got=0
  bash "$SCAN" "$GL" "$3" 3 >/dev/null 2>&1 || got=$?
  if [ "$got" -eq "$4" ]; then echo "PASS  $1"; else echo "::error::$1: exit $got, want $4"; bad=1; fi
}

new_repo ordinary
git checkout -qb leaky main && leak leak.ts && commit "add a probe" && unleak leak.ts
git checkout -qb joined main && echo joined > joined.txt && commit joined
git merge -q --no-ff --no-edit leaky >/dev/null
expect "a branch without a finding passes while another branch has one" clean HEAD 0
expect "the branch with the finding fails, although a later commit removed it" leaky HEAD 3
expect "a finding in the history of a merged-in branch fails" joined HEAD 3
expect "the scan of all branches fails from the clean branch" clean --all 3

new_repo clean-merge
git checkout -qb merged clean && git merge -q --no-commit --no-ff side >/dev/null 2>&1
leak leak.ts && commit "a merge that adds a probe" && unleak leak.ts
expect "text added only in a clean merge fails its branch" merged HEAD 3
expect "text added only in a clean merge fails the scan of all branches" clean --all 3
expect "text added only in another branch's merge does not fail a clean branch" clean HEAD 0

new_repo conflict
git checkout -qb merged main && echo ours > shared.ts && commit ours
git merge -q --no-commit side >/dev/null 2>&1 || true
leak shared.ts && commit "a conflict resolved with a probe" && unleak shared.ts
expect "text added only while resolving a conflict fails its branch" merged HEAD 3
expect "text added only while resolving a conflict fails the scan of all branches" clean --all 3

new_repo deleted
git checkout -qb merged main && git rm -q shared.ts && git commit -qm "delete the file"
git merge -q --no-commit side >/dev/null 2>&1 || true
leak shared.ts && commit "a deleted file kept with a probe" && unleak shared.ts
expect "text added while keeping a file that one side deleted fails its branch" merged HEAD 3

new_repo octopus
git checkout -qb third main && echo third > third.txt && commit third
git checkout -qb merged main && echo merged > merged.txt && commit merged
git merge -q --no-edit side third >/dev/null 2>&1
expect "a merge of three branches is refused, not skipped" merged HEAD 2

exit "$bad"
