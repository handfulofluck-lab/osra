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
 * - `call` without its request limit: the two "stalls" rows never finish (the runner's timeout fails them).
 * - a stalled body passed off as an empty one (no check after reading it): "a body that stalls" fails.
 * - a poll given the whole request limit instead of what is left of the watch: "no poll outlasts the watch" fails.
 * - the Allow, its second try, the pause before it or the look after it given a full request limit instead of
 *   what is left of the watch: "a claim first seen near the deadline" fails.
 * - no look at the claim after a second Allow fails: "a lost Allow answer" fails.
 * - that look accepting any claim, or any state: "a lost Allow answer" fails on its three refusal cases.
 */
import assert from "node:assert/strict";
import { test } from "node:test";
import {
  APPROVE_TIMEOUT_MS, REQUEST_TIMEOUT_MS, SETUP_RETRYABLE, describeAnswer, isTransient, makeCall, waitForClaimAndApprove,
  withOneRetry,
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

/**
 * A promise that never settles on its own, only when the request's signal aborts it. A real stalled request
 * holds a socket open; here a timer stands in for it, because the signal's own timer does not keep Node alive.
 */
function untilAborted(signal) {
  return new Promise((_resolve, reject) => {
    const socket = setTimeout(() => {}, 60_000);
    signal.addEventListener("abort", () => { clearTimeout(socket); reject(signal.reason); }, { once: true });
  });
}

/** A `fetch` that never answers. */
function stalledFetch() {
  return (_url, { signal }) => untilAborted(signal);
}

test("call: a request that stalls is given up at its limit and reported as no answer", { timeout: 5000 }, async () => {
  const call = makeCall(stalledFetch(), "http://api.invalid");
  const res = await call("GET", "/v1/anything", { timeoutMs: 40 });
  assert.equal(res.status, 0);
  assert.match(res.error, /^no answer within 0\.04 s$/);
  assert.equal(isTransient(res.status), true, "the watch goes on after it");
  assert.equal(REQUEST_TIMEOUT_MS, 15_000);
});

test("call: a body that stalls is no answer, not an empty 200", { timeout: 5000 }, async () => {
  const fetchImpl = async (_url, { signal }) => ({
    status: 200,
    json: () => untilAborted(signal),
  });
  const res = await makeCall(fetchImpl, "http://api.invalid")("GET", "/v1/anything", { timeoutMs: 40 });
  assert.equal(res.status, 0);
  assert.match(res.error, /no answer within/);
});

test("call: an answer inside the limit is passed through, and a refused connection keeps its reason", async () => {
  const ok = await makeCall(async () => ({ status: 201, json: async () => ({ id: "x" }) }), "http://api.invalid")("POST", "/v1/x", { body: {} });
  assert.deepEqual(ok, { status: 201, data: { id: "x" } });
  const refused = await makeCall(async () => { throw Object.assign(new Error("fetch failed"), { cause: { code: "ECONNREFUSED" } }); }, "http://api.invalid")("GET", "/v1/x");
  assert.deepEqual(refused, { status: 0, data: null, error: "ECONNREFUSED" });
});

test("approver: no poll outlasts the watch, even when every request stalls to its limit", async () => {
  const clock = fakeClock();
  const started = clock.now();
  const limits = [];
  // Every request takes all the time it is allowed and then reports no answer, as a stalled one does.
  const call = async (_method, _path, { timeoutMs }) => {
    limits.push(timeoutMs);
    await clock.sleep(timeoutMs);
    return { status: 0, data: null, error: `no answer within ${timeoutMs / 1000} s` };
  };
  await assert.rejects(
    waitForClaimAndApprove({ call, code: CODE, token: "t", ...clock, log: () => {} }),
    /gave up: no claim was allowed within 600 s \(\d+ polls, \d+ without a usable answer, last answer: no answer \(no answer within/,
  );
  assert.equal(clock.now() - started, APPROVE_TIMEOUT_MS, "the watch ended exactly at its deadline");
  assert.ok(limits.every((l) => l > 0 && l <= REQUEST_TIMEOUT_MS), "each poll is bounded by the request limit");
  assert.ok(limits.at(-1) < REQUEST_TIMEOUT_MS, "the last poll got only what was left of the watch");
});

/** The Allow is carried out but its answer is lost; the second Allow finds the claim decided; the claim then reads [after]. */
function lostAllowApi(after, secondAllow = { status: 409, data: { error: "claim_not_pending" } }) {
  const calls = [];
  let allows = 0;
  const call = async (method, path) => {
    calls.push(`${method} ${path}`);
    if (method === "POST") {
      allows += 1;
      return allows === 1 ? { status: 0, data: null, error: "ECONNRESET" } : secondAllow;
    }
    return allows === 0 ? pending : after;
  };
  return { call, calls, allows: () => allows };
}

test("approver: a lost Allow answer is confirmed on the same claim before it counts as a failure", async () => {
  const run = (api, lines = []) => waitForClaimAndApprove({ call: api.call, code: CODE, token: "t", ...fakeClock(), log: (l) => lines.push(l) });
  for (const state of ["approved", "paired"]) {
    const lines = [];
    const api = lostAllowApi({ status: 200, data: { ...pending.data, status: state } });
    await run(api, lines);
    assert.equal(api.allows(), 2, "never a third Allow");
    assert.equal(api.calls.at(-1), `GET /v1/devices/pair/${CODE}/claim`, "the claim was read again after the second Allow");
    assert.ok(lines.some((l) => l.includes(`the claim reads ${state}: the first Allow had gone through`)), lines.join("\n"));
  }
  // The same lost answer followed by a 503 instead of a 409 is confirmed the same way.
  await run(lostAllowApi({ status: 200, data: { ...pending.data, status: "approved" } }, { status: 503 }));
  // Not confirmed: another claim, another device, a refusal, a claim still pending, or no answer to the look.
  const notConfirmed = [
    { status: 200, data: { ...pending.data, status: "approved", claimId: "claim-2" } },
    { status: 200, data: { ...pending.data, status: "approved", deviceName: "Someone's phone" } },
    { status: 200, data: { ...pending.data, status: "approved", platform: "android" } },
    { status: 200, data: { ...pending.data, status: "denied" } },
    pending,
    { status: 503 },
  ];
  for (const after of notConfirmed) {
    await assert.rejects(run(lostAllowApi(after)), /approving the claim answered 409 \(after 1 polls/, JSON.stringify(after));
  }
});

test("approver: a claim first seen near the deadline cannot carry the watch past it", async () => {
  // Every step gets one budget. The claim turns pending with 1 ms of a 100 ms watch left; each request then
  // takes all the time it is allowed, as a stalled one does.
  const scenario = async (allowAnswer) => {
    const clock = fakeClock();
    const started = clock.now();
    const given = [];
    let gets = 0;
    const call = async (method, _path, { timeoutMs }) => {
      const remaining = 100 - (clock.now() - started);
      given.push({ method, timeoutMs, remaining });
      if (method === "GET") {
        gets += 1;
        if (gets === 1) { await clock.sleep(99); return pending; }   // seen at 99 ms: 1 ms left
        await clock.sleep(timeoutMs);
        return pending;
      }
      await clock.sleep(timeoutMs);
      return allowAnswer(timeoutMs);
    };
    let error = null;
    let out = null;
    try {
      out = await waitForClaimAndApprove({ call, code: CODE, token: "t", ...clock, log: () => {}, timeoutMs: 100, pollMs: 10, requestMs: 50 });
    } catch (err) { error = err; }
    return { elapsed: clock.now() - started, given, error, out };
  };

  // The Allow stalls: the watch ends at 100 ms exactly, with no second Allow, no pause and no look after it.
  const stalled = await scenario((ms) => ({ status: 0, data: null, error: `no answer within ${ms / 1000} s` }));
  assert.equal(stalled.elapsed, 100, "not one millisecond past the deadline");
  assert.match(stalled.error?.message ?? "", /^gave up: no claim was allowed within 0\.1 s \(1 polls, 0 without a usable answer, last answer: claim pending, the Allow answered no answer/);
  assert.deepEqual(stalled.given.map((g) => g.method), ["GET", "POST"], "nothing is sent once the budget is spent");
  assert.ok(stalled.given.every((g) => g.timeoutMs > 0 && g.timeoutMs <= g.remaining), JSON.stringify(stalled.given));
  assert.equal(stalled.given[1].timeoutMs, 1, "the Allow got the 1 ms that was left, not a whole request limit");

  // The Allow answers inside that last millisecond: it counts, and the watch still ends by the deadline.
  const justInTime = await scenario(() => ({ status: 200, data: {} }));
  assert.equal(justInTime.error, null);
  assert.ok(justInTime.elapsed <= 100, `ended at ${justInTime.elapsed} ms`);
  assert.equal(justInTime.given[1].timeoutMs, 1);
});

test("approver: the second Allow and the look after it share what is left of the watch", async () => {
  const clock = fakeClock();
  const started = clock.now();
  const given = [];
  let posts = 0;
  // Pending at once; the first Allow takes 30 ms and gets no answer; the second takes all it is given.
  const call = async (method, _path, { timeoutMs }) => {
    given.push({ method, timeoutMs, remaining: 100 - (clock.now() - started) });
    if (method === "GET") return pending;
    posts += 1;
    await clock.sleep(posts === 1 ? 30 : timeoutMs);
    return { status: 503 };
  };
  await assert.rejects(
    waitForClaimAndApprove({ call, code: CODE, token: "t", ...clock, log: () => {}, timeoutMs: 100, pollMs: 40, requestMs: 50 }),
    /^Error: gave up: .*last answer: claim pending, the second Allow answered 503\)$/,
  );
  assert.equal(clock.now() - started, 100);
  // GET, Allow (50 allowed, 30 used), pause 40 (to 70), second Allow gets the 30 left, and no look after it.
  assert.deepEqual(given.map((g) => [g.method, g.timeoutMs]), [["GET", 50], ["POST", 50], ["POST", 30]]);
});
