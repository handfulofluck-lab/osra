import type { FastifyReply, FastifyRequest } from "fastify";
import { prisma } from "../db.js";

/** Models that can be family-scoped via requireFamily, with their familyId resolution. */
type FamilyScopedModel = "child" | "device" | "geofence" | "alert" | "socialEvent";

type FamilyScopedResource = {
  id?: string;
  childId?: string | null;
  familyId?: string | null;
  child?: { familyId: string } | null;
  /** Device rows only: null while the device is pending (#790). */
  pairedAt?: Date | null;
};

interface RequireFamilyOptions {
  /** Request param name holding the resource id (default "id"). */
  param?: string;
  /** Where the id comes from: route params (default), the JSON body, or the query string. */
  source?: "params" | "body" | "query";
  /** Prisma model to load and scope-check. */
  model: FamilyScopedModel;
  /**
   * `"own-child"` (default `"family"`) additionally confines a **device** token to the child its
   * Device row belongs to. Family isolation alone is not enough for a child-scoped read: every
   * device in a family shares the familyId, so `requireFamily` alone lets a device read a sibling
   * child (ADR-0002, ADR-0003). Parent tokens stay family-scoped.
   */
  deviceAccess?: "family" | "own-child";
  /**
   * `model: "device"` only. Issue #790: a **pending** device (`pairedAt` null — it has never made a
   * request this API accepted) answers 404 to a **parent** token, as if the row did not exist. The
   * family's device list and count already exclude it, so a parent has no id to follow; this keeps the
   * row out of reach for one that is guessed or held from before a re-pair.
   *
   * A device token is untouched: the pending phone must still reach its own routes, because that
   * request is how it stops being pending (`middleware/pairedAt.ts`). Do not add this to the
   * agent-write routes (`telemetry`, `commands`, `apps`, `push-token`) for that reason.
   */
  hidePending?: boolean;
}

/**
 * What a device, alert, place or event carries of its child. #1372: the date and year of birth are left out, because
 * these rows are answered to phones as well as to parents.
 */
export const CHILD_REF = {
  select: { id: true, familyId: true, displayName: true, avatarUrl: true, createdAt: true },
} as const;

const loaders: Record<
  FamilyScopedModel,
  (id: string) => Promise<FamilyScopedResource | null>
> = {
  child: async (id) => prisma.child.findUnique({ where: { id } }),
  device: async (id) => prisma.device.findUnique({ where: { id }, include: { child: CHILD_REF } }),
  geofence: async (id) => prisma.geofence.findUnique({ where: { id }, include: { child: CHILD_REF } }),
  alert: async (id) => prisma.alert.findUnique({
    where: { id },
    include: { child: CHILD_REF, timeRequestResolution: true, accessRequestResolution: true },
  }),
  socialEvent: async (id) => prisma.socialEvent.findUnique({ where: { id }, include: { child: CHILD_REF } }),
};

function resourceFamilyId(resource: FamilyScopedResource): string | undefined {
  return resource.familyId ?? resource.child?.familyId;
}

/** The child a resource belongs to; for a child row that is the row itself. */
function resourceChildId(resource: FamilyScopedResource, model: FamilyScopedModel, id: string): string | undefined {
  return model === "child" ? resource.id ?? id : resource.childId ?? undefined;
}

import { getRedis } from "../redis.js";
import { isBearerSession, isParentSessionLive } from "../lib/sessions.js";
import { effectiveDeviceStatus } from "../lib/deviceStatus.js";

/** ADR-0090: the raw preview columns. A parent gets the one word the server makes of them (`messagePreviews`). */
type PreviewColumn = "previewDisclosureId" | "previewAccess" | "previewRevision" | "previewReportedAt";

export function sanitizeDevice<T extends Record<string, any>>(
  device: T,
): Omit<T, "internalSecret" | "pushToken" | "deviceFingerprint" | "updateChannel" | "legacyFullSeenAt" | "childAccountSince" | "pinOpening" | "computerZone" | "lockState" | "lockDecidedAt" | PreviewColumn> {
  if (!device) return device;
  // #287 F4 (Antigravity 8254170552): the Lock decision columns are server-internal; they travel only as the
  // X-Lock-Decision header on the phone's own 200 poll answer, never in a device body or a parent projection.
  const { internalSecret: _s, pushToken: _t, deviceFingerprint: _fp, updateChannel: _updateChannel, legacyFullSeenAt: _legacy, childAccountSince: _accountSince, previewDisclosureId: _pd, previewAccess: _pa, previewRevision: _pr, previewReportedAt: _pt, computerZone: _zone, pinOpening, lockState: _ls, lockDecidedAt: _ld, ...others } = device;
  // #2248: only what a parent reads, and only where the query asked for it.
  const rest: Record<string, any> = pinOpening && !pinOpening.closedAt
    ? { ...others, pinOpening: { openedAt: pinOpening.openedAt, openUntil: pinOpening.openUntil, lockedAgainAt: pinOpening.lockedAgainAt } }
    : others;
  if (typeof rest.status === "string") {
    return { ...rest, status: effectiveDeviceStatus(rest) } as any;
  }
  return rest as any;
}

/** Fastify preHandler that only requires a valid parent JWT (no resource scoping). */
export async function requireAuth(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  try {
    await req.jwtVerify();
  } catch {
    await reply.code(401).send({ error: "unauthorized" });
    return;
  }
  const user = req.user as { sub?: string; role?: string; purpose?: string; iat?: number; jti?: string; sv?: number } | undefined;
  // #146: a purpose-scoped token (password reset) is not a bearer credential on any surface.
  if (!isBearerSession(user)) {
    await reply.code(401).send({ error: "unauthorized" });
    return;
  }
  if (user?.jti) {
    const redis = getRedis();
    const revokedToken = await redis.get(`revoked:token:${user.jti}`).catch(() => null);
    if (revokedToken) {
      await reply.code(401).send({ error: "session_revoked" });
      return;
    }
  }
  // Plan 2.7 F5 (Claude, #329): a parent's sessions-version is checked HERE, not only by the global
  // hook in server.ts. requireAuth fronts /v1/blocklists, /v1/insights/apps and invite accept; with only
  // the jti check above, a logged-out session reached them whenever the hook did not run first (probe Q2,
  // with the hook's session branch removed, measured 200 on all three). Device tokens are unaffected.
  if (user?.role === "parent" && !(await isParentSessionLive(user))) {
    await reply.code(401).send({ error: "session_revoked" });
    return;
  }
}

/** preHandler for parent-only mutations: verified JWT plus role "parent" (403 otherwise). */
// NOTE: requireAuth/requireFamily stay role-agnostic so device JWTs keep working on agent
// reads (rules GET, device GETs, telemetry); parent-only routes compose requireParent first.
export async function requireParent(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  try {
    await req.jwtVerify();
  } catch {
    await reply.code(401).send({ error: "unauthorized" });
    return;
  }
  const user = req.user as { sub?: string; role?: string; purpose?: string; iat?: number; jti?: string; sv?: number } | undefined;
  // #146: a reset-purpose token must not borrow the parent surface through a role claim.
  if (!isBearerSession(user)) {
    await reply.code(401).send({ error: "unauthorized" });
    return;
  }
  if (user?.role !== "parent") {
    await reply.code(403).send({ error: "parent_role_required" });
    return;
  }
  // ADR-0014: per-token revocation (`jti`) and the parent's sessions-invalid-before instant.
  if (user && !(await isParentSessionLive(user))) {
    await reply.code(401).send({ error: "session_revoked" });
    return;
  }
  // The parent's row says which family this is, the token only repeats it. Every parent route passes here, so a route
  // that reads `user.familyId` afterwards reads the row's family. 401 and not 403: the app then goes to the sign-in, and a new
  // session has the right family. It can happen after a restore, when the row is back in the family from before a move.
  const familyId = (user as { familyId?: string }).familyId;
  const parent = await loadParentRole(req);
  if (parent && familyId && parent.familyId !== familyId) {
    await reply.code(401).send({ error: "session_revoked" });
  }
}

/** The permission names an invite may grant; the owner implicitly holds all of them. */
export const PERMISSIONS = ["rules", "alerts", "location", "social", "devices"] as const;
export type Permission = (typeof PERMISSIONS)[number];

type ParentRoleRow = { id: string; role: string; permissions: string[]; familyId: string };

async function loadParentRole(req: FastifyRequest): Promise<ParentRoleRow | null> {
  const cached = (req as unknown as { parentRole?: ParentRoleRow | null }).parentRole;
  if (cached !== undefined) return cached;
  const user = req.user as { sub?: string } | undefined;
  const row = user?.sub
    ? await prisma.parent.findUnique({ where: { id: user.sub }, select: { id: true, role: true, permissions: true, familyId: true } })
    : null;
  (req as unknown as { parentRole?: ParentRoleRow | null }).parentRole = row;
  return row;
}

/** preHandler (after requireParent): the caller's Parent row must carry the owner role. */
export async function requireOwner(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  const parent = await loadParentRole(req);
  if (!parent) {
    await reply.code(404).send({ error: "parent_not_found" });
    return;
  }
  if (parent.role !== "owner") {
    await reply.code(403).send({ error: "owner_role_required" });
  }
}

/**
 * preHandler factory (after requireParent): owners pass; a co-parent or guardian passes only when
 * the invite that admitted them granted `permission` (ADR-0014 — `permissions` were stored and
 * never enforced). Reads are never gated by this; only the mutating routes name a permission.
 */
export function requirePermission(permission: Permission) {
  return async (req: FastifyRequest, reply: FastifyReply): Promise<void> => {
    const parent = await loadParentRole(req);
    if (!parent) {
      await reply.code(404).send({ error: "parent_not_found" });
      return;
    }
    if (parent.role === "owner" || parent.permissions.includes(permission)) return;
    await reply.code(403).send({ error: "permission_required", permission });
  };
}

/**
 * preHandler factory for a **read**, from the ADR-0014 amendment of 2026-10-26 (roadmap 2.7).
 *
 * A guardian reads what its invite permits; owners and co-parents are unchanged. This is deliberately
 * not [requirePermission]: that one discriminates "owner" from everyone else and gates writes, while
 * the amendment re-cut exactly one role — a co-parent keeps every read even with no permissions, and
 * a guardian loses the reads its permissions do not cover.
 *
 * A device token is untouched (decision 4): the child's own device keeps its own-child location
 * reads, which carry no `requireParent`, so the check has to skip a non-parent session rather than
 * assume one. Without that, adding this to a location route would lock the child's agent out of the
 * very reads the amendment says stay open.
 */
export function requireGuardianRead(permission: Permission) {
  return async (req: FastifyRequest, reply: FastifyReply): Promise<void> => {
    // The location reads carry no `requireParent`, so `req.user` is not decoded yet when this runs
    // first in their preHandler list. Without this the gate would be inert on exactly the routes
    // decision 4 is about — silently letting a guardian through, which a test caught.
    if (!req.user) {
      try {
        await req.jwtVerify();
      } catch {
        return;
      }
    }
    const user = req.user as { role?: string } | undefined;
    if (user?.role !== "parent") return;

    const parent = await loadParentRole(req);
    if (!parent) {
      await reply.code(404).send({ error: "parent_not_found" });
      return;
    }
    if (parent.role !== "guardian") return;
    if (parent.permissions.includes(permission)) return;
    await reply.code(403).send({ error: "permission_required", permission });
  };
}

/**
 * The permissions a guardian's invite granted, or `null` when the caller is not a guardian.
 *
 * For the **embedded** half of the amendment (decision 2): a route that returns a broad object has to
 * omit a field a narrow read would refuse, and it needs the same role-and-permissions answer without
 * turning a 200 into a 403. Owners, co-parents and device tokens all get `null`, which means "no
 * field is withheld from you".
 */
export async function guardianPermissions(req: FastifyRequest): Promise<string[] | null> {
  const user = req.user as { role?: string } | undefined;
  if (user?.role !== "parent") return null;
  const parent = await loadParentRole(req);
  if (!parent || parent.role !== "guardian") return null;
  return parent.permissions;
}


/**
 * preHandler factory: loads a family-scoped resource, verifies it belongs to the
 * authenticated parent's family (403 otherwise, 401 without a JWT), and attaches
 * the resource to the request as `req.<model>`. With `deviceAccess: "own-child"` a device
 * token is also confined to the child its Device row belongs to (403 `cross_child_forbidden`).
 * For parent tokens the family is read from the current Parent row (and the session epoch is
 * checked), so a token minted for a family the parent has since left cannot be reused.
 */
export function requireFamily({ param = "id", source = "params", model, deviceAccess = "family", hidePending = false }: RequireFamilyOptions) {
  return async (req: FastifyRequest, reply: FastifyReply): Promise<void> => {
    let user = req.user as { sub?: string; jti?: string; iat?: number; familyId?: string; role?: string; purpose?: string; childId?: string } | undefined;
    if (!user?.familyId) {
      try {
        await req.jwtVerify();
        user = req.user as { sub?: string; jti?: string; iat?: number; familyId?: string; role?: string; purpose?: string; childId?: string };
      } catch {
        await reply.code(401).send({ error: "unauthorized" });
        return;
      }
    }

    // #146: purpose-scoped tokens are not bearer credentials, even with a family claim attached.
    if (!isBearerSession(user)) {
      await reply.code(401).send({ error: "unauthorized" });
      return;
    }

    // The token's `familyId` claim is a snapshot from minting time. A parent whose family changed
    // (invite accept) or whose sessions were revoked must not keep the old scope, so for parent
    // tokens the CURRENT Parent row is authoritative — the claim is only a cross-check.
    let familyId = user?.familyId;
    if (user?.role === "parent") {
      if (!(await isParentSessionLive(user))) {
        await reply.code(401).send({ error: "session_revoked" });
        return;
      }
      const parent = await loadParentRole(req);
      if (!parent) {
        await reply.code(401).send({ error: "unauthorized" });
        return;
      }
      if (user.familyId !== parent.familyId) {
        // Stale token: minted before a family move. The same answer as in `requireParent`.
        await reply.code(401).send({ error: "session_revoked" });
        return;
      }
      familyId = parent.familyId;
    }

    const id =
      source === "params"
        ? (req.params as Record<string, string>)[param]
        : source === "query"
          ? (req.query as Record<string, unknown>)?.[param] as string
          : (req.body as Record<string, unknown>)?.[param] as string;
    if (!id) {
      await reply.code(400).send({ error: `missing_${param}` });
      return;
    }
    const resource = await loaders[model](id);
    if (!resource) {
      await reply.code(404).send({ error: "not_found" });
      return;
    }
    if (resourceFamilyId(resource) !== familyId) {
      await reply.code(403).send({ error: "forbidden" });
      return;
    }
    if (deviceAccess === "own-child" && user.role === "device") {
      const ownChildId = user.childId;
      const targetChildId = resourceChildId(resource, model, id);
      if (!ownChildId || targetChildId !== ownChildId) {
        await reply.code(403).send({ error: "cross_child_forbidden" });
        return;
      }
    }
    // #790: the row is in the caller's family, but a parent has never seen it — a pending device is
    // invisible until it proves itself, so for a parent token it answers as one that does not exist.
    // After the family check on purpose: a row outside the family is 403 whatever its state, so this
    // option cannot turn a cross-family probe into a 404 oracle.
    //
    // `=== null`, not `== null`: only a row the server wrote as pending is hidden. The loader selects
    // the whole row, so the column is always there in production; a caller that projected it away would
    // get `undefined`, and reading that as pending would hide a real device from its parent.
    if (hidePending && model === "device" && user.role !== "device" && resource.pairedAt === null) {
      await reply.code(404).send({ error: "not_found" });
      return;
    }
    (req as unknown as Record<string, unknown>)[model] = resource;
  };
}

/**
 * preHandler (after `requireFamily`): a device JWT may act only on its own device id.
 *
 * `requireFamily` proves the target belongs to the caller's *family*; it does not prove the caller
 * *is* that device. Family membership is not enough for a device write (audit finding 5: device A
 * could write sibling B's telemetry/activity), so agent-write routes compose this after the family
 * check. Parent tokens pass untouched — for them, family scoping is the whole rule.
 */
export function requireOwnDevice(param = "id") {
  return async (req: FastifyRequest, reply: FastifyReply): Promise<void> => {
    const user = req.user as { role?: string; deviceId?: string } | undefined;
    if (user?.role !== "device") return;
    const id = (req.params as Record<string, string>)[param];
    if (user.deviceId !== id) {
      await reply.code(403).send({ error: "forbidden" });
    }
  };
}
