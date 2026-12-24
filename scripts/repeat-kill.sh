#!/usr/bin/env bash
# Trial branch only, never merged: the kill check, over and over.
end=$((SECONDS + ${2:-2400})); n=0; ok=0
while [ $SECONDS -lt $end ] && [ $n -lt 20 ]; do
  n=$((n + 1)); echo "ATTEMPT $n"
  if bash ../../scripts/check-sos-after-kill.sh; then ok=$((ok + 1)); fi
done
echo "KILL passed $ok of $n"
