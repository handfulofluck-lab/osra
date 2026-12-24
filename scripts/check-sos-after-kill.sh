#!/usr/bin/env bash
# An SOS that was pressed must be sent, also when the app is killed during the countdown and nobody opens it again
# (`restart`: also when the phone restarts). An instrumentation test presses the button; the alert is awaited here, on a
# small server outside the phone. Run from apps/child-android.
set -u
app=com.osratech.child
row=com.familyshield.agent.escape.EmergencyScreensInstrumentedTest#aSavedPressIsSentWithoutItsCountdown
mode=${1:-kill}
port=8899
alerts=$(mktemp)
fail() { printf '%s\n' "${out:-}"; adb logcat -d -v time | grep -E 'OsraSosKill|Sos[A-Z]|TestRunner|AndroidRuntime|WM-' | tail -60; echo "::error::$1"; exit 1; }
forward() { adb reverse "tcp:$port" "tcp:$port" > /dev/null; }

./gradlew :app:assemblePlayDebug :app:assemblePlayDebugAndroidTest --console=plain -q || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/play/debug/*.apk | head -1)" > /dev/null || exit 1
adb install -r -g -t "$(ls app/build/outputs/apk/androidTest/play/debug/*.apk | head -1)" > /dev/null || exit 1
python3 - "$port" "$alerts" <<'PY' &
import http.server, json, sys
class Server(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if "/v1/alerts" in self.path and json.loads(body).get("category") == "sos":
            alert = json.loads(body)
            with open(sys.argv[2], "a") as out:
                out.write(alert["dedupeKey"] + " " + alert["metadata"]["tappedAt"] + "\n")
        self.do_GET()
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"ok":true}')
    def log_message(self, *args):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Server).serve_forever()
PY
server=$!
trap 'kill $server; adb shell settings delete secure enabled_accessibility_services > /dev/null; adb uninstall $app.test > /dev/null; adb uninstall $app > /dev/null' EXIT
forward
adb logcat -c
if [ "$mode" = restart ]; then
  adb shell am instrument -w -r -e restart true -e alertServer "http://127.0.0.1:$port/" -e class "$row" "$app.test/androidx.test.runner.AndroidJUnitRunner" > /dev/null 2>&1 &
  for _ in $(seq 1 300); do adb logcat -d -s OsraSosKill:I | grep -q 'counting and saved' && break; sleep 0.2; done
else
  out=$(adb shell am instrument -w -r -e alertServer "http://127.0.0.1:$port/" -e class "$row" "$app.test/androidx.test.runner.AndroidJUnitRunner" 2>&1 | tr -d '\r')
fi
adb logcat -d -s OsraSosKill:I | grep -q 'counting and saved' || fail "the countdown never ran, so nothing was proven"
[ -s "$alerts" ] && fail "the alert left before the countdown was cut off"
if [ "$mode" = restart ]; then
  before=$(adb shell cat /proc/sys/kernel/random/boot_id)
  adb reboot
  for _ in $(seq 1 90); do
    sleep 2
    now=$(adb shell cat /proc/sys/kernel/random/boot_id 2> /dev/null)
    [ -n "$now" ] && [ "$now" != "$before" ] && [ "$(adb shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ] && break
  done
  forward
  adb shell wm dismiss-keyguard
fi
for _ in $(seq 1 240); do [ -s "$alerts" ] && break; sleep 0.5; done
[ -s "$alerts" ] || fail "the saved press was not sent within two minutes"
arrived=$(adb shell date +%s%3N | tr -d '\r')
pressed=$(date -d "$(head -1 "$alerts" | cut -d' ' -f2)" +%s%3N)
adb logcat -d -b main,system,events -v time | grep -E "OsraSosKill|am_proc_start.*osratech|am_kill.*osratech|am_proc_died.*osratech|am_schedule_service_restart.*osratech|Start proc.*osratech|WM-|SosPendingRequeue|SosRetryWorker|Scheduling restart.*osratech|job.*osratech" | tail -40 | cut -c1-220
sleep 15
[ "$(cut -d' ' -f1 "$alerts" | sort -u | wc -l)" = 1 ] || fail "one press must be one alert"
echo "PASS: SOS pressed, $mode during the countdown, one alert $((arrived - pressed)) ms after the press"
