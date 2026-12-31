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

diff -r installer/remover/scripts/sos-not-sent "$PART/Scripts/sos-not-sent" >/dev/null || fail "the words about an SOS are missing"

# OSRA's seven languages. One that has a text and lacks another would show half a page.
for language in ar en fr id ms tr ur; do
  words="$SCRATCH/package/Resources/$language.lproj"
  for file in Localizable.strings welcome.html conclusion.html; do
    [[ -s "$words/$file" ]] || fail "$language has no $file"
  done
  plutil -extract remove_title raw "$words/Localizable.strings" >/dev/null || fail "$language has no title"
  # The window about an SOS that was not sent: its title, its sentence and its button.
  [[ "$(grep -c '[^[:space:]]' "$PART/Scripts/sos-not-sent/$language.txt")" == 3 ]] || fail "$language lacks words about an SOS"
done
echo "remover: ok"
