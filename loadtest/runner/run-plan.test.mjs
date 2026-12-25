// The load-test runner's failover drill and outcomes, run for real in bash with a fake clock. `aws`, `date`, `sleep`
// and the readiness request are stand-ins on PATH: no AWS call, no failover. Run: node --test loadtest/runner/run-plan.test.mjs
//
// Mutants, each caught below: count the first `available` as the database's return; take the API's first good answer
// as recovery instead of a steady minute; let a refused or skipped step end with exit 0; force the failover although
// the API was not ready before; take the API's answer from when it was asked, or the database's from when it arrived;
// count an answer that arrives after the watch has ended.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { describe, test } from "node:test";
import { fileURLToPath } from "node:url";

const RUNNER = join(dirname(fileURLToPath(import.meta.url)), "run-plan.sh");
const START = Date.UTC(2026, 11, 1, 10, 0, 0) / 1000;
const at = (s) => new Date((START + s) * 1000).toISOString().replace(".000Z", "Z");

// Seconds since the reboot request decide what the stand-ins answer; before it everything is well.
const STUBS = {
  date: `for a in "$@"; do [ "$a" = -d ] && exec "$REAL_DATE" "$@"; done
exec "$REAL_DATE" -u -d "@$(cat "$F/clock")" "\${@: -1}"`,
  sleep: `echo $(( $(cat "$F/clock") + $1 )) >"$F/clock"`,
  // \`timeout 5 bash -c <readiness request>\`. API_BAD: "from-to from-to ..." in seconds after the request.
  timeout: `[ -n "$REAL_PROBE" ] && exec "$REAL_TIMEOUT" "$@"
[ -f "$F/rebooted" ] || exit "$API_BEFORE"
t=$(( $(cat "$F/clock") - $(cat "$F/rebooted") ))
for w in $API_BAD; do [ "$t" -ge "\${w%-*}" ] && [ "$t" -lt "\${w#*-}" ] && exit 1; done
# API_SLOW "from:seconds": the first good answer asked for at or after \`from\` takes that long.
if [ -n "$API_SLOW" ] && [ "$t" -ge "\${API_SLOW%:*}" ] && [ ! -f "$F/slow" ]; then
  touch "$F/slow"; echo $(( $(cat "$F/clock") + \${API_SLOW#*:} )) >"$F/clock"
fi
exit 0`,
  aws: `while [ "\${1#--cli-}" != "$1" ]; do shift 2; done
echo "$1 $2" >>"$F/calls"
case "$1 $2" in
  "rds describe-db-instances")
    [ -f "$F/rebooted" ] || { printf 'available\\tzone-a\\n'; exit; }
    t=$(( $(cat "$F/clock") - $(cat "$F/rebooted") ))
    if [ "$t" -ge "\${DB_AWAY%-*}" ] && [ "$t" -lt "\${DB_AWAY#*-}" ]; then printf 'rebooting\\tzone-a\\n'
    elif [ "$t" -lt "\${DB_AWAY#*-}" ]; then printf 'available\\tzone-a\\n'
    else
      printf 'available\\tzone-b\\n'
      [ -f "$F/db-back" ] || { touch "$F/db-back"; echo $(( $(cat "$F/clock") + DB_SLOW )) >"$F/clock"; }
    fi ;;
  "rds reboot-db-instance") [ -z "$REFUSE" ] || { echo denied >&2; exit 254; }; cp "$F/clock" "$F/rebooted" ;;
  "ecs run-task") echo "arn:task/one" ;;
  "ecs describe-tasks") case "$*" in *length*) echo 0 ;; *) printf 'arn:task/one\\t%s\\tdone\\n' "$K6_EXIT" ;; esac ;;
  "ecs describe-services") case "$*" in *unhealthy*) echo 2 ;; *) printf '2\\t2\\n' ;; esac ;;
  "logs filter-log-events") printf '1\\n1\\n' ;;
esac`,
};

async function run(plan, env = {}) {
  const dir = mkdtempSync(join(tmpdir(), "run-plan-"));
  try {
    for (const [name, body] of Object.entries(STUBS)) {
      writeFileSync(join(dir, name), `#!/bin/bash\n${body}\n`);
      chmodSync(join(dir, name), 0o755);
    }
    writeFileSync(join(dir, "clock"), String(START));
    writeFileSync(join(dir, "calls"), "");
    const child = spawn("bash", ["-c", readFileSync(RUNNER, "utf8")], {
      env: {
        PATH: `${dir}:${process.env.PATH}`, F: dir, TMPDIR: dir, REAL_DATE: "/bin/date", REAL_TIMEOUT: "/usr/bin/timeout",
        CLUSTER: "c", API_TASKDEF: "a", K6_TASKDEF: "k", SUBNETS: "s", API_SG: "g", K6_SG: "g", LOG_GROUP: "l", SERVICE: "svc",
        RDS_ID: "db", API_URL: "http://lb.test", RUN_ID: "R1", PLAN: plan, DEADLINE_UTC: "2026-12-01T14:00:00",
        API_BEFORE: "0", API_BAD: "", API_SLOW: "", DB_SLOW: "0", DB_AWAY: "10-90", K6_EXIT: "0", REFUSE: "", REAL_PROBE: "", ...env,
      },
    });
    let out = "";
    child.stdout.on("data", (d) => { out += d; });
    child.stderr.on("data", (d) => { out += d; });
    const code = await new Promise((resolve) => child.on("close", resolve));
    const outcomes = out.split("\n").filter((l) => l.includes(" OUTCOME ")).map((l) => JSON.parse(l.split(" OUTCOME ")[1]));
    return { code, out, outcomes, calls: readFileSync(join(dir, "calls"), "utf8") };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
const drill = async (env, plan = "failover") => {
  const r = await run(plan, env);
  return { ...r, drill: r.outcomes.find((o) => o.kind === "failover") };
};
/** The watch looks every second and asks AWS every three, so a time may be a few seconds after the event. */
const near = (iso, seconds) => {
  const late = Date.parse(iso) / 1000 - (START + 2 + seconds); // the three checks before the request take 2 s
  assert.ok(late >= 0 && late <= 4, `${iso} is ${late} s after ${at(2 + seconds)}`);
};

// Each case has its own folder and clock, so they run side by side.
describe("load-test runner", { concurrency: 4 }, () => {
test("recovered in time: the plan passes and every time is there", async () => {
  const r = await drill({ API_BAD: "12-130" });
  assert.equal(r.code, 0, r.out);
  assert.equal(r.drill.outcome, "ok");
  assert.equal(r.drill.requested_at, at(2));
  near(r.drill.db_available_at, 90);
  near(r.drill.api_degraded_at, 12);
  near(r.drill.api_recovered_at, 130);
  assert.ok(Math.abs(r.drill.api_after_db_s - 40) <= 4);
  assert.deepEqual([r.drill.zone_before, r.drill.zone_after, r.drill.unhealthy_events, r.drill.pools_replaced], ["zone-a", "zone-b", 2, 2]);
  assert.match(r.out, /DONE runner R1: passed\n$/);
});

test("recovered later than two minutes after the database: not passed", async () => {
  const r = await drill({ API_BAD: "12-300" });
  assert.equal(r.code, 1);
  assert.deepEqual([r.drill.outcome, r.drill.reason], ["failed", "recovered_too_late"]);
  assert.ok(r.drill.api_after_db_s > 200);
});

test("a slow first good answer counts from when it arrived, not from when it was asked", async () => {
  const r = await drill({ API_BAD: "10-209", API_SLOW: "209:4" });
  assert.deepEqual([r.code, r.drill.outcome, r.drill.reason], [1, "failed", "recovered_too_late"]);
  assert.equal(r.drill.api_recovered_at, at(2 + 213));
});

test("a slow answer about the database does not shorten the API's time", async () => {
  const r = await drill({ API_BAD: "10-214", DB_SLOW: "6" });
  near(r.drill.db_available_at, 90);
  assert.deepEqual([r.code, r.drill.outcome, r.drill.reason], [1, "failed", "recovered_too_late"]);
});

test("an answer that arrives after the watch has ended does not complete the steady minute", async () => {
  // The watch ends at 10:04:24, 262 s after the request; the answer asked for at 259 s arrives at 263 s.
  const r = await drill({ API_BAD: "12-200", API_SLOW: "259:4", DEADLINE_UTC: "2026-12-01T10:05:24" });
  assert.deepEqual([r.code, r.drill.outcome, r.drill.reason], [1, "timed_out", "api_not_back"]);
});

test("one good answer between misses is not recovery", async () => {
  const r = await drill({ API_BAD: "12-100 101-150 170-190" });
  near(r.drill.api_recovered_at, 190);
  assert.equal(r.drill.outcome, "ok");
});

test("the API back before RDS says so counts as zero seconds", async () => {
  const r = await drill({ API_BAD: "12-60" });
  assert.deepEqual([r.drill.outcome, r.drill.api_after_db_s], ["ok", 0]);
});

test("the API never comes back: timed out, with the database's time kept", async () => {
  const r = await drill({ API_BAD: "12-99999" });
  assert.equal(r.code, 1);
  assert.deepEqual([r.drill.outcome, r.drill.reason, r.drill.api_recovered_at, r.drill.api_after_db_s], ["timed_out", "api_not_back", null, null]);
  near(r.drill.db_available_at, 90);
});

test("the database never comes back: timed out", async () => {
  const r = await drill({ API_BAD: "12-99999", DB_AWAY: "10-99999" });
  assert.deepEqual([r.code, r.drill.outcome, r.drill.reason], [1, "timed_out", "database_not_back"]);
});

test("nothing seen means inconclusive, never passed", async () => {
  const quietApi = await drill({});
  assert.deepEqual([quietApi.code, quietApi.drill.outcome, quietApi.drill.reason], [3, "inconclusive", "api_never_seen_degraded"]);
  const quietDb = await drill({ DB_AWAY: "0-0", API_BAD: "12-40" });
  assert.deepEqual([quietDb.code, quietDb.drill.outcome, quietDb.drill.reason], [3, "inconclusive", "database_never_seen_away"]);
});

test("no failover is forced when the API was not ready before", async () => {
  const r = await drill({ API_BEFORE: "1" });
  assert.deepEqual([r.code, r.drill.outcome, r.drill.reason], [3, "inconclusive", "api_not_ready_before"]);
  assert.doesNotMatch(r.calls, /reboot-db-instance/);
});

test("a refused reboot, a step skipped at the deadline and an unknown step do not pass", async () => {
  const refused = await drill({ REFUSE: "1" });
  assert.deepEqual([refused.code, refused.drill.outcome], [1, "refused"]);
  const skipped = await drill({ DEADLINE_UTC: "2026-12-01T10:03:00" });
  assert.deepEqual([skipped.code, skipped.drill.outcome, skipped.drill.reason], [1, "skipped", "deadline"]);
  assert.equal((await run("wait failoverr")).code, 1);
});

test("the drill stops watching before the deadline", async () => {
  const r = await drill({ API_BAD: "12-99999", DEADLINE_UTC: "2026-12-01T10:06:00" });
  assert.equal(r.drill.outcome, "timed_out");
  const ended = Date.parse(r.out.split("\n").find((l) => l.includes(" OUTCOME ")).split(" ")[0]) / 1000;
  assert.ok(ended <= START + 300 + 5, String(ended - START));
});

test("the generators' results are kept whatever the drill came to, and a crossed threshold is a result", async () => {
  const r = await drill({ REFUSE: "1", K6_EXIT: "99" }, "run:steady:100:1:BG=1 failover wait");
  assert.deepEqual(r.outcomes.map((o) => [o.kind, o.outcome]), [["failover", "refused"], ["run", "ok"]]);
  assert.equal(r.outcomes[1].thresholds_crossed, 1);
  const died = await run("run:steady:100:1", { K6_EXIT: "137" });
  assert.deepEqual([died.code, died.outcomes[0].outcome, died.outcomes[0].ended_early], [1, "failed", 1]);
});

test("the readiness request itself: 200 is ready, 503 is not", async () => {
  let status = 200;
  const asked = [];
  const server = createServer((req, res) => { asked.push(req.url); res.writeHead(status).end("{}"); });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const env = { REAL_PROBE: "1", REFUSE: "1", API_URL: `http://127.0.0.1:${server.address().port}` };
  try {
    assert.equal((await drill(env)).drill.outcome, "refused"); // ready three times, so it went on to the request
    assert.deepEqual(asked, ["/health/ready", "/health/ready", "/health/ready"]);
    status = 503;
    assert.equal((await drill(env)).drill.reason, "api_not_ready_before");
  } finally {
    server.close();
  }
});
});
