#!/usr/bin/env bash
# The one simulator of ios-ci.yml's test-ios job (#2100).
#   ios-simulator.sh start <udid>     begin to start it; one that is already on is fine
#   ios-simulator.sh restart <udid>   turn it off, prove that it is off, start it and wait until it is ready
# What `simctl` answers is not enough: a refused shutdown can mean "already off" or "still on". Only the state counts.
set -euo pipefail
MODE="${1:?start or restart}"
UDID="${2:?the simulator}"

state() {
  xcrun simctl list devices -j | python3 -c '
import json, sys
found = [d["state"] for group in json.load(sys.stdin)["devices"].values() for d in group if d["udid"] == sys.argv[1]]
print(found[0] if len(found) == 1 else "unknown")' "$UDID"
}

case "$MODE" in
  start)
    NOW="$(state)"
    case "$NOW" in
      Booted|Booting) echo "the simulator is already on ($NOW)" ;;
      *) xcrun simctl boot "$UDID" ;;
    esac ;;
  restart)
    if ! xcrun simctl shutdown "$UDID"; then echo "simctl refused the shutdown; looking at the state"; fi
    NOW="$(state)"
    for _ in $(seq "${SIMULATOR_OFF_TRIES:-30}"); do
      if [ "$NOW" = Shutdown ]; then break; fi
      sleep "${SIMULATOR_OFF_PAUSE:-1}"
      NOW="$(state)"
    done
    if [ "$NOW" != Shutdown ]; then
      echo "::error::the simulator did not turn off (state: $NOW), so this is no fresh start"
      exit 1
    fi
    xcrun simctl boot "$UDID"
    xcrun simctl bootstatus "$UDID" ;;
  *) echo "unknown mode $MODE"; exit 2 ;;
esac
