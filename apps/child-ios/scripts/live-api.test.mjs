#!/usr/bin/env node
/**
 * #1749: the parent side of the iPhone real-API job, driven without an API, a clock or a simulator.
 * Run: node --test apps/child-ios/scripts/live-api.test.mjs  (the workflow-lint job runs it).
 *
 * Mutants, each fails at least one row:
 * - `withOneRetry` retrying while the answer is retryable (a loop): "never a third time" fails.
 * - `withOneRetry` retrying on any non-2xx: "a refusal is not retried" fails.
 * - the approver stopping on a 503 as it used to: "a 503 and a dropped connection do not end the watch" fails.
 * - the approver approving whatever is pending: "a claim that is not the simulator's is never allowed" fails.
 * - the 300 s deadline restored: "the watch lasts as long as the code" fails.
 * - the give-up message without the last answer: "giving up names the polls and the last answer" fails.
 */
import assert from "node:assert/strict";
import { test } from "node:test";
import {
  APPROVE_TIMEOUT_MS, SETUP_RETRYABLE, describeAnswer, isTransient, waitForClaimAndApprove, withOneRetry,
} from "./live-api.mjs";

const CODE = "000000"; // a made-up pairing code; nothing here talks to an API

/** A clock the test owns: `sleep` moves it, nothing waits for real. */
function fakeClock() {
  let t = 1_000_000;
  return { now: () => t, sleep: async (ms) => { t += ms; } };
}

/** An API that answers the claim watch from a script, then repeats its last answer. */
function scriptedApi(answers, { approve = [{ status: 200, data: {} }] } = {}) {
  const calls = [];
  const approvals = [...approve];
  let i = 0;
  const call = async (method, path) => {
    calls.push(`${method} ${path}`);
    if (method === "POST") return approvals.length > 1 ? approvals.shift() : approvals[0];
    const answer = answers[Math.min(i, answers.length - 1)];
    i += 1;
    return answer;
  };
  return { call, calls, approvalsSent: () => calls.filter((c) => c.startsWith("POST ")).length };
}

const waiting = { status: 200, data: { status: "waiting" } };
const pending = { status: 200, data: { status: "pending", platform: "ios", deviceName: "iOS live test", claimId: "claim-1" } };

test("withOneRetry: a good answer is returned at once, with no wait", async () => {
  let attempts = 0;
  const slept = [];
  const res = await withOneRetry("x", async () => { attempts += 1; return { status: 201 }; }, { sleep: async (ms) => slept.push(ms), log: () => {} });
  assert.equal(res.status, 201);
  assert.equal(attempts, 1);
  assert.deepEqual(slept, []);
});

test("withOneRetry: a 503 gets one more try after the delay, and the second answer is the result", async () => {
  const answers = [{ status: 503 }, { status: 201 }];
  const slept = [];
  const lines = [];
  const res = await withOneRetry("creating the child", async () => answers.shift(), { sleep: async (ms) => slept.push(ms), log: (l) => lines.push(l), delayMs: 3000 });
  assert.equal(res.status, 201);
  assert.deepEqual(slept, [3000]);
  assert.match(lines[0], /creating the child answered 503; trying once more in 3 s/);
  assert.match(lines[1], /answered 201 on the second try/);
});

test("withOneRetry: never a third time", async () => {
  let attempts = 0;
  const res = await withOneRetry("x", async () => { attempts += 1; return { status: 503 }; }, { sleep: async () => {}, log: () => {} });
  assert.equal(attempts, 2);
  assert.equal(res.status, 503, "the caller still sees the failure and stops the job");
});

test("withOneRetry: no answer at all is retried once; a refusal is not retried", async () => {
  assert.deepEqual([...SETUP_RETRYABLE].sort(), [0, 503]);
  let attempts = 0;
  await withOneRetry("x", async () => { attempts += 1; return attempts === 1 ? { status: 0, error: "ECONNRESET" } : { status: 200 }; }, { sleep: async () => {}, log: () => {} });
  assert.equal(attempts, 2);
  for (const status of [400, 401, 403, 404, 409, 428, 429, 500]) {
    let tries = 0;
    const res = await withOneRetry("x", async () => { tries += 1; return { status }; }, { sleep: async () => {}, log: () => {} });
    assert.equal(tries, 1, `${status} must not be retried by setup`);
    assert.equal(res.status, status);
  }
});

test("describeAnswer and isTransient", () => {
  assert.equal(describeAnswer({ status: 503 }), "503");
  assert.equal(describeAnswer({ status: 0, error: "ECONNREFUSED" }), "no answer (ECONNREFUSED)");
  for (const s of [0, 429, 500, 502, 503, 504]) assert.equal(isTransient(s), true, `${s}`);
  for (const s of [200, 202, 400, 401, 403, 404, 409]) assert.equal(isTransient(s), false, `${s}`);
});

test("approver: allows the simulator's pending claim once", async () => {
  const clock = fakeClock();
  const api = scriptedApi([waiting, waiting, pending]);
  const lines = [];
  const out = await waitForClaimAndApprove({ call: api.call, code: CODE, token: "t", ...clock, log: (l) => lines.push(l) });
  assert.equal(out.polls, 3);
  assert.equal(api.approvalsSent(), 1);
  assert.equal(api.calls.at(-1), "POST /v1/devices/pair/claims/claim-1/approve");
  assert.ok(lines.some((l) => /the parent allowed the iPhone after 3 polls/.test(l)));
});

test("approver: a 503 and a dropped connection do not end the watch", async () => {
  const clock = fakeClock();
  const api = scriptedApi([{ status: 503 }, { status: 0, error: "ECONNRESET" }, { status: 429 }, waiting, pending]);
  const lines = [];
  const out = await waitForClaimAndApprove({ call: api.call, code: CODE, token: "t", ...clock, log: (l) => lines.push(l) });
  assert.equal(out.polls, 5);
  assert.equal(out.unusable, 3);
  assert.equal(api.approvalsSent(), 1);
  assert.ok(lines.some((l) => /watching the claim answered 503 at 0 s; still watching/.test(l)));
  assert.ok(lines.some((l) => /watching the claim answered no answer \(ECONNRESET\)/.test(l)));
});

test("approver: a claim that is not the simulator's is never allowed", async () => {
  for (const data of [
    { status: "pending", platform: "android", deviceName: "iOS live test", claimId: "c" },
    { status: "pending", platform: "ios", deviceName: "Someone's iPhone", claimId: "c" },
  ]) {
    const api = scriptedApi([{ status: 200, data }]);
    await assert.rejects(
      waitForClaimAndApprove({ call: api.call, code: CODE, token: "t", ...fakeClock(), log: () => {} }),
      /the pending claim is not the simulator's \(after 1 polls/,
    );
    assert.equal(api.approvalsSent(), 0);
  }
});

test("approver: an expired or unknown code stops at once and says what 404 means", async () => {
  const api = scriptedApi([waiting, { status: 404 }]);
  await assert.rejects(
    waitForClaimAndApprove({ call: api.call, code: CODE, token: "t", ...fakeClock(), log: () => {} }),
    /watching the claim answered 404 \(404 means the pairing code is unknown or has expired\) after 2 polls, 1 s; last answer before it: 200, claim status "waiting"/,
  );
  assert.equal(api.approvalsSent(), 0);
});

test("approver: the Allow gets one more try on a 503, and a second failure is reported", async () => {
  const ok = scriptedApi([pending], { approve: [{ status: 503 }, { status: 200, data: {} }] });
  await waitForClaimAndApprove({ call: ok.call, code: CODE, token: "t", ...fakeClock(), log: () => {} });
  assert.equal(ok.approvalsSent(), 2);
  const bad = scriptedApi([pending], { approve: [{ status: 503 }, { status: 503 }] });
  await assert.rejects(
    waitForClaimAndApprove({ call: bad.call, code: CODE, token: "t", ...fakeClock(), log: () => {} }),
    /approving the claim answered 503 \(after 1 polls/,
  );
  assert.equal(bad.approvalsSent(), 2, "never a third Allow");
  const refused = scriptedApi([pending], { approve: [{ status: 409 }] });
  await assert.rejects(
    waitForClaimAndApprove({ call: refused.call, code: CODE, token: "t", ...fakeClock(), log: () => {} }),
    /approving the claim answered 409/,
  );
  assert.equal(refused.approvalsSent(), 1, "a refusal is not retried");
});

test("approver: the watch lasts as long as the code, and giving up names the polls and the last answer", async () => {
  assert.equal(APPROVE_TIMEOUT_MS, 600_000, "a pairing code lives 600 s; the approver must not leave first");
  const clock = fakeClock();
  const started = clock.now();
  const api = scriptedApi([waiting]);
  const lines = [];
  await assert.rejects(
    waitForClaimAndApprove({ call: api.call, code: CODE, token: "t", ...clock, log: (l) => lines.push(l) }),
    /gave up: no claim was allowed within 600 s \(600 polls, 0 without a usable answer, last answer: 200, claim status "waiting"\)/,
  );
  assert.equal(clock.now() - started, 600_000);
  assert.equal(api.approvalsSent(), 0);
  // A line every 30 s shows the watch was alive: at 30 s, 60 s and so on up to 570 s.
  const progress = lines.filter((l) => /still waiting for the iPhone's claim at \d+ s: \d+ polls/.test(l));
  assert.equal(progress.length, 19);
  assert.match(progress[0], /at 30 s: 31 polls, 0 without a usable answer, last answer: 200, claim status "waiting"/);
});

test("approver: the pairing code never appears in a log line", async () => {
  const lines = [];
  const api = scriptedApi([{ status: 503 }, waiting, pending]);
  await waitForClaimAndApprove({ call: api.call, code: "424242", token: "t", ...fakeClock(), log: (l) => lines.push(l) });
  await assert.rejects(waitForClaimAndApprove({ call: scriptedApi([{ status: 404 }]).call, code: "424242", token: "t", ...fakeClock(), log: (l) => lines.push(l) }), (err) => {
    lines.push(err.message);
    return true;
  });
  assert.ok(lines.length > 3);
  for (const line of lines) assert.ok(!line.includes("424242"), line);
});
