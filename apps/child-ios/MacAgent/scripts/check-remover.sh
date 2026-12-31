#!/usr/bin/env bash
#
# Check what is inside the package that removes OSRA, signed or unsigned (#628). Nothing is installed or removed.
#
# Usage: check-remover.sh <OSRA-remove-….pkg>
set -euo pipefail

cd "$(dirname "$0")/.."
PACKAGE="${1:?usage: check-remover.sh <package>}"
fail() { echo "remover: $1" >&2; exit 1; }

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
pkgutil --expand-full "$PACKAGE" "$SCRATCH/package"
PART="$SCRATCH/package/OSRA-remove-component.pkg"

[[ ! -e "$PART/Payload" ]] || fail "it installs files"
[[ -x "$PART/Scripts/postinstall" ]] || fail "nothing removes OSRA"
cmp -s installer/remover/scripts/postinstall "$PART/Scripts/postinstall" || fail "another script is inside"

# A language that has one text and lacks another would show half a page.
resources="$SCRATCH/package/Resources"
[[ -d "$resources/en.lproj" ]] || fail "it has no words"
for language in "$resources"/*.lproj; do
  for file in Localizable.strings welcome.html conclusion.html; do
    [[ -s "$language/$file" ]] || fail "$(basename "$language") has no $file"
  done
  plutil -extract remove_title raw "$language/Localizable.strings" >/dev/null || fail "$(basename "$language") has no title"
done
echo "remover: ok"
