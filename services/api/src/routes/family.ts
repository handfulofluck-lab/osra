import type { FastifyInstance, FastifyRequest } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { guardianPermissions, requireFamily, requireOwner, requireParent, requirePermission, sanitizeDevice } from "../middleware/requireFamily.js";
import { requireConsent } from "../middleware/requireConsent.js";
import { childConsentTextFields } from "../lib/childConsentText.js";
import { cancelFamilyWait, endedFamilyWait, openFamilyWait } from "../lib/familyDeletionWait.js";
import { refusedAfterReset } from "../lib/resetWait.js";
import { childForParent, updateChildProfile } from "../lib/childProfile.js";
import { awaitingTimeZoneAnswer, chooseFamilyTimeZone, fillFamilyTimeZone } from "../lib/familyTimeZone.js";
import { ageGroup, BirthDateSchema } from "../lib/childAge.js";
import { familyZone } from "../lib/marketGate.js";
import { checkActiveConsent, checkConsentRecord, protectionRunningSince } from "../lib/consent.js";
import { startConsentWithdrawnNotice } from "../lib/consentWithdrawn.js";
import { awaitingRestart } from "../lib/deviceRestart.js";
import { withComputerZoneQuestion } from "../lib/computerZone.js";
import { endCommandWaits, enqueueDeviceCommand, expireCommandsBeforeNewStart, expireEndedCommands, lockDeviceLifecycles } from "../lib/deviceCommands.js";
import { writeEndOfProtectionLockDecision } from "../lib/lockDecision.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { messagePreviewStatuses } from "../lib/incomingPreviews.js";
import { familyAppliedVersion } from "../lib/rulesApplied.js";
import { newChildRuleSetRow } from "../lib/defaultRules.js";
import { setupFor } from "../lib/capabilities.js";
import { getRedis } from "../redis.js";
import { dayKey, eraseChildData, familyUsageCalendar, screenTimeTodayFromDb, usageDay } from "../lib/usageModel.js";
import { DEVICE_TOKEN_TTL_SECONDS } from "../lib/deviceToken.js";
import { isValidTimeZone, utcOffsetMinutes } from "../lib/digestSchedule.js";
import { ReauthSchema, checkReauth } from "../lib/accountDeletion.js";
import { eraseFamilyAndTell } from "../lib/familyDeletedMail.js";
import { parentEmailLocale } from "../lib/mfaResetNotices.js";
import { confirmedOutside } from "../lib/restoreRecord.js";
import { raiseAlertOnce } from "../lib/alerts.js";
import { getEmailSender } from "../lib/email/index.js";
import { MAY_READ_ALERTS } from "../lib/push/notify.js";
import { emailVerificationSent } from "../lib/emailVerification.js";
import { childDeletedEmail } from "../lib/email/templates.js";
import { AUTH_RATE_LIMIT } from "../lib/rateLimits.js";
import { entitlement, storeAccountIdFor } from "../lib/entitlement.js";
import { privacySummary } from "../lib/privacySummary.js";
import { serviceForParents } from "../lib/servicePause.js";
import { helpRequestCutoff } from "../lib/helpRequests.js";
import { decryptSnippet } from "../lib/snippetVault.js";

/**
 * How the parent's consent for a child was given (`ConsentRecord.method`, a plain String column).
 *
 * `checkbox_attestation` (#1305 F2): the parent ticks the guardian box on the add-child screen and the app
 * shows no method picker. Karim's product decision on #1305: for the US the proof of consent is the parent's
 * paid Play / App Store subscription plus a verified email, so the server only records the method here and
 * applies no country rule to it. The four older values stay accepted so apps already in the field keep working.
 */
export const CONSENT_METHODS = ["sms_plus", "kba", "face_match", "credit_card", "checkbox_attestation"] as const;

const ConsentCreateSchema = z.object({
  method: z.enum(CONSENT_METHODS),
  jurisdiction: z.string().min(1),
  thirdPartySharing: z.boolean().optional(),
  expiresAt: z.string().datetime().optional(),
  // Which text the app showed. An older app names none, and the consent counts all the same.
  shownText: z.object({ version: z.string().max(40), locale: z.string().max(10) }).optional(),
});

const ChildCreateSchema = z.object({
  // Roadmap 2.7 (osra-security#2): the name is rendered in a digest body, so it is bounded on write.
  displayName: z.string().min(1).max(80),
  // #1372: required. A body with only a year (an older app) is refused, because the date is never guessed.
  birthDate: BirthDateSchema,
  // Refused rather than ignored, as in an edit: a year next to the date could contradict it.
  birthYear: z.never().optional(),
  avatarUrl: z.string().url().optional(),
  // Inline VPC payload: when present the child is created together with its
  // ConsentRecord in one transaction (the app's consent-first add-child flow).
  consent: ConsentCreateSchema.optional(),
});

const ChildPatchSchema = z.object({
  displayName: z.string().min(1).max(80).optional(),
  birthDate: BirthDateSchema.optional(),
  // Refused rather than ignored, so nobody believes a year on its own was saved.
  birthYear: z.never().optional(),
  avatarUrl: z.string().url().nullable().optional(),
  // #1372: the owner's answer to "Is this date right?" for a date that ends protection.
  confirmEndsProtection: z.literal(true).optional(),
});

/**
 * A child stored before #1372 has no date, and the gate keeps such a child closed. Entering the date is the way out,
 * so this one edit needs a valid consent record but not an open gate. `updateChildProfile` decides whether it opens.
 */
const bringsMissingDate = (req: FastifyRequest): boolean =>
  (req as unknown as { child?: { birthDate?: Date | null } }).child?.birthDate === null
  && typeof (req.body as { birthDate?: unknown } | null)?.birthDate === "string";

type AuthedUser = { sub: string; familyId: string };

/**
 * Strip credential material from a parent row before it leaves the API. `mfaRecoveryCodes` is not
 * joined today (ADR-0023), and it must stay that way: listing the relation here would ship the
 * hashes, so the strip is defence in depth against a future `include`.
 */
const sanitizeParent = ({ passwordHash: _ph, mfaSecret: _ms, mfaRecoveryCodes: _mrc, lastSecurityChangeAt: _lsc, ...rest }: Record<string, unknown>) => rest;

export async function familyRoutes(app: FastifyInstance) {
  /** Every guardian reads the plan; only the owner receives the id used to make a store purchase. */
  app.get("/entitlement", { preHandler: requireParent }, async (req, reply) => {
    const user = req.user as AuthedUser;
    const parent = await prisma.parent.findUnique({ where: { id: user.sub }, select: { familyId: true, role: true } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    if (parent.familyId !== user.familyId) return reply.code(403).send({ error: "forbidden" });
    const plan = { ...(await entitlement(parent.familyId)), ...(await serviceForParents(parent.familyId)) };
    if (parent.role !== "owner") return plan;
    return { ...plan, store_account_id: await storeAccountIdFor(parent.familyId) };
  });

  /**
   * P-23: what is kept and for how long, and where it is stored, read from the same settings the cleanup
   * job applies. Any parent of the family may read it; it holds no family data.
   */
  app.get("/privacy", { preHandler: requireParent }, async () => privacySummary());

  /** Return the authenticated parent's family envelope: family, parents, children (with devices) and a flat device list. */
  app.get("/me", { preHandler: requireParent }, async (req, reply) => {
    const user = req.user as AuthedUser;
    const family = await prisma.family.findUnique({
      where: { id: user.familyId },
      include: {
        parents: true,
        children: {
          include: {
            // Issue #790: a pending device (`pairedAt` null — an approved claim whose phone has not yet
            // made one accepted request) is not in the parent's envelope. The app draws these rows as the
            // family's phones, and the flat `devices` list below is built from them, so excluding it here
            // covers the child cards and the flat list the same way `GET /v1/devices` does.
            devices: { where: { pairedAt: { not: null } }, include: { pinOpening: true, computerZone: true } },
            ruleSet: true,
            consents: true,
            geofences: true,
          },
        },
      },
    });
    if (!family) return reply.code(404).send({ error: "family_not_found" });
    // ADR-0051 §4: each parent carries the derived verification state (never the raw timestamps' meaning
    // guessed by the app). A required-unverified caller gets the envelope with its child and device
    // collections withheld, before any per-child work; a legacy account gets the full envelope.
    const parents = family.parents.map((row) => ({
      ...(sanitizeParent(row as unknown as Record<string, unknown>) as { id: string; role?: string } & Record<string, unknown>),
      emailVerified: row.emailVerifiedAt != null,
      emailVerificationRequired: row.emailVerificationRequiredAt != null,
    }));
    const parent = parents.find((p) => p.id === user.sub) ?? parents[0];
    const caller = parents.find((p) => p.id === user.sub);
    if (caller && caller.emailVerificationRequired && !caller.emailVerified) {
      const { parents: _p, storeAccountId: _s, children: _c, membersChangedAt: _m, ...familyBare } = family;
      // #2251: registration answers the same for every address, so the signed-in parent learns here that the
      // confirmation email did not go out. Older apps ignore the field.
      const waiting = { ...caller, emailVerificationSent: await emailVerificationSent(user.sub) };
      return { family: { ...familyBare, children: [] }, parent: waiting, parents, children: [], devices: [], childDataWithheld: true };
    }
    // Strip internal secrets and push tokens from parent-facing payloads, and include screenTimeTodayMinutes (FLT-02)
    const redis = getRedis();
    const now = new Date();
    // Only a child whose protection was off before can have a device that isn't protected yet.
    const restarted = family.children.filter((c) => c.protectionRestartedAt != null).map((c) => c.id);
    const running = restarted.length > 0 ? await protectionRunningSince(restarted, now) : null;
    const previews = await messagePreviewStatuses(family.children.flatMap((c) => c.devices), now);
    const children = await Promise.all(
      family.children.map(async (c) => {
        let screenTimeTodayMinutes = 0;
        const calendar = familyUsageCalendar(family.timezone, c.usageLocalStartDay, family.timezoneSource, c.usageCutoverAt);
        if (calendar) {
          screenTimeTodayMinutes = await screenTimeTodayFromDb(c.id, now, calendar);
        } else {
          const today = now.toISOString().slice(0, 10);
          const childUsageKey = `usage:child:${c.id}:${today}`;
          const accumulated = await redis.get(childUsageKey).catch(() => null);
          // #66: a flush can leave the cache behind, and a failed rollup write can leave it ahead.
          // The UTC counters grow inside a day, so use whichever has the larger total.
          const cached = accumulated !== null ? parseInt(accumulated, 10) || 0 : 0;
          const durable = await screenTimeTodayFromDb(c.id, now).catch(() => 0);
          const best = Math.max(cached, durable);
          if (best > 0) {
            screenTimeTodayMinutes = best;
          } else {
            for (const d of c.devices) {
              const raw = await redis.get(`device:${d.id}:telemetry`).catch(() => null);
              if (raw) {
                try {
                  const tel = JSON.parse(raw);
                  if (typeof tel.totalMinutes === "number") screenTimeTodayMinutes += tel.totalMinutes;
                } catch {}
              }
            }
          }
        }
        // Issue #475: the pair the rule screens compare, on the request the app already makes. The child
        // endpoint answers the same two numbers from the same rule — one row asserts they agree.
        const {
          usageLocalStartDay: _usageLocalStartDay, usageCutoverAt: _usageCutoverAt,
          ...child
        } = childForParent(c);
        return {
          ...child,
          screenTimeTodayMinutes,
          ...(calendar ? { screenTimeUsageDay: dayKey(usageDay(now, calendar.timeZone)) } : {}),
          rulesVersion: (c as { ruleSet?: { rulesVersion?: number } | null }).ruleSet?.rulesVersion ?? null,
          // #865: one reduction for the whole app — the same function the telemetry push fires on, so the
          // number a parent is shown and the number the push announces cannot drift apart.
          appliedRulesVersion: familyAppliedVersion(
            c.devices.map((d) => (d as { appliedRulesVersion?: number | null }).appliedRulesVersion),
          ),
          // Issue #601: the parent app's device cards and its "Phone setup" block read this envelope, not
          // `GET /v1/devices`, so the setup projection has to travel here too — the same `setupFor` call as
          // `devices.ts` (list and detail), so the two cannot disagree. A device with no report carries
          // `reportedAt: null` inside it, which is the app's "has not reported yet".
          devices: c.devices.map((d) => ({
            ...sanitizeDevice(d),
            setup: setupFor(d),
            // #1133: what the parents are asked about a computer's clock; left out while there is nothing to ask.
            ...withComputerZoneQuestion(d.computerZone, family),
            ...(previews.has(d.id) ? { messagePreviews: previews.get(d.id) } : {}),
            ...(running?.has(c.id) && awaitingRestart(d, c.protectionRestartedAt) ? { awaitingRestart: true } : {}),
          })),
        };
      }),
    );
    const devices = children.flatMap((c) => c.devices);
    // The purchase-account id has exactly one read: the owner's entitlement response above.
    const { parents: _parents, storeAccountId: _storeAccountId, membersChangedAt: _m, ...familyRest } = family;
    // ADR-0014 amendment, decision 2: a guardian without `location` must not receive the family's
    // geofences through this broad read after the narrow `GET /v1/location/geofences/:childId`
    // refuses them. Owners, co-parents and device tokens are unwithheld (`guardianPermissions` is
    // null for all of them).
    const perms = await guardianPermissions(req);
    const withholdGeofences = perms !== null && !perms.includes("location");
    const childrenOut = withholdGeofences
      ? children.map((c) => {
          const { geofences: _g, ...rest } = c as Record<string, unknown>;
          return rest;
        })
      : children;
    // #476: the family zone's offset right now, so the parent app can read a routine window on the
    // child's clock rather than its own. Absent while no zone has been set: the app then keeps its own.
    const offset =
      family.timezoneSource !== "default" && isValidTimeZone(family.timezone)
        ? { utcOffsetMinutes: utcOffsetMinutes(new Date(), family.timezone) }
        : {};
    // #1372: the server filled the zone, that stopped OSRA for these children, and the owner has not answered yet.
    const awaiting = caller?.role === "owner" ? awaitingTimeZoneAnswer(family.children, family) : [];
    // Whether somebody else is told: the parents `MAY_READ_ALERTS` finds.
    const othersTold = family.parents.some((p) => p.id !== user.sub && (p.role !== "guardian" || p.permissions.includes("alerts")));
    const timezoneQuestion = awaiting.length > 0
      ? { timezoneQuestion: { children: awaiting, otherParents: othersTold } }
      : {};
    return { family: { ...familyRest, ...offset, ...timezoneQuestion, children: childrenOut }, parent, parents, children: childrenOut, devices };
  });

  /** Create a child; gated on an active jurisdiction-matching ConsentRecord (428 otherwise). */
  /**
   * ADR-0020: the parent's explicit timezone choice, and the only path that may set
   * `timezoneSource = "parent"` - after this, no device fill can overwrite it.
   * #1372: a zone that would close a child is refused with 409 until the owner confirms it.
   */
  app.patch("/me", { preHandler: [requireParent, requireOwner] }, async (req, reply) => {
    const parsed = z.object({ timezone: z.string().max(64), confirmEndsProtection: z.boolean().optional() }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_body" });
    if (!isValidTimeZone(parsed.data.timezone)) return reply.code(400).send({ error: "invalid_timezone" });
    const { sub: parentId, familyId } = req.user as AuthedUser;
    const result = await chooseFamilyTimeZone({ familyId, parentId, ...parsed.data });
    if (!result.ok) {
      const { ok: _ok, status, ...body } = result;
      return reply.code(status).send(body);
    }
    return { family: result.family };
  });

  /** ADR-0020: an authenticated owner's phone may fill an unset zone once. */
  app.patch("/me/device-timezone", { preHandler: [requireParent, requireOwner] }, async (req, reply) => {
    const parsed = z.object({ familyId: z.string().min(1), timezone: z.string().max(64) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_body" });
    const { familyId } = req.user as AuthedUser;
    if (parsed.data.familyId !== familyId) return reply.code(409).send({ error: "family_changed" });
    if (!isValidTimeZone(parsed.data.timezone)) return reply.code(400).send({ error: "invalid_timezone" });
    await fillFamilyTimeZone(familyId, parsed.data.timezone);
    const family = await prisma.family.findUnique({
      where: { id: familyId },
      select: { id: true, timezone: true, timezoneSource: true },
    });
    if (!family) return reply.code(404).send({ error: "not_found" });
    return { family: { ...family, utcOffsetMinutes: utcOffsetMinutes(new Date(), family.timezone) } };
  });

  app.post("/children", { preHandler: [requireParent, requireOwner] }, async (req, reply) => {
    const parsed = ChildCreateSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;

    const family = await prisma.family.findUnique({ where: { id: user.familyId } });
    if (!family) return reply.code(404).send({ error: "family_not_found" });

    const { consent: inlineConsent, ...childData } = parsed.data;

    // Inline VPC path: consent collected in the same request creates the child
    // and its ConsentRecord atomically. The consent jurisdiction must match the
    // family's region (the COPPA/GDPR-K gate from spec §12.5).
    if (inlineConsent) {
      if (inlineConsent.jurisdiction !== family.region) {
        return reply.code(428).send({ error: "consent_jurisdiction_mismatch", jurisdiction: family.region });
      }
      const created = await prisma.$transaction(async (tx) => {
        const child = await tx.child.create({ data: { familyId: family.id, ...childData, birthYear: childData.birthDate.getUTCFullYear() } });
        const consent = await tx.consentRecord.create({
          data: {
            childId: child.id,
            parentId: user.sub,
            method: inlineConsent.method,
            jurisdiction: inlineConsent.jurisdiction,
            thirdPartySharing: inlineConsent.thirdPartySharing ?? false,
            expiresAt: inlineConsent.expiresAt ? new Date(inlineConsent.expiresAt) : null,
            ageGroup: ageGroup(childData.birthDate, familyZone(family)),
            ...childConsentTextFields(inlineConsent.shownText),
          },
        });
        // Feature #1 + #1856 (#617 Karim 14 Dec): every new child starts with the full default-protection
        // ruleset and explicit `in_app_search: true` (existing/legacy children keep their stored value / false).
        await tx.ruleSet.upsert({
          where: { childId: child.id },
          create: newChildRuleSetRow(child.id),
          update: {},
        });
        return { child, consent };
      });
      return reply.code(201).send({ ...created, child: childForParent(created.child) });
    }

    // Strict gate (spec §12.5): without inline consent there is no ConsentRecord
    // that can belong to this not-yet-existing child, so creation is refused.
    // Consent for already-registered children is managed via
    // POST /children/:id/consent (renewal / revocation).
    return reply.code(428).send({ error: "parental_consent_required", jurisdiction: family.region });
  });

  /** Return a single child of the authenticated family. */
  app.get("/children/:id", { preHandler: [requireParent, requireFamily({ model: "child" })] }, async (req) => {
    const child = (req as unknown as { child: { id?: string } }).child;
    const childId = child?.id;
    if (!childId) return child;
    const shown = childForParent(child);
    // Issue #475: the parent app needs both halves of "the phone has this change", so they travel with
    // the child rather than as a second round trip the screens could forget.
    const [ruleSet, devices] = await Promise.all([
      prisma.ruleSet.findUnique({ where: { childId }, select: { rulesVersion: true } }),
      prisma.device.findMany({ where: { childId }, select: { appliedRulesVersion: true } }),
    ]);
    return {
      ...shown,
      rulesVersion: ruleSet?.rulesVersion ?? null,
      // The MINIMUM of the children's devices, because the warning is about a phone that is behind: with
      // two handsets, one having the change is not enough. Null when no device has ever reported, which
      // the app renders as nothing rather than as a warning.
      appliedRulesVersion: familyAppliedVersion(devices.map((d) => d.appliedRulesVersion)),
    };
  });

  /**
   * Update a child's profile fields.
   * Plan 2.7 F3 (Claude, #329, 2026-10-23): the date of birth sets the age risk scoring uses
   * (social.ts, content.ts), so editing the profile is a rules decision — the owner passes, a
   * co-parent or guardian needs the `rules` permission.
   * #1372: it also decides the age gate, so a change is checked, recorded and sent to the phones
   * (`updateChildProfile`).
   */
  app.patch("/children/:id", { preHandler: [requireParent, requirePermission("rules"), requireFamily({ model: "child" }), requireConsent({ param: "id", bringsMissingDate })] }, async (req, reply) => {
    const parsed = ChildPatchSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { id } = req.params as { id: string };
    const { sub: parentId } = req.user as AuthedUser;
    const { confirmEndsProtection, ...data } = parsed.data;
    const result = await updateChildProfile({ childId: id, parentId, data, confirmEndsProtection });
    if (!result.ok) {
      const { status, error, otherParents } = result;
      return reply.code(status).send(otherParents === undefined ? { error } : { error, otherParents });
    }
    return childForParent(result.child);
  });

  /**
   * GDPR erasure cascade: delete the child and every child-scoped record (ADR-0013). The list of
   * tables and Redis keys lives in `eraseChildData()` so there is one place to extend; each deleted
   * device's token is revoked like an unpair (#56) and woken so the phone unlinks promptly (#1129).
   * Requires owner role + fresh password (and TOTP when MFA is enabled) behind `AUTH_RATE_LIMIT`
   * (#1129). When the family has other parents, raises a family-level `child_deleted` alert and
   * emails every other parent (child name + actor name only).
   */
  app.delete("/children/:id", {
    preHandler: [requireParent, requireOwner, requireFamily({ model: "child" })],
    config: { rateLimit: AUTH_RATE_LIMIT },
  }, async (req, reply) => {
    const parsed = ReauthSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    const refusal = await checkReauth(parent, parsed.data);
    if (refusal) return reply.code(401).send({ error: refusal });
    if (await refusedAfterReset(parent.id, reply)) return reply;

    const { id } = req.params as { id: string };
    const reqChild = (req as unknown as { child?: { id?: string; displayName?: string; familyId?: string } }).child;
    const childName = (reqChild?.displayName ?? "").trim() || "Child";
    const actorName = (parent.displayName ?? "").trim() || parent.email;
    const otherParents = await prisma.parent.findMany({
      where: { familyId: parent.familyId, id: { not: parent.id }, ...MAY_READ_ALERTS }, // the mail goes where the push goes
      select: { id: true, email: true },
    });

    const erased = await eraseChildData(id, DEVICE_TOKEN_TTL_SECONDS);

    if (otherParents.length > 0) {
      await raiseAlertOnce({
        childId: null,
        familyId: parent.familyId,
        severity: "warning",
        category: "child_deleted",
        title: `${childName} was removed`,
        body: `${actorName} removed ${childName} from your family on OSRA. ${childName}'s data was deleted and their phones are no longer protected. If this was a mistake, ${actorName} can add ${childName} again and pair their phones.`,
        bodyKey: "alertBodyChildDeleted",
        params: { who: actorName, child: childName },
        excludeParentId: parent.id,
      }).catch((err) => req.log.warn({ err, childId: id }, "child_deleted family alert failed"));

      const emailSender = getEmailSender();
      for (const other of otherParents) {
        if (!other.email) continue;
        const message = childDeletedEmail(other.email, { childName, actorName });
        await emailSender.send(message).catch((err) => req.log.warn({ err, childId: id }, "child_deleted co-parent email failed"));
      }
    }

    return reply.code(200).send({ ...erased, ...(await confirmedOutside(id)) });
  });

  /** Record a parental-consent event (VPC) for an existing child. */
  app.post("/children/:id/consent", { preHandler: [requireParent, requireOwner, requireFamily({ model: "child" })] }, async (req, reply) => {
    const parsed = ConsentCreateSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const { id } = req.params as { id: string };
    // The §12.5 jurisdiction rule applies here too: a ConsentRecord whose jurisdiction
    // differs from the family region can never satisfy the consent gate.
    const family = await prisma.family.findUnique({ where: { id: user.familyId } });
    if (!family) return reply.code(404).send({ error: "family_not_found" });
    if (parsed.data.jurisdiction !== family.region) {
      return reply.code(428).send({ error: "consent_jurisdiction_mismatch", jurisdiction: family.region });
    }
    const child = await prisma.child.findUnique({ where: { id }, select: { birthDate: true } });
    // A new start never brings an old command back. While protection runs, waiting commands are left alone.
    if (!(await checkActiveConsent(id)).active) {
      await expireCommandsBeforeNewStart(id);
      // First the time, then the consent: if the consent isn't stored, protection stays off and the time means nothing.
      await prisma.child.update({ where: { id }, data: { protectionRestartedAt: new Date() } });
    }
    const consent = await prisma.consentRecord.create({
      data: {
        childId: id,
        parentId: user.sub,
        method: parsed.data.method,
        jurisdiction: parsed.data.jurisdiction,
        thirdPartySharing: parsed.data.thirdPartySharing ?? false,
        expiresAt: parsed.data.expiresAt ? new Date(parsed.data.expiresAt) : null,
        ageGroup: ageGroup(child?.birthDate, familyZone(family)),
        ...childConsentTextFields(parsed.data.shownText),
      },
    });
    // ADR-0008 §3: re-granting restores processing; tell paused agents to resume.
    const devices = await prisma.device.findMany({ where: { childId: id }, select: { id: true } });
    for (const { id: deviceId } of devices ?? []) {
      await enqueueDeviceCommand(deviceId, "consent_granted", { childId: id }).catch(() => undefined);
    }
    return reply.code(201).send({ consent });
  });

  /**
   * Current consent status for a child (ADR-0008).
   *
   * `records` carries the most recent rows regardless of state. Without it a revoked or expired
   * record was invisible: `checkActiveConsent` only returns the active one, so a client could not
   * show the real method/date after withdrawal and would have to guess or say "no record".
   */
  app.get("/children/:id/consent", { preHandler: [requireParent, requireFamily({ model: "child" })] }, async (req) => {
    const { id } = req.params as { id: string };
    const user = req.user as AuthedUser;
    const family = await prisma.family.findUnique({ where: { id: user.familyId } });
    const [status, records] = await Promise.all([
      // The record itself: a child closed by the release gate (#1372) still has the consent the parent gave,
      // and calling it missing would send the parent to give it again.
      checkConsentRecord(id, family?.region),
      prisma.consentRecord.findMany({
        where: { childId: id },
        orderBy: { grantedAt: "desc" },
        take: 20,
        select: {
          id: true,
          childId: true,
          parentId: true,
          method: true,
          jurisdiction: true,
          grantedAt: true,
          expiresAt: true,
          revokedAt: true,
          thirdPartySharing: true,
          ageGroup: true,
        },
      }),
    ]);
    return { ...status, records };
  });

  /**
   * Revoke parental consent for an existing child (ADR-0008 §1).
   *
   * Revocation stops processing, not only configuration: every device of the child is told to
   * pause monitoring (`consent_revoked` command) and, from this moment, device ingestion and
   * device reads answer 428 until a parent re-grants consent. Device pairings are kept so that
   * re-granting resumes without re-enrolment.
   */
  app.post("/children/:id/consent/revoke", { preHandler: [requireParent, requireOwner, requireFamily({ model: "child" })] }, async (req, reply) => {
    const { id } = req.params as { id: string };
    const user = req.user as AuthedUser;
    const now = new Date();
    // Serialize consent withdrawal with child-scoped collection writes (e.g. POST /v1/social/context)
    // by locking the Child row before revoking ConsentRecord rows.
    const updated = await prisma.$transaction(async (tx) => {
      // #287 (Ahmed 8247984993 point 3): the device lifecycle locks first, then the child row.
      await lockDeviceLifecycles(tx, id);
      await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${id} FOR UPDATE`;
      const revoked = await tx.consentRecord.updateMany({
        where: { childId: id, revokedAt: null },
        data: { revokedAt: now },
      });
      // #287: the end of protection ends the waiting Lock/Unlock rows and lifts the parent's Lock in the same
      // transaction: each device's decision becomes "unlocked" at a server time later than all of them.
      await expireEndedCommands(id, tx);
      await writeEndOfProtectionLockDecision(tx, id, now);
      return revoked;
    });
    // After the commit, only then the waiting computers hear that protection changed (Ahmed 8247984993 point 2).
    await endCommandWaits(id);
    const devices = await prisma.device.findMany({ where: { childId: id }, select: { id: true } });
    for (const { id: deviceId } of devices) {
      // Best-effort signal; the 428 on the agent's next poll is the authoritative stop.
      await enqueueDeviceCommand(deviceId, "consent_revoked", { childId: id, revokedAt: now.toISOString() }).catch(() => undefined);
    }
    await publishFamilyEvent(user.familyId, {
      type: "consent_revoked",
      payload: { childId: id, revokedBy: user.sub, revokedAt: now.toISOString(), devicesNotified: devices.length },
      ts: now.toISOString(),
    }).catch(() => undefined);
    // Once per withdrawal: a second tap finds no consent left to withdraw.
    if (updated.count > 0) startConsentWithdrawnNotice({ childId: id, familyId: user.familyId, parentId: user.sub }, req.log, req);
    return reply.code(200).send({
      revoked: true,
      childId: id,
      count: updated.count,
      devicesNotified: devices.length,
      revokedAt: now.toISOString(),
      ...(await confirmedOutside(id)),
    });
  });

  /** GDPR data export: JSON download of family, purchases, children, devices and consents. */
  // NOTE: simplest acceptable export per spec — a JSON attachment. Production should
  // deliver an encrypted archive and notify the parent out-of-band.
  app.get("/export", { preHandler: [requireParent, requireOwner] }, async (req, reply) => {
    const user = req.user as AuthedUser;
    const family = await prisma.family.findUnique({
      where: { id: user.familyId },
      include: {
        parents: true,
        // What we know of each subscription, without the store's reference: that is a key to the purchase, not a fact about it.
        purchases: {
          select: { source: true, productId: true, status: true, createdAt: true, periodStartedAt: true, expiresAt: true, endedAt: true, autoRenews: true },
          orderBy: { createdAt: "asc" },
        },
        children: {
          include: {
            // #790: the export is the parent's record of their family, and a pending device was never
            // part of it — it is a row an approved claim created and no accepted request has confirmed.
            // Same filter as `/me`, so the export cannot show a phone the app does not.
            devices: { where: { pairedAt: { not: null } } },
            ruleSet: true,
            consents: true,
            geofences: true,
            alerts: { where: { heldDuringSetup: false } },
            pairingDecisions: true,
            birthYearChanges: true,
            // #2031: only what this parent may read in the app: named by the child's screen and not expired.
            helpRequests: { where: { recipientIds: { has: user.sub }, createdAt: { gt: helpRequestCutoff() } } },
          },
        },
      },
    });
    if (!family) return reply.code(404).send({ error: "family_not_found" });
    const { membersChangedAt: _m, ...familyOwn } = family;
    reply.header("Content-Disposition", `attachment; filename="osra-export-${family.id}.json"`);
    // Strip internal secrets and push tokens from the export too.
    const exportChildren = family.children.map((c) => ({
      ...c,
      devices: c.devices.map(sanitizeDevice),
      helpRequests: (c.helpRequests ?? []).map((h) => ({
        id: h.id,
        createdAt: h.createdAt,
        message: decryptSnippet(h.messageEncrypted),
      })),
    }));
    return {
      exportedAt: new Date().toISOString(),
      family: { ...familyOwn, parents: family.parents.map(sanitizeParent), children: exportChildren },
    };
  });

  /** #2400: the deletion after seven days that waits for this family, or null. Every parent sees it, a guardian too.
   *  `ended`: the server stopped one in the last seven days. Only its owner reads why. */
  app.get("/deletion", { preHandler: requireParent }, async (req) => {
    const user = req.user as AuthedUser;
    const parent = await prisma.parent.findUnique({ where: { id: user.sub }, select: { id: true, familyId: true } });
    const wait = parent ? await openFamilyWait(parent.familyId) : null;
    const ended = parent && !wait ? await endedFamilyWait(parent.familyId) : null;
    return {
      deletion: wait ? { id: wait.id, deleteAt: wait.deleteAt.toISOString(), byMe: wait.parentId === parent?.id, canCancel: wait.parentId === parent?.id || !wait.ownerOnly } : null,
      ended: ended ? { id: ended.id, byMe: ended.parentId === parent?.id, ...(ended.parentId === parent?.id ? { reason: ended.state } : {}) } : null,
    };
  });

  /** Any signed-in parent of the family can cancel it, without a password: cancelling only keeps what is there. After another parent has cancelled one, only the owner can cancel the next (`403 owner_only`). */
  app.post("/deletion/cancel", { preHandler: requireParent }, async (req, reply) => {
    const parsed = z.object({ id: z.string().min(1).max(64) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const parent = await prisma.parent.findUnique({ where: { id: user.sub }, select: { familyId: true } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    const done = await cancelFamilyWait({ id: parsed.data.id, familyId: parent.familyId }, (payload) => app.jwt.sign(payload), req.log, user.sub);
    if (done === "owner_only") return reply.code(403).send({ error: "owner_only" });
    return done === "cancelled" ? { ok: true } : reply.code(409).send({ error: "deletion_not_waiting" });
  });

  /**
   * #442 (Play account deletion): the owner deletes the whole family — every child, every parent and
   * the family itself (`lib/accountDeletion.ts`). A co-parent or guardian deletes only their own account
   * with `DELETE /v1/me`, so here they get `403 owner_role_required`.
   *
   * The body is required: `{ password, mfaCode? }`, the code when MFA is on. A wrong value is
   * `401 reauth_failed`, counted with the auth routes' limits (`AUTH_RATE_LIMIT`, fails closed), so a
   * stolen session cannot guess the password through this route faster than through `/login`.
   *
   * Every parent of the family gets one email about it (#2401); the answer doesn't wait for them.
   */
  app.delete("/", { preHandler: requireParent, config: { rateLimit: AUTH_RATE_LIMIT } }, async (req, reply) => {
    const parsed = ReauthSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    if (parent.role !== "owner") return reply.code(403).send({ error: "owner_role_required" });
    const refusal = await checkReauth(parent, parsed.data);
    if (refusal) return reply.code(401).send({ error: refusal });
    if (await refusedAfterReset(parent.id, reply)) return reply;
    const locale = await parentEmailLocale(parent.id, req);
    const erased = await eraseFamilyAndTell({ id: parent.id, familyId: parent.familyId, from: "app", locale }, req.log);
    return reply.code(200).send({ ...erased, ...(await confirmedOutside(parent.familyId)) });
  });
}
