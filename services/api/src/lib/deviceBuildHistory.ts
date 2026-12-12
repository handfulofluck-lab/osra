import { Prisma } from "@prisma/client";
import type { ClientIdentity } from "./clientHeader.js";

/**
 * ADR-0060 (#1683): the newest history rows kept per device. Older rows are pruned in the same statement that
 * adds a new one, so the table is bounded by `devices × HISTORY_KEEP` without a cleanup job.
 */
export const HISTORY_KEEP = 50;

/** What changed, for the one info log line. Builds only: never the raw header (ADR-0034 A3). */
export interface BuildChange {
  fromBuild: number | null;
  toBuild: number;
}

/**
 * The subset of a Prisma client this needs, so a transaction client or a test double fits. A root client also
 * has `$transaction`, which runs the two statements below as one transaction; a transaction client is already
 * inside one.
 */
export interface RawQueryClient {
  $queryRaw<T = unknown>(query: Prisma.Sql): Promise<T>;
  $transaction?: (queries: Promise<unknown>[]) => Promise<unknown[]>;
}

/**
 * Store a device's reported build, and its history, **only when it changed**.
 *
 * An unchanged poll costs exactly what it cost before ADR-0060: one `UPDATE` that matches no row (the roadmap
 * 5.8 load rule). When the build did change:
 *   1. one statement moves the old version and build into `previousClientVersion` / `previousClientBuild` (in an
 *      `UPDATE`, a right-hand column reads the row as it was before the statement), sets the four fields and
 *      `clientChangedAt` to the server's clock, and inserts one `DeviceClientBuild` row with the device's current
 *      `osVersion`; the change and its history row are atomic;
 *   2. a second statement keeps the newest `HISTORY_KEEP` rows of that device by insertion order (`seq`, never
 *      `firstSeenAt`: two changes in one millisecond share a timestamp) and deletes the rest.
 *
 * The prune is its own statement on purpose (Codex 7648689894). Inside step 1, a second writer that waited on the
 * first one's `Device` row lock still reads history from the snapshot its statement started with, which misses
 * the first writer's row, so pruning there left `HISTORY_KEEP + 1` rows. A later statement in READ COMMITTED takes
 * a fresh snapshot and sees it.
 *
 * Both statements run in **one transaction** (Codex 7648802634), so the bound is never left broken: if the prune
 * fails, or the task dies between the two, the change and its row roll back and the next report simply makes the
 * change again (the change log line is written by the caller only after this returns). The prune runs on every
 * report, so it reads at most `HISTORY_KEEP + 1` index entries of one device and, on an unchanged report, deletes
 * nothing: an unchanged report still writes nothing. The cost of that is one transaction (two statements) per
 * report instead of one statement.
 *
 * The comparison is `IS DISTINCT FROM`, which is null-safe: a device reporting for the first time (all four
 * columns null) is a change (#528 review advisory 1).
 *
 * Returns the change, or null when nothing changed (or the device row does not exist).
 */
export async function recordDeviceBuild(
  db: RawQueryClient,
  deviceId: string,
  client: ClientIdentity,
): Promise<BuildChange | null> {
  const change = db.$queryRaw<Array<{ fromBuild: number | null }>>(Prisma.sql`
    WITH upd AS (
      UPDATE "Device"
      SET "previousClientVersion" = "clientVersion",
          "previousClientBuild" = "clientBuild",
          "clientApp" = ${client.app},
          "clientVersion" = ${client.version},
          "clientBuild" = ${client.build}::int,
          "clientFlavour" = ${client.flavour},
          "clientChangedAt" = CURRENT_TIMESTAMP
      WHERE "id" = ${deviceId}
        AND ("clientApp" IS DISTINCT FROM ${client.app}
          OR "clientVersion" IS DISTINCT FROM ${client.version}
          OR "clientBuild" IS DISTINCT FROM ${client.build}::int
          OR "clientFlavour" IS DISTINCT FROM ${client.flavour})
      RETURNING "id", "osVersion", "previousClientBuild"
    ),
    ins AS (
      INSERT INTO "DeviceClientBuild" ("id", "deviceId", "app", "version", "build", "flavour", "osVersion", "firstSeenAt")
      SELECT gen_random_uuid()::text, upd."id", ${client.app}, ${client.version}, ${client.build}::int, ${client.flavour},
             upd."osVersion", CURRENT_TIMESTAMP
      FROM upd
      RETURNING "deviceId"
    )
    SELECT upd."previousClientBuild" AS "fromBuild",
           (SELECT count(*) FROM ins)::int AS "inserted"
    FROM upd
  `);
  const prune = db.$queryRaw(Prisma.sql`
    DELETE FROM "DeviceClientBuild"
    WHERE "deviceId" = ${deviceId}
      AND "id" NOT IN (
        SELECT k."id" FROM "DeviceClientBuild" k
        WHERE k."deviceId" = ${deviceId}
        ORDER BY k."seq" DESC
        LIMIT ${HISTORY_KEEP}
      )
    RETURNING "id"
  `);
  // Prisma queries are lazy: nothing runs until they are awaited or handed to `$transaction`.
  const [rows] = db.$transaction
    ? ((await db.$transaction([change, prune])) as [Array<{ fromBuild: number | null }>, unknown])
    : [await change, await prune];
  if (!Array.isArray(rows) || rows.length === 0) return null;
  const fromBuild = rows[0]?.fromBuild;
  return { fromBuild: typeof fromBuild === "number" ? fromBuild : null, toBuild: client.build };
}
