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

/** The subset of a Prisma client this needs, so a transaction client or a test double fits. */
export interface RawQueryClient {
  $queryRaw<T = unknown>(query: Prisma.Sql): Promise<T>;
}

/**
 * Store a device's reported build, and its history, **only when it changed**.
 *
 * One SQL statement, so it is atomic without an explicit transaction and an unchanged poll costs exactly what
 * it cost before ADR-0060: one `UPDATE` that matches no row (the roadmap 5.8 load rule). When the build did
 * change, the same statement:
 *   1. moves the old version and build into `previousClientVersion` / `previousClientBuild` (in an `UPDATE`,
 *      a right-hand column reads the row as it was before the statement), sets the four fields and
 *      `clientChangedAt` to the server's clock;
 *   2. inserts one `DeviceClientBuild` row with the device's current `osVersion`;
 *   3. deletes all but the newest `HISTORY_KEEP - 1` older rows of that device (the snapshot the `DELETE`
 *      sees does not contain the row step 2 adds, so `HISTORY_KEEP` remain). "Newest" is insertion order
 *      (`seq`), never `firstSeenAt`: two changes in one millisecond share a timestamp.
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
  const rows = await db.$queryRaw<Array<{ fromBuild: number | null }>>(Prisma.sql`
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
    ),
    pruned AS (
      DELETE FROM "DeviceClientBuild" h
      USING upd
      WHERE h."deviceId" = upd."id"
        AND h."id" NOT IN (
          SELECT k."id" FROM "DeviceClientBuild" k
          WHERE k."deviceId" = upd."id"
          ORDER BY k."seq" DESC
          LIMIT ${HISTORY_KEEP - 1}
        )
      RETURNING h."id"
    )
    SELECT upd."previousClientBuild" AS "fromBuild",
           (SELECT count(*) FROM ins)::int AS "inserted",
           (SELECT count(*) FROM pruned)::int AS "pruned"
    FROM upd
  `);
  if (!Array.isArray(rows) || rows.length === 0) return null;
  const fromBuild = rows[0]?.fromBuild;
  return { fromBuild: typeof fromBuild === "number" ? fromBuild : null, toBuild: client.build };
}
