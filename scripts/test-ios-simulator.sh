#!/usr/bin/env bash
# Cases for ios-simulator.sh with a made-up `xcrun`, so they run without a Mac (workflow-lint).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/bin"
cat > "$WORK/bin/xcrun" <<'S'
#!/usr/bin/env bash
# state file: the simulator's state. SHUTDOWN: ok | refused (exit 4, the state stays). BOOT: ok | refused.
shift
echo "$1" >> "$WORK/calls"
case "$1" in
  list) printf '{"devices":{"iOS":[{"udid":"A","state":"%s"},{"udid":"B","state":"Shutdown"}]}}' "$(cat "$WORK/state")" ;;
  shutdown) if [ "$SHUTDOWN" = ok ]; then echo Shutdown > "$WORK/state"; else exit 4; fi ;;
  boot) if [ "$BOOT" = ok ] && [ "$(cat "$WORK/state")" = Shutdown ]; then echo Booted > "$WORK/state"; else exit 149; fi ;;
  bootstatus) [ "$(cat "$WORK/state")" = Booted ] ;;
esac
S
chmod +x "$WORK/bin/xcrun"
bad=0
# name, mode, udid, state before, SHUTDOWN, BOOT, expected exit (0 or 1), expected simctl calls without `list`
check() {
  echo "$4" > "$WORK/state"; : > "$WORK/calls"
  got=0
  WORK="$WORK" SHUTDOWN="$5" BOOT="$6" SIMULATOR_OFF_TRIES=2 SIMULATOR_OFF_PAUSE=0 PATH="$WORK/bin:$PATH" bash "$HERE/ios-simulator.sh" "$2" "$3" > "$WORK/out" 2>&1 || got=1
  calls="$(grep -v '^list$' "$WORK/calls" | tr '\n' ' ' | sed 's/ $//' || true)"
  if [ "$got" = "$7" ] && [ "$calls" = "$8" ]; then echo "ok   $1"; else echo "FAIL $1: exit $got, calls '$calls'"; bad=1; fi
}
check "start: it is off"                               start   A Shutdown ok      ok      0 "boot"
check "start: it is already on"                        start   A Booted   ok      ok      0 ""
check "start: it can't start"                          start   A Shutdown ok      refused 1 "boot"
check "restart: it was on"                             restart A Booted   ok      ok      0 "shutdown boot bootstatus"
check "restart: refused, because it was already off"   restart A Shutdown refused ok      0 "shutdown boot bootstatus"
check "restart: refused, and it is still on"           restart A Booted   refused ok      1 "shutdown"
check "restart: refused, and it is turning off slowly" restart A "Shutting Down" refused ok 1 "shutdown"
check "restart: it doesn't start again"                restart A Booted   ok      refused 1 "shutdown boot"
check "restart: a simulator nobody knows"              restart X Booted   ok      ok      1 "shutdown"
exit "$bad"
