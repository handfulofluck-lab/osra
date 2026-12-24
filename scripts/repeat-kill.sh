#!/usr/bin/env bash
# Trial branch only, never merged: the kill check ($1 = kill or restart), over and over.
end=$((SECONDS + ${2:-2400})); n=0; ok=0; max=20; [ "$1" = restart ] && max=8
while [ $SECONDS -lt $end ] && [ $n -lt $max ]; do
  n=$((n + 1)); echo "ATTEMPT $n"
  if bash ../../scripts/check-sos-after-kill.sh "$1"; then ok=$((ok + 1)); fi
done
echo "KILL $1 passed $ok of $n"
