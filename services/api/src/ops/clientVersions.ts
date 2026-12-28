import { Prisma, type PrismaClient } from "@prisma/client";

/**
 * ADR-0060 decisions 4 and 5 (#1683): how the team asks "which build is this device on" and "how many devices run
 * each build", **without an HTTP endpoint**. These functions are run by `client-versions-cli.ts` as a one-off task
 * with the API's own task role, so who may ask is decided by AWS IAM (Claude and Codex only, the team's AWS rule),
 * and by the daily census job (`jobs/clientVersionCensus.ts`), which writes the counts to the log.
 *
 * Output is **ids, build facts and counts only**: no child or parent name, no email, no device label or hardware
 * model (a claim can set the model to a name the parent typed), no location, no content. Every read runs inside a
 * READ ONLY transaction, so a mistake here cannot write.
 */

const DAY_MS = 24 * 60 * 60 * 1000;
export const HISTORY_ROWS_SHOWN = 10;

/** The columns a lookup may print. Adding one here is a privacy decision: no names, emails, labels or models. */
const DEVICE_FIELDS = {
  id: true,
  childId: true,
  platform: true,
  osVersion: true,
  clientApp: true,
  clientVersion: true,
  clientBuild: true,
  clientFlavour: true,
  clientChangedAt: true,
  previousClientVersion: true,
  previousClientBuild: true,
  lastSeen: true,
  pairedAt: true,
  capabilities: true,
} as const satisfies Prisma.DeviceSelect;

export type LookupTarget = { deviceId: string } | { childId: string } | { familyId: string };

export interface DeviceBuildView {
  deviceId: string;
  childId: string;
  platform: string;
  osVersion: string;
  app: string | null;
  version: string | null;
  build: number | null;
  flavour: string | null;
  changedAt: string | null;
  previousVersion: string | null;
  previousBuild: number | null;
  lastSeen: string;
  pending: boolean;
  /** The self-updater's last check (ADR-0060 decision 6), when the device reported one. */
  update: { channel: string; lastCheckAt: string; lastResult: string; failureCode: string | null; build: number | null } | null;
  history: Array<{ app: string; version: string; build: number; flavour: string; osVersion: string | null; firstSeenAt: string }>;
}

type Db = Pick<PrismaClient, "$transaction">;
type Tx = Prisma.TransactionClient;

/** Runs [fn] in a READ ONLY transaction: Postgres refuses any write inside it. */
export async function readOnly<T>(db: Db, fn: (tx: Tx) => Promise<T>): Promise<T> {
  return db.$transaction(async (tx) => {
    await tx.$executeRaw`SET TRANSACTION READ ONLY`;
    return fn(tx);
  });
}

function updateBlock(capabilities: unknown): DeviceBuildView["update"] {
  if (capabilities === null || typeof capabilities !== "object") return null;
  const update = (capabilities as { update?: unknown }).update;
  if (update === null || typeof update !== "object") return null;
  const u = update as Record<string, unknown>;
  if (typeof u.channel !== "string" || typeof u.lastCheckAt !== "string" || typeof u.lastResult !== "string") return null;
  return {
    channel: u.channel,
    lastCheckAt: u.lastCheckAt,
    lastResult: u.lastResult,
    failureCode: typeof u.failureCode === "string" ? u.failureCode : null,
    build: typeof u.build === "number" ? u.build : null,
  };
}

/** One device, or every device of a child or family, with its last [HISTORY_ROWS_SHOWN] builds. */
export async function lookupDevices(db: Db, target: LookupTarget): Promise<DeviceBuildView[]> {
  const where: Prisma.DeviceWhereInput =
    "deviceId" in target ? { id: target.deviceId } : "childId" in target ? { childId: target.childId } : { child: { familyId: target.familyId } };
  return readOnly(db, async (tx) => {
    const devices = await tx.device.findMany({ where, select: DEVICE_FIELDS, orderBy: { id: "asc" } });
    const views: DeviceBuildView[] = [];
    for (const d of devices) {
      const history = await tx.deviceClientBuild.findMany({
        where: { deviceId: d.id },
        orderBy: { seq: "desc" }, // insertion order; timestamps can tie (Codex 7648590920)
        take: HISTORY_ROWS_SHOWN,
        select: { app: true, version: true, build: true, flavour: true, osVersion: true, firstSeenAt: true },
      });
      views.push({
        deviceId: d.id,
        childId: d.childId,
        platform: d.platform,
        osVersion: d.osVersion,
        app: d.clientApp,
        version: d.clientVersion,
        build: d.clientBuild,
        flavour: d.clientFlavour,
        changedAt: d.clientChangedAt?.toISOString() ?? null,
        previousVersion: d.previousClientVersion,
        previousBuild: d.previousClientBuild,
        lastSeen: d.lastSeen.toISOString(),
        pending: d.pairedAt === null,
        update: updateBlock(d.capabilities),
        history: history.map((h) => ({ ...h, firstSeenAt: h.firstSeenAt.toISOString() })),
      });
    }
    return views;
  });
}

export interface CensusRow {
  app: string | null;
  flavour: string | null;
  version: string | null;
  build: number | null;
  active24h: number;
  active7d: number;
  active30d: number;
  older: number;
  total: number;
}

export interface Census {
  at: string;
  /** Every Device row, pending included, so `devices.total` equals `count(Device)` (ADR-0060 claim 4). */
  devices: { total: number; pending: number; neverReported: number; byBuild: CensusRow[] };
  /** Parent installs are push-token rows; a parent without one is not counted (ADR-0060 "Costs and limits"). */
  parentInstalls: { total: number; neverReported: number; byBuild: CensusRow[] };
}

interface RawCensusRow {
  app: string | null;
  flavour: string | null;
  version: string | null;
  build: number | null;
  active24h: number;
  active7d: number;
  active30d: number;
  older: number;
  total: number;
}

function cleanRows(rows: RawCensusRow[]): CensusRow[] {
  return rows.map((r) => ({
    app: r.app,
    flavour: r.flavour,
    version: r.version,
    build: r.build === null ? null : Number(r.build),
    active24h: Number(r.active24h),
    active7d: Number(r.active7d),
    active30d: Number(r.active30d),
    older: Number(r.older),
    total: Number(r.total),
  }));
}

/**
 * Counts per (app, edition, version, build), split by how recently the device was seen: in the last 24 h, 1 to 7
 * days, 7 to 30 days, older. Rows with no build ("never reported") are one row with every field null.
 */
export async function census(db: Db, now: Date = new Date()): Promise<Census> {
  const d1 = new Date(now.getTime() - DAY_MS);
  const d7 = new Date(now.getTime() - 7 * DAY_MS);
  const d30 = new Date(now.getTime() - 30 * DAY_MS);
  return readOnly(db, async (tx) => {
    const deviceRows = await tx.$queryRaw<RawCensusRow[]>(Prisma.sql`
      SELECT "clientApp" AS app, "clientFlavour" AS flavour, "clientVersion" AS version, "clientBuild" AS build,
             count(*) FILTER (WHERE "lastSeen" >= ${d1})::int AS "active24h",
             count(*) FILTER (WHERE "lastSeen" < ${d1} AND "lastSeen" >= ${d7})::int AS "active7d",
             count(*) FILTER (WHERE "lastSeen" < ${d7} AND "lastSeen" >= ${d30})::int AS "active30d",
             count(*) FILTER (WHERE "lastSeen" < ${d30})::int AS "older",
             count(*)::int AS total
      FROM "Device"
      GROUP BY 1, 2, 3, 4
      ORDER BY 1 NULLS LAST, 2 NULLS LAST, 4 DESC NULLS LAST, 3
    `);
    const pendingRows = await tx.$queryRaw<Array<{ n: number }>>(Prisma.sql`SELECT count(*)::int AS n FROM "Device" WHERE "pairedAt" IS NULL`);
    const parentRows = await tx.$queryRaw<RawCensusRow[]>(Prisma.sql`
      SELECT "clientApp" AS app, "clientFlavour" AS flavour, "clientVersion" AS version, "clientBuild" AS build,
             count(*) FILTER (WHERE "lastSeenAt" >= ${d1})::int AS "active24h",
             count(*) FILTER (WHERE "lastSeenAt" < ${d1} AND "lastSeenAt" >= ${d7})::int AS "active7d",
             count(*) FILTER (WHERE "lastSeenAt" < ${d7} AND "lastSeenAt" >= ${d30})::int AS "active30d",
             count(*) FILTER (WHERE "lastSeenAt" < ${d30})::int AS "older",
             count(*)::int AS total
      FROM "ParentPushToken"
      GROUP BY 1, 2, 3, 4
      ORDER BY 1 NULLS LAST, 2 NULLS LAST, 4 DESC NULLS LAST, 3
    `);
    const devices = cleanRows(deviceRows);
    const parents = cleanRows(parentRows);
    const unknown = (rows: CensusRow[]) => rows.filter((r) => r.app === null || r.build === null).reduce((n, r) => n + r.total, 0);
    return {
      at: now.toISOString(),
      devices: {
        total: devices.reduce((n, r) => n + r.total, 0),
        pending: Number(pendingRows[0]?.n ?? 0),
        neverReported: unknown(devices),
        byBuild: devices,
      },
      parentInstalls: {
        total: parents.reduce((n, r) => n + r.total, 0),
        neverReported: unknown(parents),
        byBuild: parents,
      },
    };
  });
}
