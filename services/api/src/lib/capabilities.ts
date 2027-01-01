import { z } from "zod";
import {
  CAPABILITIES_MAX_BYTES,
  CAPABILITY_APPS,
  CAPABILITY_FLAVOURS,
  FEATURE_KEYS,
  FEATURE_STATES,
  GRANT_KEYS,
  GRANT_STATES,
  APP_GROUP_COUNT_MAX,
  APP_GROUP_LABEL_MAX,
  ALWAYS_OPEN_APPS_MAX,
  APP_GROUPS_MAX,
  APP_GROUPS_MAX_BYTES,
  IPHONE_WEB_FILTER_MAX_SITES,
  PROFILE_KINDS,
  PROFILES_MAX_OTHERS,
  UPDATE_CHANNELS,
  UPDATE_FAILURE_CODES,
  UPDATE_RESULTS,
  type CapabilityApp,
  type ChildAccountStep,
  type DeviceSetup,
  type FeatureKey,
} from "@familyshield/shared-types";
import { isCommandNotSupported, isNotSupported, shownFeatureState } from "./capabilityTable.js";

/**
 * ADR-0034 PR 1a: the capability report, its storage rules, and the one refusal that replaces
 * `locateNowRefusal`.
 *
 * Three things live here because they are the same decision seen from three sides:
 *  * what a device may send ([CapabilitiesSchema], A2: `.strict()`, enum keys and values, 4 KB);
 *  * how it is shown to a parent ([setupFor], decision 3 + A4: the server's clock, never the device's);
 *  * when a command is refused instead of queued ([commandRefusal], decision 3 + A1).
 */

/**
 * osra-security#6 item 2: other users and profiles, counts and kinds only.
 *
 * `kinds` is a set of at most `others` entries, and never empty while `others > 0`, so an unknown profile
 * is still a row on the parent's Phone setup screen rather than a clean one. `others: 0` carries no kinds.
 */
export const ProfilesSchema = z
  .object({
    others: z.number().int().min(0).max(PROFILES_MAX_OTHERS),
    kinds: z.array(z.enum(PROFILE_KINDS)).max(PROFILE_KINDS.length),
  })
  .strict()
  .superRefine((value, ctx) => {
    if (new Set(value.kinds).size !== value.kinds.length) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["kinds"], message: "kinds must not repeat" });
    }
    if (value.kinds.length > value.others) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["kinds"], message: "more kinds than others" });
    }
    if (value.others > 0 && value.kinds.length === 0) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["kinds"], message: "others > 0 needs at least one kind (\"other\" when unknown)" });
    }
  });

/**
 * ADR-0037 (5.5 PR B): an iPhone app group, id + label + counts. The label is child-phone input: the phone cleans it,
 * and this checks it again (no control characters, no edge whitespace, 1-40 characters). It is never logged: no
 * message below repeats it.
 */
// eslint-disable-next-line no-control-regex
const CONTROL_CHARS = /[\u0000-\u001f\u007f-\u009f]/;
/** Unicode direction controls (embeddings, overrides, isolates, marks): a label must not flip the text after it. */
const BIDI_CONTROLS = /[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/;
const countSchema = z.number().int().min(0).max(APP_GROUP_COUNT_MAX);
export const AppGroupSchema = z
  .object({
    id: z.string().uuid(),
    label: z
      .string()
      .min(1)
      .refine((v) => [...v].length <= APP_GROUP_LABEL_MAX, { message: `label is over ${APP_GROUP_LABEL_MAX} characters` })
      .refine((v) => !CONTROL_CHARS.test(v), { message: "label has control characters" })
      .refine((v) => !BIDI_CONTROLS.test(v), { message: "label has text-direction controls" })
      .refine((v) => v.trim() === v && v.length > 0, { message: "label has edge whitespace" }),
    apps: countSchema,
    categories: countSchema,
    sites: countSchema,
  })
  .strict();

export const AppGroupsSchema = z
  .array(AppGroupSchema)
  .max(APP_GROUPS_MAX)
  .superRefine((groups, ctx) => {
    if (new Set(groups.map((g) => g.id.toLowerCase())).size !== groups.length) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, message: "group ids must not repeat" });
    }
  });

const siteLimitSchema = z.number().int().min(0).max(IPHONE_WEB_FILTER_MAX_SITES);
/** #2288: see `IphoneWebFilterReport`. */
const IphoneWebFilterSchema = z
  .object({ adultFilter: z.literal(true), maxBlockedSites: siteLimitSchema, maxAllowedSites: siteLimitSchema })
  .strict();

/** #1627: `changedAt` exists only in the stored value; [parseCapabilities] drops one that a phone sends. */
const AlwaysOpenSchema = z
  .object({
    apps: z.number().int().min(0).max(ALWAYS_OPEN_APPS_MAX),
    revision: z.string().uuid(),
    changedAt: z.string().datetime().optional(),
  })
  .strict();

/** The report without its groups, which have a cap of their own (`APP_GROUPS_MAX_BYTES`). */
function withoutGroups(value: unknown): unknown {
  if (value === null || typeof value !== "object" || Array.isArray(value)) return value;
  const { groups: _groups, ...rest } = value as Record<string, unknown>;
  return rest;
}

export const PendingUpdateSchema = z
  .object({
    currentBuild: z.number().int().min(1),
    readyBuild: z.number().int().min(1),
    detectedAt: z.string().datetime().optional(),
  })
  .strict()
  .superRefine((value, ctx) => {
    if (value.readyBuild <= value.currentBuild) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ["readyBuild"],
        message: "readyBuild must be greater than currentBuild",
      });
    }
  });

/** ADR-0060: how far ahead of the server a reported `lastCheckAt` may be before the server's clock replaces it. */
export const UPDATE_CHECK_FUTURE_SKEW_MS = 10 * 60 * 1000;

/**
 * ADR-0060 (#1683): a self-updater's last check (Android Full, the Mac since #628 and Windows since #626), one terminal tuple. An unknown `failureCode` is stored as
 * `other` rather than costing the whole report (a newer agent may name a code this server does not know yet);
 * every other value is enum-only (A2). The phone's clock never orders anything: a `lastCheckAt` more than
 * 10 minutes ahead is replaced by the server's time.
 */
export const SelfUpdateSchema = z
  .object({
    channel: z.enum(UPDATE_CHANNELS),
    lastCheckAt: z
      .string()
      .datetime({ offset: true })
      .transform((v) => (Date.parse(v) - Date.now() > UPDATE_CHECK_FUTURE_SKEW_MS ? new Date().toISOString() : v)),
    lastResult: z.enum(UPDATE_RESULTS),
    failureCode: z.enum(UPDATE_FAILURE_CODES).catch("other").nullable().optional(),
    // #628, #626: the build the result is about, when a verified manifest named one.
    build: z.number().int().min(1).optional(),
  })
  .strict()
  .superRefine((value, ctx) => {
    const hasCode = value.failureCode !== undefined && value.failureCode !== null;
    if (value.lastResult === "failed" && !hasCode) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["failureCode"], message: "a failed check names its failureCode" });
    }
    if (value.lastResult !== "failed" && hasCode) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["failureCode"], message: "failureCode is only for a failed check" });
    }
    // #626 follow-up 3: waiting_for_restart names the build it waits for. Existing results keep build optional.
    if (value.lastResult === "waiting_for_restart" && value.build === undefined) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["build"], message: "waiting_for_restart names the build it waits for" });
    }
  });

/** A2: enum keys, enum values, nothing else, and a cap on the serialized object. */
export const CapabilitiesSchema = z
  .object({
    client: z
      .object({
        app: z.enum(CAPABILITY_APPS),
        version: z.string().min(1).max(24),
        build: z.number().int().min(0),
        flavour: z.enum(CAPABILITY_FLAVOURS),
      })
      .strict(),
    // `z.record` with an enum key validates every key against it, so an unknown grant or feature is a
    // parse error rather than a field the server quietly keeps.
    grants: z.record(z.enum(GRANT_KEYS), z.enum(GRANT_STATES)),
    features: z.record(z.enum(FEATURE_KEYS), z.enum(FEATURE_STATES)),
    // Windows: the interactive tray supplied this report; it is not a service attestation.
    source: z.literal("tray").optional(),
    // Windows only: whether a parent has chosen the child's account there. Never its name or its Windows ID.
    childAccountNamed: z.boolean().optional(),
    updateStatus: z.literal("update_stale").optional(),
    // Android child only: when OSRA's own notifications went off, so the parent sees the real start after an offline spell.
    notificationsOffSince: z.string().datetime().optional(),
    pendingUpdate: PendingUpdateSchema.optional(),
    // ADR-0060: Full Android, the Mac (#628) and Windows (#626); see below.
    update: SelfUpdateSchema.optional(),
    // Optional: an agent that cannot read profiles omits it, and [withStoredProfiles] keeps the last value.
    profiles: ProfilesSchema.optional(),
    // ADR-0037: iPhone only; optional, and a report without it keeps the stored groups ([withStoredGroups]).
    groups: AppGroupsSchema.optional(),
    // #2288: iPhone only; a report without it clears it.
    webFilter: IphoneWebFilterSchema.optional(),
    // #1627: iPhone only; see [withStoredAlwaysOpen].
    alwaysOpen: AlwaysOpenSchema.optional(),
    // #2100: iPhone only; a report without it clears it.
    preciseLocation: z.boolean().optional(),
    // ADR-0039 D1: Android child only; a report without it clears it (not carried over).
    duplicateAgent: z.boolean().optional(),
  })
  .strict()
  .superRefine((value, ctx) => {
    if (value.source !== undefined && value.client.app !== "agent-desktop") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["source"], message: "tray provenance is a Windows desktop report" });
    }
    if (value.childAccountNamed !== undefined && value.client.app !== "agent-desktop") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["childAccountNamed"], message: "the chosen account is a Windows desktop report" });
    }
    if (value.preciseLocation !== undefined && value.client.app !== "child-ios") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["preciseLocation"], message: "the precise location switch is an iPhone report" });
    }
    if (value.duplicateAgent !== undefined && value.client.app !== "child-android") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["duplicateAgent"], message: "the duplicate-app check is an Android child report" });
    }
    if (value.groups !== undefined && value.client.app !== "child-ios") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["groups"], message: "app groups are an iPhone report" });
    }
    if (value.webFilter !== undefined && value.client.app !== "child-ios") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["webFilter"], message: "this web filter report is an iPhone's" });
    }
    if (value.alwaysOpen !== undefined && value.client.app !== "child-ios") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["alwaysOpen"], message: "always-open apps are an iPhone report" });
    }
    if (value.notificationsOffSince !== undefined && value.client.app !== "child-android") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["notificationsOffSince"], message: "the notification state is an Android child report" });
    }
    if (value.client.app !== "child-android" || value.client.flavour !== "full") {
      if (
        value.updateStatus !== undefined ||
        value.pendingUpdate !== undefined ||
        value.grants.install_updates !== undefined
      ) {
        ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["updateStatus"], message: "update status and install permission are Full Android only" });
      }
      // #628, #626: the Mac and Windows apps update themselves; nothing else outside Full Android does.
      if (value.update !== undefined && value.client.app !== "agent-macos" && value.client.app !== "agent-desktop") {
        ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["update"], message: "only Full Android, the Mac and Windows update themselves" });
      }
    }
    // #626 follow-up 3: waiting_for_restart is the Windows updater's own (msiexec 3010); no other client says it.
    if (value.update?.lastResult === "waiting_for_restart" && value.client.app !== "agent-desktop") {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["update", "lastResult"], message: "waiting_for_restart is a Windows updater result" });
    }
    const bytes = Buffer.byteLength(JSON.stringify(withoutGroups(value)), "utf8");
    if (bytes > CAPABILITIES_MAX_BYTES) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: `capabilities is ${bytes} bytes; the cap is ${CAPABILITIES_MAX_BYTES}`,
      });
    }
  });

export type Capabilities = z.infer<typeof CapabilitiesSchema>;

/**
 * A2's 4 KB cap, applied to the **raw** input before the schema sees it.
 *
 * The cap inside [CapabilitiesSchema] cannot be reached by schema-valid data: enum keys and short enum
 * values make a valid report well under a kilobyte. What the cap actually bounds is the raw object an
 * agent posts — a hostile one can be any size, and `.strict()` would only reject it *after* parsing it.
 * Claude's f3 (delete the cap) survived every row until this existed, which is what a dead guard looks
 * like: it is checked last, on data that already passed.
 */
export function capabilitiesInputBytes(raw: unknown): number | null {
  try {
    return Buffer.byteLength(JSON.stringify(raw), "utf8");
  } catch {
    return null; // an unserializable value is the schema's problem, not the cap's
  }
}

/**
 * A1 rests on `client.app`, so it must be the app this device actually is. Without this check a modified
 * Android agent could report `child-ios` and have the server grey `lock_screen` out as `not_supported`
 * and refuse every lock from the table: the exact fault-into-grey-row A1 exists to stop. The platform
 * comes from the pairing claim and the Device row, never from the report.
 */
const APP_FOR_PLATFORM: Record<string, CapabilityApp | undefined> = {
  android: "child-android",
  ios: "child-ios",
  windows: "agent-desktop",
  macos: "agent-macos",
};

/**
 * ADR-0041 D5.5: only a computer has a Windows or Mac account to be an administrator of.
 *
 * The rule reads `client.app`, not the platform, so it holds on `pair/claim` too, where the report is
 * parsed before any Device row exists. A phone that sends the key is not reporting a weak setting; it is
 * an agent bug (or a forged report), and storing it would put a chip about Windows administrators on an
 * Android phone's setup screen.
 */
const COMPUTER_APPS: readonly CapabilityApp[] = ["agent-desktop", "agent-macos"];

/** The one entry point the routes use: the cap first, the schema second, then the app must match the platform. */
export function parseCapabilities(
  raw: unknown,
  platform?: string | null,
): { ok: true; value: Capabilities } | { ok: false; issue: string } {
  const bytes = capabilitiesInputBytes(withoutGroups(raw));
  if (bytes != null && bytes > CAPABILITIES_MAX_BYTES) {
    return { ok: false, issue: `capabilities is ${bytes} bytes; the cap is ${CAPABILITIES_MAX_BYTES}` };
  }
  // ADR-0037: the groups' own cap, checked on the raw input before the schema parses it, like the report's.
  const groupsRaw = raw !== null && typeof raw === "object" ? (raw as Record<string, unknown>).groups : undefined;
  const groupBytes = groupsRaw === undefined ? 0 : capabilitiesInputBytes(groupsRaw);
  if (groupBytes != null && groupBytes > APP_GROUPS_MAX_BYTES) {
    return { ok: false, issue: `groups is ${groupBytes} bytes; the cap is ${APP_GROUPS_MAX_BYTES}` };
  }
  const parsed = CapabilitiesSchema.safeParse(raw);
  if (!parsed.success) {
    return {
      ok: false,
      issue: parsed.error.issues.map((i) => `${i.path.join(".") || "capabilities"}: ${i.message}`).join("; "),
    };
  }
  if (platform != null && APP_FOR_PLATFORM[platform] !== parsed.data.client.app) {
    return { ok: false, issue: `client.app: ${parsed.data.client.app} does not match this device (${platform})` };
  }
  // ADR-0041 D5.5: refuse rather than store. A stored phone report carrying the key would show the parent
  // a Windows/Mac administrator row on a phone, which can never be true.
  const { client, features } = parsed.data;
  if (features.child_account_admin !== undefined && !COMPUTER_APPS.includes(client.app)) {
    return {
      ok: false,
      issue: `features.child_account_admin: ${client.app} cannot report it; only agent-desktop and agent-macos have a Windows or Mac account`,
    };
  }
  if (parsed.data.alwaysOpen) delete parsed.data.alwaysOpen.changedAt;
  return { ok: true, value: parsed.data };
}

/**
 * osra-security#6 item 2: a report without `profiles` keeps the stored one.
 *
 * Decision 2's rule for the whole report, applied one level down: the report replaces the stored one, but
 * an agent that cannot read profiles (or a build from before this field) must not erase what an agent that
 * could said. A stored value that no longer parses is dropped rather than carried.
 */
export function withStoredProfiles(next: Capabilities, stored: unknown): Capabilities {
  if (next.profiles !== undefined) return next;
  const previous = CapabilitiesSchema.safeParse(stored);
  if (!previous.success || previous.data.profiles === undefined) return next;
  return { ...next, profiles: previous.data.profiles };
}

/**
 * ADR-0037: a report without `groups` keeps the stored ones, the profiles rule again: an iPhone build that does not
 * send groups (older, or the PIN screen not reached) must not erase what a newer one said. An empty list replaces.
 */
export function withStoredGroups(next: Capabilities, stored: unknown): Capabilities {
  if (next.groups !== undefined) return next;
  const previous = CapabilitiesSchema.safeParse(stored);
  if (!previous.success || previous.data.groups === undefined) return next;
  return { ...next, groups: previous.data.groups };
}

/**
 * #1627: a report without `alwaysOpen` keeps the stored one. A new choice gets the server's time, because the parent
 * reads "changed on" and the child's phone could have a wrong clock; a repeated report keeps the first time.
 */
export function withStoredAlwaysOpen(next: Capabilities, stored: unknown, now: Date = new Date()): Capabilities {
  const previous = CapabilitiesSchema.safeParse(stored);
  const before = previous.success ? previous.data.alwaysOpen : undefined;
  if (next.alwaysOpen === undefined) return before === undefined ? next : { ...next, alwaysOpen: before };
  const { apps, revision } = next.alwaysOpen;
  const same = before !== undefined && before.revision === revision && before.apps === apps;
  return { ...next, alwaysOpen: { apps, revision, changedAt: (same && before.changedAt) || now.toISOString() } };
}

/**
 * A4: how old a report may be and still describe the phone *now*.
 *
 * One telemetry period plus its flex, the same window issue #221 chose for `locationGrant`. A report
 * older than this is shown with its age and is **never** used to refuse a command: a refusal on a stale
 * report tells a parent to fix something the child may already have fixed.
 */
export const CAPABILITIES_MAX_AGE_MS = 20 * 60 * 1000;

function reportedAtMs(reportedAt: Date | string | null | undefined): number | null {
  if (reportedAt == null) return null;
  const ms = reportedAt instanceof Date ? reportedAt.getTime() : Date.parse(reportedAt);
  return Number.isFinite(ms) ? ms : null;
}

/** The slice of a Device row this module needs; keeps it testable without Prisma. */
export interface CapabilityReport {
  capabilities: unknown;
  capabilitiesReportedAt: Date | string | null;
  /** Since when the child-account state in [capabilities] holds, by the server's clock ([childAccountSinceUpdate]). */
  childAccountSince?: Date | string | null;
}

/** How long a computer may report without an answer about the chosen account before the parent is told. */
export const CHILD_ACCOUNT_NO_ANSWER_MS = 24 * 60 * 60 * 1000;

type ChildAccountState = "not_named" | "no_answer" | "answered";

/** Null when the report does not carry `childAccountNamed`: a phone, a Mac or an older Windows build. */
function childAccountState(report: Pick<Capabilities, "childAccountNamed" | "features">): ChildAccountState | null {
  if (report.childAccountNamed === undefined) return null;
  if (!report.childAccountNamed) return "not_named";
  const answer = report.features.child_account_admin;
  return answer === "ready" || answer === "degraded" ? "answered" : "no_answer";
}

/**
 * What storing [next] does to `Device.childAccountSince`. A repeated report with the same state writes nothing, so
 * the time stays that of the change; a report without the field clears it. [stored] is null for a new pairing.
 */
export function childAccountSinceUpdate(
  next: Capabilities,
  stored: { capabilities?: unknown; childAccountSince?: Date | null } | null,
  now: Date,
): { childAccountSince?: Date | null } {
  const since = stored?.childAccountSince ?? null;
  const state = childAccountState(next);
  if (state === null) return since === null ? {} : { childAccountSince: null };
  const previous = CapabilitiesSchema.safeParse(stored?.capabilities);
  if (since !== null && previous.success && childAccountState(previous.data) === state) return {};
  return { childAccountSince: now };
}

/**
 * The open step about the child's account, if any. The day runs from the change to the **latest report**, not to now:
 * a computer that was switched off for a weekend has not been failing to answer all that time.
 */
function childAccountStep(report: Capabilities, sinceMs: number | null, atMs: number, stale: boolean): ChildAccountStep | null {
  const state = childAccountState(report);
  if (state === "not_named") return "not_named";
  if (state !== "no_answer" || sinceMs === null || stale) return null;
  return atMs - sinceMs > CHILD_ACCOUNT_NO_ANSWER_MS ? "no_answer" : null;
}

/**
 * What `GET /v1/devices` and `GET /v1/devices/:id` add for the parent's "Phone setup" screen.
 *
 * `not_supported` is recomputed from the table (A1), so the screen cannot be talked into greying out a
 * fault by a modified agent; `stale` is the server's judgement (A4). A device that has never reported
 * yields `reportedAt: null, stale: true` and empty maps — shown as "not reported yet", never as "all
 * missing".
 */
export interface LatestFullReleaseConfig {
  build: number;
  releasedAt?: string;
}

/** Optional server-side latest Child Full build metadata for offline / 24h backstop detection (#1646). */
export function latestFullReleaseFromEnv(
  env: NodeJS.ProcessEnv = process.env,
): LatestFullReleaseConfig | null {
  const rawBuild = env.FULL_ANDROID_LATEST_BUILD?.trim();
  if (!rawBuild) return null;
  const build = Number.parseInt(rawBuild, 10);
  if (!Number.isInteger(build) || build <= 0 || String(build) !== rawBuild) return null;
  const rawReleased = env.FULL_ANDROID_LATEST_RELEASED_AT?.trim();
  const releasedAt =
    rawReleased && Number.isFinite(Date.parse(rawReleased))
      ? new Date(Date.parse(rawReleased)).toISOString()
      : undefined;
  return { build, ...(releasedAt ? { releasedAt } : {}) };
}

export function resolvePendingFullUpdate(
  parsed: Capabilities,
  env: NodeJS.ProcessEnv = process.env,
): DeviceSetup["pendingUpdate"] {
  if (parsed.client.app !== "child-android" || parsed.client.flavour !== "full") return undefined;
  const currentBuild = parsed.client.build;
  if (!Number.isInteger(currentBuild) || currentBuild <= 0) return undefined;
  const reportedReady =
    parsed.pendingUpdate && parsed.pendingUpdate.readyBuild > currentBuild
      ? parsed.pendingUpdate.readyBuild
      : 0;
  const envRelease = latestFullReleaseFromEnv(env);
  const envReady = envRelease && envRelease.build > currentBuild ? envRelease.build : 0;
  const readyBuild = Math.max(reportedReady, envReady);
  if (readyBuild <= currentBuild) return undefined;
  const detectedCandidates: number[] = [];
  if (parsed.pendingUpdate?.detectedAt && reportedReady === readyBuild) {
    const ms = Date.parse(parsed.pendingUpdate.detectedAt);
    if (Number.isFinite(ms)) detectedCandidates.push(ms);
  }
  if (envRelease?.releasedAt && envReady === readyBuild) {
    const ms = Date.parse(envRelease.releasedAt);
    if (Number.isFinite(ms)) detectedCandidates.push(ms);
  }
  const earliestMs = detectedCandidates.length > 0 ? Math.min(...detectedCandidates) : null;
  return {
    currentBuild,
    readyBuild,
    ...(earliestMs !== null ? { detectedAt: new Date(earliestMs).toISOString() } : {}),
  };
}

export function setupFor(
  report: CapabilityReport,
  nowMs: number = Date.now(),
  env: NodeJS.ProcessEnv = process.env,
): DeviceSetup {
  const parsed = CapabilitiesSchema.safeParse(report.capabilities);
  const at = reportedAtMs(report.capabilitiesReportedAt);
  if (!parsed.success || at == null) {
    return { reportedAt: null, stale: true, features: {}, missing: [], profiles: null, groups: null };
  }
  const { client, grants, features, profiles, groups, alwaysOpen, webFilter, preciseLocation, duplicateAgent, update, notificationsOffSince } = parsed.data;
  // #2287: of all the updater's failures, only this one is something the parent can put right.
  const windowsTooOld = client.app === "agent-desktop" && update?.failureCode === "windows_too_old";
  const updateStatus = windowsTooOld ? "windows_too_old" : parsed.data.updateStatus;
  const shownFeatures: Partial<Record<FeatureKey, string>> = {};
  for (const [feature, state] of Object.entries(features)) {
    // #1108: not a protection to show as on or off, and a Parent build that predates it would print the raw key.
    if (feature === "reset_pin") continue;
    const shown = shownFeatureState(client.app, client.flavour, feature as FeatureKey, state);
    if (shown) shownFeatures[feature as FeatureKey] = shown;
  }
  const confirmedUnverified = (Object.entries(grants) as Array<[keyof typeof grants, string]>)
    .filter(([, state]) => state === "confirmed_unverified")
    .map(([key]) => key as DeviceSetup["missing"][number]);
  const pendingUpdate = resolvePendingFullUpdate(parsed.data, env);
  const stale = nowMs - at > CAPABILITIES_MAX_AGE_MS;
  const childAccount = childAccountStep(parsed.data, reportedAtMs(report.childAccountSince), at, stale);
  return {
    reportedAt: new Date(at).toISOString(),
    stale,
    features: shownFeatures as DeviceSetup["features"],
    missing: (Object.entries(grants) as Array<[keyof typeof grants, string]>)
      .filter(([, state]) => state === "missing")
      .map(([key]) => key as DeviceSetup["missing"][number]),
    ...(confirmedUnverified.length > 0 ? { confirmedUnverified } : {}),
    profiles: profiles ?? null,
    groups: groups ?? null,
    ...(webFilter === undefined ? {} : { webFilter }),
    ...(alwaysOpen === undefined ? {} : { alwaysOpen: { apps: alwaysOpen.apps, changedAt: alwaysOpen.changedAt ?? null } }),
    ...(preciseLocation === undefined ? {} : { preciseLocation }),
    ...(duplicateAgent === undefined ? {} : { duplicateAgent }),
    ...(updateStatus === undefined ? {} : { updateStatus }),
    ...(pendingUpdate === undefined ? {} : { pendingUpdate }),
    // Shown only with the missing permission it explains; a leftover time beside a granted one says nothing.
    ...(notificationsOffSince !== undefined && grants.notifications === "missing" ? { notificationsOffSince } : {}),
    ...(childAccount === null ? {} : { childAccount }),
  };
}

/**
 * Which feature a command needs, for the refusal below.
 *
 * Only the commands whose effect is one of the report's features appear here. `ring` and `unlock` are
 * deliberately absent: no feature describes them, so nothing can honestly refuse them, and a queued
 * command that the phone answers is better than a guess (decision 3's own rule).
 */
const COMMAND_FEATURE: Record<string, FeatureKey> = {
  lock: "lock_screen",
  pause: "pause_screen",
  pause_internet: "pause_internet",
  locate_now: "location",
};

export interface CommandRefusal {
  reason: string;
}

/**
 * Why [command] cannot work on this device; null means "queue it".
 *
 * The two rules, in the ADR's order of certainty:
 *
 * 1. **The table, whatever the report's age (A1).** A feature the build cannot do at all is a fact about
 *    the build, so it does not age: refused at once, without waking the phone (claim 13).
 * 2. **A fresh report saying `unavailable`.** The reason carries the feature's own name —
 *    `lock_screen_unavailable` — because that is the string the agent's acknowledgement would carry, and
 *    the server must not grow a second vocabulary for one condition.
 *
 * `degraded` is never a refusal: the agent applies it, so failing the command would be the server
 * contradicting the phone. A stale report is never used to refuse, and an unknown feature is never
 * guessed at.
 */
export function commandRefusal(
  report: CapabilityReport,
  command: string,
  nowMs: number = Date.now(),
): CommandRefusal | null {
  const parsed = CapabilitiesSchema.safeParse(report.capabilities);
  if (!parsed.success) return null;
  const { client, features } = parsed.data;
  if (isCommandNotSupported(client.app, command)) return { reason: "not_supported" };
  const feature = COMMAND_FEATURE[command];
  if (!feature) return null;

  if (isNotSupported(client.app, client.flavour, feature)) return { reason: "not_supported" };

  const at = reportedAtMs(report.capabilitiesReportedAt);
  if (at == null || nowMs - at > CAPABILITIES_MAX_AGE_MS) return null;

  const state = shownFeatureState(client.app, client.flavour, feature, features[feature] ?? null);
  if (state === "unavailable") return { reason: `${feature}_unavailable` };
  return null;
}

export type ResetPinRefusal = "command_not_supported" | "capability_unknown";

/**
 * #1108: why a new PIN cannot be sent to this device now; null means it can.
 *
 * The opposite default to [commandRefusal]. That one queues when it does not know, because a queued lock the
 * phone answers beats a guess. A reset row carries the new PIN's hash, so it is queued only on **positive**
 * evidence, the phone's own regular report that says `reset_pin: ready`:
 *
 *  * Android: younger than [CAPABILITIES_MAX_AGE_MS]. These phones report all the time.
 *  * iPhone: of any age, but sent after this pairing. An iPhone reports only when its app is opened, so a fresh
 *    report would need the child's phone in the parent's hand. `ready` is a fact about the build there. A
 *    tester who goes back to an older build with TestFlight gets a `failed` answer, and the old PIN still works.
 *
 *  * `command_not_supported`: a computer (whatever its report's age), or a fresh report without `ready`,
 *    such as an older build;
 *  * `capability_unknown`: no report, a stale or unreadable one, or only the report that came with pairing.
 *    That one leaves the key out on purpose, so its silence is not an answer.
 */
export function resetPinRefusal(
  device: CapabilityReport & { platform: string; pairedAt: Date | string | null },
  nowMs: number = Date.now(),
): ResetPinRefusal | null {
  const ios = device.platform === "ios";
  if (!ios && device.platform !== "android") return "command_not_supported";
  const parsed = CapabilitiesSchema.safeParse(device.capabilities);
  const at = reportedAtMs(device.capabilitiesReportedAt);
  if (!parsed.success || at == null) return "capability_unknown";
  const stale = nowMs - at >= CAPABILITIES_MAX_AGE_MS;
  if (stale && !ios) return "capability_unknown";
  const { client, features } = parsed.data;
  if (client.app !== (ios ? "child-ios" : "child-android")) return "command_not_supported";
  const state = shownFeatureState(client.app, client.flavour, "reset_pin", features.reset_pin ?? null);
  const paired = reportedAtMs(device.pairedAt);
  // A report from before this pairing may be another phone's, and an old "no" may be from before an update.
  if (ios && (paired == null || at <= paired || (stale && state !== "ready"))) return "capability_unknown";
  if (state === "ready") return null;
  if (state === null && (paired == null || at <= paired)) return "capability_unknown";
  return "command_not_supported";
}
