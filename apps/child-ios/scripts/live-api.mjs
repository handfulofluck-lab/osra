#!/usr/bin/env node
/**
 * The server half of the iOS live API test (roadmap 5.5 PR A2, #372). It runs against an API started on
 * the macOS runner from this checkout, never against a shared or deployed server.
 *
 *   node scripts/live-api.mjs setup    # seeded parent logs in, adds a child with consent, sets its rules, mints a code
 *   node scripts/live-api.mjs approve  # in the background during the XCTest run: the parent taps Allow (plan 2.7)
 *   node scripts/live-api.mjs verify   # after the XCTest run: the parent sees the agent's alert, location and applied rules version
 *
 * `setup` seeds through the API itself, as services/api/scripts/e2e.mjs does, and hands the tests their
 * inputs through $GITHUB_ENV as TEST_RUNNER_* variables (xcodebuild strips the prefix for the test
 * process). The pairing code is masked in the log. `verify` exits 1 unless the parent's alert list holds
 * the `screen_time_exceeded` alert the tests sent for that child, tagged with this run's marker.
 */
import { appendFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const API = process.env.API_BASE ?? "http://127.0.0.1:3000";
// The seed's development credentials (services/api/scripts/seed.ts, used when SEED_DEMO_PASSWORD is
// unset outside production); the same pair services/api/scripts/e2e.mjs logs in with.
const PARENT = { email: "demo@osratech.com", password: "CorrectHorseBatteryStaple!" };
const RUN_MARKER = process.env.OSRA_TEST_RUN_MARKER ?? "";
// What IntegrationTests/LiveAPITests.swift case 6 expects to sync. Keep the two in step.
const LIVE_RULES = {
  screenTime: {
    dailyLimitMinutes: 120, weekendLimitMinutes: 240, bedtimeEnabled: true, bedtimeStart: "21:30", bedtimeEnd: "06:45",
    schoolHoursEnabled: true,
    schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
  },
  webFilter: { blockedCategories: ["gambling"], allowedDomains: [], blockedDomains: ["blocked.example"], safeSearchEnforced: true },
  appRules: [
    { packageId: "com.example.blocked", appName: "Blocked", action: "block" },
    { packageId: "com.example.allowed", appName: "Allowed", action: "allow" },
  ],
  routines: [
    { name: "Homework", startTime: "16:00", endTime: "18:00", days: [1, 7], blockedApps: ["com.example.game"], allowedApps: [] },
  ],
  alwaysAllowedApps: [],
};

/**
 * #1749 (Codex's read of PR #1750): one request may not outlast this. Without a limit, a connection that
 * is accepted and then goes silent holds `fetch` (or the reading of the body) for ever, and the approver's
 * watch can neither report its last state nor give up at its deadline.
 */
export const REQUEST_TIMEOUT_MS = 15_000;

/** Builds `call` over a given `fetch`, so the test can hand it one that stalls. */
export function makeCall(fetchImpl = fetch, api = API) {
  return async function call(method, path, { token, body, timeoutMs = REQUEST_TIMEOUT_MS } = {}) {
    const limit = Math.max(1, Math.round(timeoutMs));
    const signal = AbortSignal.timeout(limit);
    const timedOut = () => ({ status: 0, data: null, error: `no answer within ${limit / 1000} s` });
    let res;
    try {
      res = await fetchImpl(`${api}${path}`, {
        method,
        headers: { ...(body ? { "content-type": "application/json" } : {}), ...(token ? { authorization: `Bearer ${token}` } : {}) },
        body: body ? JSON.stringify(body) : undefined,
        signal,
      });
    } catch (err) {
      if (signal.aborted) return timedOut();
      // #1749: no answer at all (connection refused or reset) is reported as status 0 with its reason,
      // not as an unhandled rejection that ends the script with a stack and no step named.
      return { status: 0, data: null, error: String(err?.cause?.code ?? err?.cause?.message ?? err?.message ?? err) };
    }
    let data = null;
    try { data = await res.json(); } catch { /* empty body */ }
    // A body that stalled is not an empty body: the status line alone must not pass for an answer.
    if (signal.aborted) return timedOut();
    return { status: res.status, data };
  };
}

const call = makeCall();

function fail(message) {
  console.error(`live-api: ${message}`);
  process.exit(1);
}

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/** How an answer reads in a log line: its status, or why there was none. */
export function describeAnswer(res) {
  return res.status === 0 ? `no answer (${res.error ?? "unknown"})` : `${res.status}`;
}

/**
 * #1749: what a slow macOS runner produces and a second try can cure. 503 is the API's own answer when a
 * database transaction ran past its limit (PR #1745, job 150440982067: 7.3 s against 5 s while the test
 * child was created); 0 is no answer at all. The product's limits are not changed for the test's sake.
 */
export const SETUP_RETRYABLE = new Set([0, 503]);
export const SETUP_RETRY_DELAY_MS = 3000;

/** Runs [attempt]; on a retryable answer says so, waits, and runs it exactly once more. Never a third time. */
export async function withOneRetry(label, attempt, { sleep = wait, log = console.log, delayMs = SETUP_RETRY_DELAY_MS } = {}) {
  const first = await attempt();
  if (!SETUP_RETRYABLE.has(first.status)) return first;
  log(`live-api: ${label} answered ${describeAnswer(first)}; trying once more in ${delayMs / 1000} s`);
  await sleep(delayMs);
  const second = await attempt();
  log(`live-api: ${label} answered ${describeAnswer(second)} on the second try`);
  return second;
}

async function login() {
  const res = await withOneRetry("seeded parent login", () => call("POST", "/v1/auth/login", { body: PARENT }));
  if (res.status !== 200 || !res.data?.token) fail(`seeded parent login answered ${describeAnswer(res)}`);
  return res.data.token;
}

function exportEnv(name, value, { secret = false } = {}) {
  if (secret) console.log(`::add-mask::${value}`);
  if (process.env.GITHUB_ENV) appendFileSync(process.env.GITHUB_ENV, `${name}=${value}\n`);
  console.log(`${name}=${secret ? "***" : value}`);
}

async function setup() {
  const token = await login();
  // #1749: each seeding call gets one more try on a 503 or no answer. A 503 here means the transaction was
  // rolled back, so the second try does not double anything.
  const child = await withOneRetry("creating the child", () => call("POST", "/v1/family/children", {
    token,
    body: { displayName: "iOS Live", birthDate: "2014-06-15", consent: { method: "sms_plus", jurisdiction: "US", childAgreed: true } },
  }));
  const childId = child.data?.child?.id ?? child.data?.id;
  if (child.status !== 201 || !childId) fail(`creating the child answered ${describeAnswer(child)}`);
  // The rules case (6) reads these back as the iPhone (5.5 PR C): one blocked app, one routine on Mon and Sun.
  const rules = await withOneRetry("setting the child's rules", () => call("PUT", `/v1/rules/${childId}`, { token, body: LIVE_RULES }));
  if (rules.status !== 200) fail(`setting the child's rules answered ${describeAnswer(rules)}`);
  const pair = await withOneRetry("minting a pairing code", () => call("POST", "/v1/devices/pair", { token, body: { childId } }));
  if (pair.status !== 201 || !/^\d{6}$/.test(pair.data?.code ?? "")) fail(`minting a pairing code answered ${describeAnswer(pair)}`);
  exportEnv("TEST_RUNNER_OSRA_TEST_API_BASE", API);
  exportEnv("TEST_RUNNER_OSRA_TEST_CHILD_ID", childId);
  exportEnv("TEST_RUNNER_OSRA_TEST_PAIR_CODE", pair.data.code, { secret: true });
  // The approver (below) reads the same code to find the claim on the parent's side.
  exportEnv("OSRA_TEST_PAIR_CODE", pair.data.code, { secret: true });
  exportEnv("OSRA_TEST_CHILD_ID", childId);
}

async function verify() {
  const childId = process.env.OSRA_TEST_CHILD_ID;
  if (!childId) fail("OSRA_TEST_CHILD_ID is not set (run setup first)");
  if (!RUN_MARKER) fail("OSRA_TEST_RUN_MARKER is not set");
  const token = await login();
  const list = await call("GET", `/v1/alerts?childId=${encodeURIComponent(childId)}&category=screen_time_exceeded`, { token });
  if (list.status !== 200 || !Array.isArray(list.data?.items)) fail(`GET /v1/alerts answered ${list.status}`);
  const mine = list.data.items.filter((a) => a.childId === childId && a.category === "screen_time_exceeded" && a.metadata?.run === RUN_MARKER);
  console.log(`alerts for the child: ${list.data.items.length}; from this run (metadata.run=${RUN_MARKER}): ${mine.length}`);
  for (const a of mine) console.log(`  ${a.category} severity=${a.severity} device=${a.deviceId ?? "none"} title="${a.title}"`);
  // The replay and the tampered and stale requests were refused, so exactly one alert landed.
  if (mine.length !== 1) fail(`expected exactly 1 alert from this run, found ${mine.length}`);
  if (!mine[0].deviceId) fail("the alert carries no deviceId: it was not attributed to the paired iPhone");
  // The claim said `platform: "ios"`: the device the parent sees must say so too.
  const devices = await call("GET", "/v1/devices", { token });
  const device = (devices.data?.devices ?? []).find((d) => d.id === mine[0].deviceId);
  console.log(`paired device as the parent sees it: platform=${device?.platform ?? "missing"}`);
  if (device?.platform !== "ios") fail(`the paired device's platform is ${JSON.stringify(device?.platform)}, expected "ios"`);
  // Case 9 (5.5 PR E): the point the locate_now uploaded, from the coordinate the job gave the simulator, and
  // the grant the telemetry upload reported.
  const lat = Number(process.env.OSRA_TEST_LAT);
  const lng = Number(process.env.OSRA_TEST_LNG);
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) fail("OSRA_TEST_LAT/OSRA_TEST_LNG are not set");
  const latest = await call("GET", `/v1/location/${encodeURIComponent(childId)}/latest`, { token });
  const point = latest.data?.latest;
  console.log(`latest location as the parent sees it: status=${latest.status} device=${point?.deviceId ?? "none"} lat=${point?.lat} lng=${point?.lng} accuracyM=${point?.accuracyM}`);
  if (latest.status !== 200 || !point) fail(`GET /v1/location/:childId/latest answered ${latest.status}`);
  if (point.deviceId !== mine[0].deviceId) fail("the point is not attributed to the paired iPhone");
  if (Math.abs(point.lat - lat) > 0.001 || Math.abs(point.lng - lng) > 0.001) {
    fail(`the point is ${point.lat},${point.lng}, expected the simulator's ${lat},${lng}`);
  }
  console.log(`paired device's location grant as the parent sees it: ${device?.locationGrant ?? "missing"}`);
  if (device?.locationGrant !== "background") fail(`locationGrant is ${JSON.stringify(device?.locationGrant)}, expected "background"`);
  // Case 10 (#475): the version the iPhone applied, as the parent's child endpoint reports it. setup's PUT
  // bumped it past the starting 1, and the phone applied that same version.
  const childRes = await call("GET", `/v1/family/children/${encodeURIComponent(childId)}`, { token });
  const { rulesVersion, appliedRulesVersion } = childRes.data ?? {};
  console.log(`rules version as the parent sees it: status=${childRes.status} rulesVersion=${rulesVersion} appliedRulesVersion=${appliedRulesVersion}`);
  if (childRes.status !== 200) fail(`GET /v1/family/children/:id answered ${childRes.status}`);
  if (!(rulesVersion >= 2)) fail(`rulesVersion is ${JSON.stringify(rulesVersion)}, expected at least 2 after setup's PUT`);
  if (appliedRulesVersion !== rulesVersion) fail(`appliedRulesVersion is ${JSON.stringify(appliedRulesVersion)}, expected ${rulesVersion}`);
  // Case 11 (ADR-0037, 5.5 PR B2): the group the phone reported, as the parent's device list shows it. Same values
  // as `LiveAPITests.liveGroup`.
  const groups = device?.setup?.groups;
  console.log(`app groups as the parent sees them: ${JSON.stringify(groups ?? null)}`);
  const want = { id: "6F1C2B8E-3D4A-4E5F-9A0B-1C2D3E4F5A6B", label: "Live group", apps: 3, categories: 1, sites: 2 };
  if (!Array.isArray(groups) || groups.length !== 1) fail(`setup.groups is ${JSON.stringify(groups)}, expected exactly one group`);
  for (const [k, v] of Object.entries(want)) {
    if (String(groups[0][k]).toLowerCase() !== String(v).toLowerCase()) fail(`setup.groups[0].${k} is ${JSON.stringify(groups[0][k])}, expected ${JSON.stringify(v)}`);
  }
  console.log("live-api: the parent sees the iOS agent's alert, location, applied rules version and app group");
}

/**
 * #1749: the approver waits as long as the pairing code lives (600 s). It used to give up after 300 s,
 * while case 1 kept polling until the code expired, so a claim that arrived late on a slow runner could
 * never be allowed.
 */
export const APPROVE_TIMEOUT_MS = 600_000;
export const APPROVE_PROGRESS_MS = 30_000;

/** An answer the approver waits through instead of stopping on: no answer, rate limited, or a server error. */
export function isTransient(status) {
  return status === 0 || status === 429 || status >= 500;
}

/**
 * Plan 2.7: the parent approves each new device. Case 1's claim waits for this: it watches the code from
 * the parent's side, checks the pending claim is the simulator's (`platform: "ios"`, the case's device
 * name), taps Allow, and returns. It throws rather than approving anything else.
 *
 * #1749 (main `7268e848`, job 150443793736: case 1 polled 202 for nine minutes and ended "expired", and
 * nothing said why the parent side never allowed it): a 5xx, a 429 or no answer no longer ends the wait,
 * it is logged and the watch goes on until the deadline; a progress line every 30 s shows the watch is
 * alive and what the claim last looked like; and every way out names the number of polls and the last
 * answer. Kept free of `process.exit` and of the real clock so the test can drive it.
 */
export async function waitForClaimAndApprove({
  call: callApi, code, token,
  now = Date.now, sleep = wait, log = console.log,
  timeoutMs = APPROVE_TIMEOUT_MS, pollMs = 1000, progressMs = APPROVE_PROGRESS_MS, requestMs = REQUEST_TIMEOUT_MS,
}) {
  const started = now();
  let polls = 0;
  let unusable = 0;
  let last = "no poll yet";
  let lastProgress = started;
  const seconds = () => Math.round((now() - started) / 1000);
  // One budget for the whole watch: every request and every pause below gets at most what is left of it,
  // so nothing in here (the polls, the Allow, its second try, the look at the claim after it) can run past
  // the deadline, and the give-up line with the last state is always reached.
  const left = () => timeoutMs - (now() - started);
  const gaveUp = () => new Error(`gave up: no claim was allowed within ${timeoutMs / 1000} s (${polls} polls, ${unusable} without a usable answer, last answer: ${last})`);
  const request = async (method, path) => {
    const budget = left();
    if (budget <= 0) throw gaveUp();
    return callApi(method, path, { token, timeoutMs: Math.min(requestMs, budget) });
  };
  const pause = async (ms) => {
    const budget = left();
    if (budget > 0) await sleep(Math.min(ms, budget));
  };
  const claimPath = `/v1/devices/pair/${code}/claim`;
  while (left() > 0) {
    const res = await request("GET", claimPath);
    polls += 1;
    if (res.status === 200) {
      last = `200, claim status ${JSON.stringify(res.data?.status ?? null)}`;
      if (res.data?.status === "pending") {
        log(`pending claim as the parent sees it: platform=${res.data.platform} deviceName=${res.data.deviceName}`);
        if (res.data.platform !== "ios" || res.data.deviceName !== "iOS live test") {
          throw new Error(`the pending claim is not the simulator's (after ${polls} polls, ${seconds()} s)`);
        }
        const path = `/v1/devices/pair/claims/${encodeURIComponent(res.data.claimId)}/approve`;
        let allow = await request("POST", path);
        last = `claim pending, the Allow answered ${describeAnswer(allow)}`;
        if (isTransient(allow.status)) {
          log(`live-api: approving the claim answered ${describeAnswer(allow)}; trying once more in ${pollMs / 1000} s`);
          await pause(pollMs);
          allow = await request("POST", path);
          last = `claim pending, the second Allow answered ${describeAnswer(allow)}`;
          if (allow.status !== 200) {
            // The first Allow may have been carried out with its answer lost; the second then finds the
            // claim already decided (409). Only the same claim, still the simulator's, and allowed counts.
            const check = await request("GET", claimPath);
            const same = check.status === 200 && check.data?.claimId === res.data.claimId
              && check.data.platform === "ios" && check.data.deviceName === "iOS live test";
            if (same && (check.data.status === "approved" || check.data.status === "paired")) {
              log(`live-api: the second Allow answered ${describeAnswer(allow)}, and the claim reads ${check.data.status}: the first Allow had gone through. After ${polls} polls, ${seconds()} s`);
              return { polls, unusable };
            }
            log(`live-api: after the second Allow the claim reads ${check.status === 200 ? JSON.stringify(check.data?.status ?? null) : describeAnswer(check)}`);
          }
        }
        if (allow.status !== 200) {
          throw new Error(`approving the claim answered ${describeAnswer(allow)} (after ${polls} polls, ${seconds()} s)`);
        }
        log(`live-api: the parent allowed the iPhone after ${polls} polls, ${seconds()} s`);
        return { polls, unusable };
      }
    } else if (isTransient(res.status)) {
      unusable += 1;
      last = describeAnswer(res);
      log(`live-api: watching the claim answered ${last} at ${seconds()} s; still watching`);
    } else {
      const hint = res.status === 404 ? " (404 means the pairing code is unknown or has expired)" : "";
      throw new Error(`watching the claim answered ${res.status}${hint} after ${polls} polls, ${seconds()} s; last answer before it: ${last}`);
    }
    if (now() - lastProgress >= progressMs) {
      lastProgress = now();
      log(`live-api: still waiting for the iPhone's claim at ${seconds()} s: ${polls} polls, ${unusable} without a usable answer, last answer: ${last}`);
    }
    await pause(pollMs);
  }
  throw gaveUp();
}

async function approve() {
  const code = process.env.OSRA_TEST_PAIR_CODE;
  if (!code) fail("OSRA_TEST_PAIR_CODE is not set (run setup first)");
  const token = await login();
  console.log("live-api: the parent is signed in and watching for the iPhone's claim");
  try {
    await waitForClaimAndApprove({ call, code, token });
  } catch (err) {
    fail(err.message);
  }
}

// Only when run as a script: the test imports the helpers above without starting a mode.
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const mode = process.argv[2];
  if (mode === "setup") await setup();
  else if (mode === "approve") await approve();
  else if (mode === "verify") await verify();
  else fail("usage: live-api.mjs setup|approve|verify");
}
