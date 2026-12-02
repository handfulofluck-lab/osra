import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { rulesRoutes } from "../src/routes/rules.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD_ID = "child-1";
const FAMILY_ID = "fam-1";
const NOW = new Date("2026-12-01T12:00:00.000Z");
const PARENT_ONE = {
  id: "parent-1",
  familyId: FAMILY_ID,
  displayName: " \u202eParent \n One\u202e ",
  role: "owner",
  permissions: [],
};
const PARENT_TWO = {
  id: "parent-2",
  familyId: FAMILY_ID,
  displayName: "Second Parent",
  role: "co-parent",
  permissions: ["rules", "alerts"],
};

type AccessAction = "allowed" | "kept_blocked";
type Resolution = {
  alertId: string;
  action: AccessAction;
  actorName: string;
  actorParentId: string;
  resolvedAt: Date;
};
type AlertRow = {
  id: string;
  childId: string;
  category: string;
  title?: string;
  metadata: Record<string, unknown>;
  acknowledged: boolean;
  heldDuringSetup: boolean;
  timeRequestResolution?: unknown;
  accessRequestResolution?: Resolution | null;
};
type RuleRow = Record<string, unknown>;
type State = { rules: RuleRow | null; alerts: AlertRow[]; resolutions: Map<string, Resolution> };
type Include = { accessRequestResolution?: boolean; timeRequestResolution?: boolean };

function appRule(action: "allow" | "block" | "time_limit" = "block", packageId = "com.game") {
  return { packageId, appName: "Game", action };
}

function ruleInput() {
  return {
    screenTime: {
      dailyLimitMinutes: 180,
      weekendLimitMinutes: 300,
      bedtimeStart: "21:00",
      bedtimeEnd: "07:00",
      schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
    },
    webFilter: {
      blockedCategories: [],
      allowedDomains: [],
      blockedDomains: ["old.example"],
      safeSearchEnforced: true,
    },
    appRules: [appRule()],
    routines: [],
    alwaysAllowedApps: [],
    socialMonitoring: {},
    contactAllowlist: [],
  };
}

function storedRules(): RuleRow {
  return {
    id: "rs-1",
    childId: CHILD_ID,
    dailyLimitMinutes: 180,
    weekendLimitMinutes: 300,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    schoolHoursStart: "08:00",
    schoolHoursEnd: "15:00",
    schoolDays: [1, 2, 3, 4, 5],
    blockedCategories: [],
    allowedDomains: [],
    blockedDomains: ["old.example"],
    safeSearchEnforced: true,
    youtubeRestrictedMode: "strict",
    appRules: [appRule()],
    routines: [],
    appGroupRules: [],
    alwaysAllowedApps: [],
    bonusMinutesToday: 0,
    socialMonitoring: {},
    contactAllowlist: [],
    rulesVersion: 4,
    updatedAt: new Date("2026-12-01T11:00:00.000Z"),
  };
}

function accessAlert(id: string, packageId = "com.game"): AlertRow {
  return {
    id,
    childId: CHILD_ID,
    category: "app_blocked",
    metadata: { requestType: "access", packageId },
    acknowledged: false,
    heldDuringSetup: false,
    timeRequestResolution: null,
    accessRequestResolution: null,
  };
}

function domainAlert(id: string, domain = "old.example"): AlertRow {
  return {
    id,
    childId: CHILD_ID,
    category: "web_threat",
    metadata: { requestType: "access", domain },
    acknowledged: false,
    heldDuringSetup: false,
    timeRequestResolution: null,
    accessRequestResolution: null,
  };
}

function copyState(state: State): State {
  return structuredClone(state);
}

function wireRulesTransaction(alerts: AlertRow[], initialRules: RuleRow | null = storedRules()) {
  const state: State = { rules: structuredClone(initialRules), alerts: structuredClone(alerts), resolutions: new Map() };
  for (const alert of state.alerts) {
    if (alert.accessRequestResolution) state.resolutions.set(alert.id, alert.accessRequestResolution);
  }
  let draft = copyState(state);
  let active = false;
  let failAck = false;
  let queue = Promise.resolve();
  const familyEvents: Array<{ activeDuringPublish: boolean; event: any }> = [];

  const parents = [PARENT_ONE, PARENT_TWO];
  const findParent = async ({ where }: { where: { id: string } }) =>
    parents.find((parent) => parent.id === where.id) ?? null;
  prismaMock.parent.findUnique.mockImplementation(findParent);
  prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: FAMILY_ID });
  prismaMock.device.findMany.mockResolvedValue([]);

  const withRelations = (alert: AlertRow, include?: Include) => ({
    ...alert,
    ...(include?.timeRequestResolution ? { timeRequestResolution: alert.timeRequestResolution ?? null } : {}),
    ...(include?.accessRequestResolution
      ? { accessRequestResolution: draft.resolutions.get(alert.id) ?? null }
      : {}),
  });

  const tx = {
    $queryRaw: vi.fn(async () => [{ id: CHILD_ID }]),
    parent: { findUnique: vi.fn(findParent) },
    ruleSet: {
      findUnique: vi.fn(async () => draft.rules),
      upsert: vi.fn(async ({ create, update }: { create: RuleRow; update: RuleRow }) => {
        const version = update.rulesVersion as { increment: number } | undefined;
        const scalarUpdate = { ...update };
        delete scalarUpdate.rulesVersion;
        draft.rules = draft.rules
          ? {
              ...draft.rules,
              ...scalarUpdate,
              rulesVersion: Number(draft.rules.rulesVersion ?? 1) + (version?.increment ?? 0),
            }
          : { ...create, rulesVersion: 1 };
        return draft.rules;
      }),
    },
    alert: {
      findMany: vi.fn(async () => draft.alerts.map((alert) => withRelations(alert, { accessRequestResolution: true }))),
      update: vi.fn(async ({ where, data, include }: { where: { id: string }; data: { acknowledged: boolean }; include?: Include }) => {
        if (failAck) throw new Error("ack write failed");
        const alert = draft.alerts.find((row) => row.id === where.id);
        if (!alert) throw new Error("alert missing");
        alert.acknowledged = data.acknowledged;
        return withRelations(alert, include);
      }),
    },
    accessRequestResolution: {
      create: vi.fn(async ({ data }: { data: Resolution }) => {
        if (draft.resolutions.has(data.alertId)) {
          const error = new Error("duplicate resolution") as Error & { code: string };
          error.code = "P2002";
          throw error;
        }
        draft.resolutions.set(data.alertId, structuredClone(data));
        return data;
      }),
    },
  };

  prismaMock.$transaction.mockImplementation((work: (transaction: unknown) => unknown) => {
    const run = queue.then(async () => {
      draft = copyState(state);
      active = true;
      try {
        const result = await work(tx);
        state.rules = draft.rules;
        state.alerts = draft.alerts;
        state.resolutions = draft.resolutions;
        active = false;
        return result;
      } catch (error) {
        active = false;
        throw error;
      }
    });
    queue = run.then(() => undefined, () => undefined);
    return run;
  });

  const redis = getRedis() as unknown as MockRedis;
  redis.publish.mockClear();
  redis.publish.mockImplementation(async (channel: string, message: string) => {
    if (channel === `family:${FAMILY_ID}:events`) {
      familyEvents.push({ activeDuringPublish: active, event: JSON.parse(message) });
    }
    return 1;
  });

  return {
    state,
    tx,
    familyEvents,
    get active() { return active; },
    failAcknowledgement() { failAck = true; },
  };
}

const apps: FastifyInstance[] = [];
async function makeApp(routes: (app: FastifyInstance) => Promise<void>, prefix: string) {
  const app = await buildApp(routes, prefix);
  apps.push(app);
  return app;
}

async function writeRules(
  app: FastifyInstance,
  method: "PUT" | "PATCH",
  payload: unknown,
  parentId = "parent-1",
) {
  return app.inject({
    method,
    url: `/v1/rules/${CHILD_ID}`,
    headers: authHeader(app, FAMILY_ID, parentId),
    payload,
  });
}

beforeEach(() => {
  resetPrismaMock();
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(NOW);
});

afterEach(async () => {
  await Promise.all(apps.splice(0).map((app) => app.close()));
  vi.useRealTimers();
});

describe("rules writes reconcile access requests", () => {
  for (const method of ["PUT", "PATCH"] as const) {
    it(`${method} marks a removed app rule allowed`, async () => {
      // Mutants: omit the old-rules read, or treat removal as kept_blocked.
      const fixture = wireRulesTransaction([accessAlert("remove-app")]);
      const app = await makeApp(rulesRoutes, "/v1/rules");
      const full = ruleInput();
      full.appRules = [];
      const response = await writeRules(app, method, method === "PUT" ? full : { appRules: [] });

      expect(response.statusCode).toBe(200);
      expect([...fixture.state.resolutions.values()]).toEqual([{
        alertId: "remove-app",
        action: "allowed",
        actorName: "Parent One",
        actorParentId: "parent-1",
        resolvedAt: NOW,
      }]);
      expect(fixture.state.alerts[0].acknowledged).toBe(true);
    });

    it(`${method} marks every matching open app request allowed on an explicit allow`, async () => {
      // Mutants: resolve only the first row, accept a client actor, or skip cleanByName.
      const fixture = wireRulesTransaction([
        accessAlert("allow-1", " COM.GAME "),
        accessAlert("allow-2", "com.game"),
      ]);
      const app = await makeApp(rulesRoutes, "/v1/rules");
      const full = ruleInput();
      full.appRules = [appRule("allow")];
      const response = await writeRules(app, method, method === "PUT" ? full : { appRules: [appRule("allow")] });

      expect(response.statusCode).toBe(200);
      expect([...fixture.state.resolutions.values()]).toEqual([
        { alertId: "allow-1", action: "allowed", actorName: "Parent One", actorParentId: "parent-1", resolvedAt: NOW },
        { alertId: "allow-2", action: "allowed", actorName: "Parent One", actorParentId: "parent-1", resolvedAt: NOW },
      ]);
      expect(fixture.state.alerts.map((alert) => alert.acknowledged)).toEqual([true, true]);
    });

    it(`${method} marks an app blocked by this save kept_blocked`, async () => {
      // #1416: a genuine toggle (allow → block) still acknowledges the request.
      // Mutant: map block to allowed or acknowledge without a receipt.
      const rules = storedRules();
      rules.appRules = [appRule("allow")];
      const fixture = wireRulesTransaction([accessAlert("block-app")], rules);
      const app = await makeApp(rulesRoutes, "/v1/rules");
      const full = ruleInput();
      full.appRules = [appRule("block")];
      const response = await writeRules(app, method, method === "PUT" ? full : { appRules: [appRule("block")] });

      expect(response.statusCode).toBe(200);
      expect([...fixture.state.resolutions.values()]).toEqual([{
        alertId: "block-app",
        action: "kept_blocked",
        actorName: "Parent One",
        actorParentId: "parent-1",
        resolvedAt: NOW,
      }]);
      expect(fixture.state.alerts[0].acknowledged).toBe(true);
    });

    it(`${method} leaves a pending app request alone when the save changes something else`, async () => {
      // #1416 fail-first: PATCH/PUT carry the whole merged ruleset, so an unchanged app rule used to
      // resolve this request. Mutants: act on every explicit rule (the old code) instead of on a
      // transition; or drop the screen-time write, which would make the save itself a no-op.
      const fixture = wireRulesTransaction([accessAlert("unrelated-app")]);
      const app = await makeApp(rulesRoutes, "/v1/rules");
      const full = ruleInput();
      full.screenTime.dailyLimitMinutes = 240;
      const response = await writeRules(app, method, method === "PUT" ? full : { screenTime: { dailyLimitMinutes: 240 } });

      expect(response.statusCode).toBe(200);
      expect([...fixture.state.resolutions.values()]).toEqual([]);
      expect(fixture.state.alerts[0].acknowledged).toBe(false);
    });

    it(`${method} keeps a blocked request blocked when the save adds an allow beside the block`, async () => {
      // Kimi's verification of #1424: the API permits duplicate package entries, so `[block, allow]` is a
      // reachable payload. Block precedence must hold; comparing action sets used to read the new allow as
      // a transition and acknowledge the request. Mutant: emit on set difference instead of effective state.
      const fixture = wireRulesTransaction([accessAlert("app-remains-blocked")]);
      const app = await makeApp(rulesRoutes, "/v1/rules");
      const both = [appRule("block"), appRule("allow")];
      const full = ruleInput();
      full.appRules = both;
      const response = await writeRules(app, method, method === "PUT" ? full : { appRules: both });

      expect(response.statusCode).toBe(200);
      expect([...fixture.state.resolutions.values()]).toEqual([]);
      expect(fixture.state.alerts[0].acknowledged).toBe(false);
    });

    it(`${method} leaves a pending domain request alone when the domain did not move`, async () => {
      // #1416 fail-first: same merged-ruleset bug on the web_threat path.
      const fixture = wireRulesTransaction([domainAlert("unrelated-domain")]);
      const app = await makeApp(rulesRoutes, "/v1/rules");
      const full = ruleInput();
      full.screenTime.dailyLimitMinutes = 240;
      const response = await writeRules(app, method, method === "PUT" ? full : { screenTime: { dailyLimitMinutes: 240 } });

      expect(response.statusCode).toBe(200);
      expect([...fixture.state.resolutions.values()]).toEqual([]);
      expect(fixture.state.alerts[0].acknowledged).toBe(false);
    });

    it(`${method} reconciles domain removal, allow and block with the same actions`, async () => {
      // Mutants: ignore web_threat access metadata, skip host normalization, or swap either action.
      const scenarios = [
        {
          id: "domain-remove",
          initial: { allowedDomains: [] as string[], blockedDomains: ["Old.Example"] },
          next: { allowedDomains: [] as string[], blockedDomains: [] as string[] },
          action: "allowed" as const,
        },
        {
          id: "domain-allow",
          initial: { allowedDomains: [] as string[], blockedDomains: ["old.example"] },
          next: { allowedDomains: ["OLD.EXAMPLE."], blockedDomains: [] as string[] },
          action: "allowed" as const,
        },
        {
          id: "domain-block",
          initial: { allowedDomains: [] as string[], blockedDomains: [] as string[] },
          next: { allowedDomains: [] as string[], blockedDomains: ["old.example"] },
          action: "kept_blocked" as const,
        },
      ];
      for (const scenario of scenarios) {
        const rules = storedRules();
        rules.allowedDomains = scenario.initial.allowedDomains;
        rules.blockedDomains = scenario.initial.blockedDomains;
        const fixture = wireRulesTransaction([domainAlert(scenario.id)], rules);
        const app = await makeApp(rulesRoutes, "/v1/rules");
        const full = ruleInput();
        full.webFilter.allowedDomains = scenario.next.allowedDomains;
        full.webFilter.blockedDomains = scenario.next.blockedDomains;
        const response = await writeRules(app, method, method === "PUT" ? full : { webFilter: scenario.next });

        expect(response.statusCode).toBe(200);
        expect([...fixture.state.resolutions.values()]).toEqual([{
          alertId: scenario.id,
          action: scenario.action,
          actorName: "Parent One",
          actorParentId: "parent-1",
          resolvedAt: NOW,
        }]);
      }
    });
  }

  it("resolves a legacy exact-title app request without reclassifying other app alerts", async () => {
    // Mutants: require requestType for the legacy row, or ignore the exact-title guard and resolve an ordinary row.
    const legacy = {
      ...accessAlert("legacy"),
      title: "Access requested",
      metadata: { packageId: "com.game" },
    };
    const ordinary = {
      ...accessAlert("ordinary-title"),
      title: "App blocked",
      metadata: { packageId: "com.game" },
    };
    const fixture = wireRulesTransaction([legacy, ordinary]);
    const app = await makeApp(rulesRoutes, "/v1/rules");
    const response = await writeRules(app, "PATCH", { appRules: [appRule("allow")] });

    expect(response.statusCode).toBe(200);
    expect([...fixture.state.resolutions.values()]).toEqual([{
      alertId: "legacy",
      action: "allowed",
      actorName: "Parent One",
      actorParentId: "parent-1",
      resolvedAt: NOW,
    }]);
    expect(fixture.state.alerts.map((alert) => [alert.id, alert.acknowledged])).toEqual([
      ["legacy", true],
      ["ordinary-title", false],
    ]);
  });

  it("leaves nonmatching, time, ordinary, held and other-child alerts untouched", async () => {
    // Mutants: drop any category/requestType/open/child predicate or match packageId partially.
    const resolvedEarlier: Resolution = {
      alertId: "already-acknowledged",
      action: "kept_blocked",
      actorName: "Earlier Parent",
      actorParentId: "parent-2",
      resolvedAt: new Date("2026-11-30T12:00:00.000Z"),
    };
    const alerts = [
      accessAlert("target"),
      accessAlert("other-app", "com.other"),
      domainAlert("other-domain", "other.example"),
      { ...accessAlert("time"), metadata: { requestType: "time", reason: "daily_limit", minutes: "15", packageId: "com.game" } },
      { ...accessAlert("ordinary"), metadata: { packageId: "com.game" } },
      { ...accessAlert("held"), heldDuringSetup: true },
      { ...accessAlert("other-child"), childId: "child-2" },
      { ...accessAlert("already-acknowledged"), acknowledged: true, accessRequestResolution: resolvedEarlier },
    ];
    const fixture = wireRulesTransaction(alerts);
    const app = await makeApp(rulesRoutes, "/v1/rules");
    const full = ruleInput();
    full.appRules = [appRule("allow")];
    const response = await writeRules(app, "PUT", full);

    expect(response.statusCode).toBe(200);
    expect([...fixture.state.resolutions.keys()]).toEqual(["already-acknowledged", "target"]);
    expect(fixture.state.alerts.map((alert) => [alert.id, alert.acknowledged])).toEqual([
      ["target", true],
      ["other-app", false],
      ["other-domain", false],
      ["time", false],
      ["ordinary", false],
      ["held", false],
      ["other-child", false],
      ["already-acknowledged", true],
    ]);
    expect(fixture.state.resolutions.get("already-acknowledged")).toEqual(resolvedEarlier);
  });

  it("keeps the first resolution and adds no row or event when a second caregiver writes", async () => {
    // Mutants: remove the open-row guard, overwrite the receipt, or reconcile outside the Child lock.
    const rules = storedRules();
    rules.appRules = [appRule("allow")];
    const fixture = wireRulesTransaction([accessAlert("first-wins")], rules);
    const app = await makeApp(rulesRoutes, "/v1/rules");
    const blocked = ruleInput();
    blocked.appRules = [appRule("block")];
    const [first, second] = await Promise.all([
      writeRules(app, "PUT", blocked, "parent-1"),
      writeRules(app, "PATCH", { appRules: [appRule("allow")] }, "parent-2"),
    ]);

    expect([first.statusCode, second.statusCode]).toEqual([200, 200]);
    expect([...fixture.state.resolutions.values()]).toEqual([{
      alertId: "first-wins",
      action: "kept_blocked",
      actorName: "Parent One",
      actorParentId: "parent-1",
      resolvedAt: NOW,
    }]);
    expect(fixture.tx.accessRequestResolution.create).toHaveBeenCalledTimes(1);
    expect(fixture.tx.alert.update).toHaveBeenCalledTimes(1);
    expect(fixture.familyEvents.map(({ event }) => event.payload.id)).toEqual(["first-wins"]);
  });

  it("publishes the acknowledged alert with its receipt only after commit", async () => {
    // Mutants: publish inside the transaction, omit acknowledged, or omit the receipt from the event payload.
    const fixture = wireRulesTransaction([accessAlert("after-commit")]);
    const app = await makeApp(rulesRoutes, "/v1/rules");
    const full = ruleInput();
    full.appRules = [appRule("allow")];
    const response = await writeRules(app, "PUT", full);

    expect(response.statusCode).toBe(200);
    expect(fixture.familyEvents).toHaveLength(1);
    expect(fixture.familyEvents[0].activeDuringPublish).toBe(false);
    expect(fixture.familyEvents[0].event).toEqual({
      type: "alert",
      payload: {
        id: "after-commit",
        childId: CHILD_ID,
        category: "app_blocked",
        metadata: { requestType: "access", packageId: "com.game" },
        acknowledged: true,
        heldDuringSetup: false,
        timeRequestResolution: null,
        accessRequestResolution: {
          alertId: "after-commit",
          action: "allowed",
          actorName: "Parent One",
          actorParentId: "parent-1",
          resolvedAt: NOW.toISOString(),
        },
      },
      ts: NOW.toISOString(),
    });
  });

  it("rolls back the rule and receipt and publishes nothing when acknowledgement fails", async () => {
    // Mutants: use the root client for any write, acknowledge before the rule, or publish before commit.
    const fixture = wireRulesTransaction([accessAlert("atomic")]);
    fixture.failAcknowledgement();
    const app = await makeApp(rulesRoutes, "/v1/rules");
    const full = ruleInput();
    full.appRules = [appRule("allow")];
    const response = await writeRules(app, "PUT", full);

    expect(response.statusCode).toBe(500);
    expect(fixture.state.rules?.appRules).toEqual([appRule("block")]);
    expect(fixture.state.resolutions.size).toBe(0);
    expect(fixture.state.alerts[0].acknowledged).toBe(false);
    expect(fixture.familyEvents).toEqual([]);
  });
});

describe("alert reads expose both server-owned receipts", () => {
  const accessResolution = {
    alertId: "alert-1",
    action: "kept_blocked",
    actorName: "Parent One",
    actorParentId: "parent-1",
    resolvedAt: NOW,
  };
  const timeResolution = {
    alertId: "alert-1",
    action: "decline",
    minutes: null,
    actorName: "Parent One",
    resolvedAt: NOW,
  };
  const serializedReceipts = {
    accessRequestResolution: { ...accessResolution, resolvedAt: NOW.toISOString() },
    timeRequestResolution: { ...timeResolution, resolvedAt: NOW.toISOString() },
  };

  it("includes accessRequestResolution and preserves timeRequestResolution in the list", async () => {
    // Mutants: remove either relation from the alert list include.
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.alert.findMany.mockImplementation(async ({ include }: { include: Include }) => [{
      id: "alert-1",
      childId: CHILD_ID,
      category: "app_blocked",
      metadata: {},
      acknowledged: true,
      ...(include.timeRequestResolution ? { timeRequestResolution: timeResolution } : {}),
      ...(include.accessRequestResolution ? { accessRequestResolution: accessResolution } : {}),
    }]);
    const app = await makeApp(alertsRoutes, "/v1/alerts");
    const response = await app.inject({ method: "GET", url: "/v1/alerts", headers: authHeader(app) });

    expect(response.statusCode, response.body).toBe(200);
    expect(response.json().items[0]).toMatchObject(serializedReceipts);
  });

  it("returns both receipts when the post-rules acknowledgement replays an acknowledged alert", async () => {
    // Mutants: return requireFamily's relation-less target, or drop the existing time receipt.
    prismaMock.alert.findUnique.mockImplementation(async ({ include }: { include: Include }) => ({
      id: "alert-1",
      childId: CHILD_ID,
      category: "app_blocked",
      metadata: { requestType: "access", packageId: "com.game" },
      acknowledged: true,
      child: { familyId: FAMILY_ID },
      ...(include.timeRequestResolution ? { timeRequestResolution: timeResolution } : {}),
      ...(include.accessRequestResolution ? { accessRequestResolution: accessResolution } : {}),
    }));
    const app = await makeApp(alertsRoutes, "/v1/alerts");
    const response = await app.inject({
      method: "POST",
      url: "/v1/alerts/alert-1/ack",
      headers: authHeader(app),
    });

    expect(response.statusCode).toBe(200);
    expect(response.json().alert).toMatchObject(serializedReceipts);
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
  });
});
