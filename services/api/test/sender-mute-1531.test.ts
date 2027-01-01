import { createHash } from "node:crypto";
import { describe, expect, it, vi } from "vitest";
import {
  applyVoteMute,
  muteKindForVote,
  classifySender,
  findActiveMute,
  mayMute,
  normaliseTemplate,
  templateHash,
  undoVoteMutes,
  withdrawFeedbackVote,
} from "../src/lib/senderMute.js";
import { socialContactKey } from "../src/lib/socialAlertWindow.js";

/**
 * #1531 (ruling 5 Dec): "Not concerning" mutes a business sender for that child until undone, and a
 * person or chat contact only for the same normalised template, for seven days. SOS and critical
 * self-harm/grooming/sexual are never muted.
 *
 * Faults these rows catch: treating a short code as a person (the operator SMS keeps alerting), treating
 * a phone number as business (the parent accidentally mutes a friend forever), muting on a critical
 * self-harm message, and a template that changes identity when only the amount changes.
 */

function fakeClient(rows: Array<Record<string, unknown>>) {
  return {
    socialSenderMute: {
      findMany: vi.fn(async () => rows),
      upsert: vi.fn(async (args: { create: Record<string, unknown> }) => ({ id: "mute-1", ...args.create })),
      deleteMany: vi.fn(async () => ({ count: 2 })),
    },
  } as never;
}

describe("#1531 sender classification", () => {
  it("short codes and alphanumeric sender ids are business senders", () => {
    expect(classifySender("88888")).toBe("business");
    expect(classifySender("BATELCO")).toBe("business");
    expect(classifySender("DHL123")).toBe("business");
  });

  it("phone numbers and chat contacts are people", () => {
    expect(classifySender("+97339001234")).toBe("person");
    expect(classifySender("39001234")).toBe("person");
    expect(classifySender("Mum")).toBe("person");
    // A mixed-case name is a contact, not a sender id: the weak signal must not mute a person forever.
    expect(classifySender("Vodafone")).toBe("person");
    expect(classifySender("")).toBe("person");
  });
});

describe("#1531 message template", () => {
  it("an amount change keeps one template identity", () => {
    expect(normaliseTemplate("Your balance is 5.500 BHD")).toBe("your balance is bhd");
    expect(templateHash("child-1", "Your balance is 5.500 BHD")).toBe(templateHash("child-1", "Your balance is 20 BHD"));
    expect(templateHash("child-1", "Your balance is 5.500 BHD")).not.toBe(templateHash("child-1", "Your data pack expires today"));
  });

  it("the stored template is keyed and child-scoped, never a bare SHA-256 of the text (S1)", () => {
    const text = "Your balance is 5.500 BHD";
    const stored = templateHash("child-1", text);
    // The unsalted hash of the normalised text is exactly what an offline attacker would compute.
    const guessable = createHash("sha256").update("your balance is bhd").digest("hex").slice(0, 32);
    expect(stored).not.toBe(guessable);
    // Same message, different child: the two rows must not link.
    expect(templateHash("child-2", text)).not.toBe(stored);
    // Same child, same text: stable, so a repeat vote refreshes one row.
    expect(templateHash("child-1", text)).toBe(stored);
  });

  it("a link is not part of the template, and empty text has none", () => {
    expect(templateHash("child-1", "Top up at https://example.invalid/x now")).toBe(templateHash("child-1", "Top up at now"));
    expect(templateHash("child-1", "   ")).toBe("");
  });
});

describe("#1531 never muted", () => {
  it("critical severity and self-harm groomng or sexual concerns cannot be muted", () => {
    expect(mayMute("critical", ["social_concern"])).toBe(false);
    expect(mayMute("warning", ["self_harm"])).toBe(false);
    expect(mayMute("warning", ["grooming"])).toBe(false);
    expect(mayMute("warning", ["sexual_content"])).toBe(false);
    expect(mayMute("warning", ["cyberbullying"])).toBe(true);
  });
});

describe("#1531 mute matching", () => {
  const now = new Date("2026-12-05T12:00:00Z");

  it("a business mute matches its sender whatever the text", async () => {
    const client = fakeClient([
      { id: "b1", kind: "business", templateHash: "", expiresAt: null },
    ]);
    const hit = await findActiveMute(
      { childId: "c1", senderKey: "k1", app: "sms", templateHash: "other" },
      now,
      client,
    );
    expect(hit).toEqual({ id: "b1", kind: "business" });
  });

  it("a personal mute is queried against its own template only", async () => {
    const client = fakeClient([]);
    await findActiveMute({ childId: "c1", senderKey: "k1", app: "whatsapp", templateHash: "t1" }, now, client);
    const args = (client as unknown as { socialSenderMute: { findMany: ReturnType<typeof vi.fn> } })
      .socialSenderMute.findMany.mock.calls[0][0];
    expect(args.where.OR).toEqual([
      { kind: "business" },
      { kind: "person", templateHash: "t1" },
    ]);
  });

  it("an expired mute never matches", async () => {
    const expired = await findActiveMute(
      { childId: "c1", senderKey: "k1", app: "whatsapp", templateHash: "t1" },
      now,
      fakeClient([{ id: "p1", kind: "person", templateHash: "t1", expiresAt: new Date("2026-12-04T12:00:00Z") }]),
    );
    expect(expired).toBeNull();
  });
});

describe("#1531 what the vote writes", () => {
  const base = { familyId: "f1", childId: "c1", senderKey: "k1", app: "sms", templateHash: "t1" };

  it("a business sender is muted with no expiry", async () => {
    const client = fakeClient([]);
    await applyVoteMute({ ...base, kind: "business" }, client);
    const args = (client as unknown as { socialSenderMute: { upsert: ReturnType<typeof vi.fn> } }).socialSenderMute.upsert.mock.calls[0][0];
    expect(args.create.expiresAt).toBeNull();
    expect(args.create.templateHash).toBe("");
  });

  it("a person is muted only for the template, for seven days", async () => {
    const client = fakeClient([]);
    const now = new Date("2026-12-05T12:00:00Z");
    await applyVoteMute({ ...base, kind: "person", now }, client);
    const args = (client as unknown as { socialSenderMute: { upsert: ReturnType<typeof vi.fn> } }).socialSenderMute.upsert.mock.calls[0][0];
    expect(args.create.templateHash).toBe("t1");
    expect((args.create.expiresAt as Date).toISOString()).toBe("2026-12-12T12:00:00.000Z");
  });

  it("a person with no usable template writes nothing", async () => {
    const client = fakeClient([]);
    const written = await applyVoteMute({ ...base, kind: "person", templateHash: "" }, client);
    expect(written).toBeNull();
    expect((client as unknown as { socialSenderMute: { upsert: ReturnType<typeof vi.fn> } }).socialSenderMute.upsert).not.toHaveBeenCalled();
  });

  it("a later concerning vote removes this sender's mutes", async () => {
    const client = fakeClient([]);
    const removed = await undoVoteMutes({ childId: "c1", senderKey: "k1", app: "sms" }, client);
    expect(removed).toBe(2);
  });
});

describe("#1531 the vote's mute kind depends on the source (osra-security#121)", () => {
  it("only the authenticated SMS source can produce a permanent sender mute", () => {
    expect(muteKindForVote("sms", "BATELCO")).toBe("business");
    expect(muteKindForVote("sms", "88888")).toBe("business");
    // A chat contact whose display name looks like an id stays on the seven-day template policy.
    expect(muteKindForVote("whatsapp", "BATELCO")).toBe("person");
    expect(muteKindForVote("whatsapp", "DHL123")).toBe("person");
    expect(muteKindForVote("telegram", "Mum")).toBe("person");
  });

  // #1575: Full SMS address classification overrides display-name heuristics in both directions,
  // while absent/null preserves legacy behavior, "@" email-to-SMS stays person, and non-SMS never becomes a permanent business mute.
  // Mutant: ignoring senderIsService in muteKindForVote fails "TelcoOne"+true (becomes person) and "MOBILECO"+false (becomes business);
  // removing the "@" guard in classifySender turns short uppercase "A@B.CO" into business.
  it("#1575: explicit SMS address classification wins over display name in both directions, and @ stays person", () => {
    // Mixed-case operator address ("TelcoOne") reported as service -> business mute.
    expect(muteKindForVote("sms", "TelcoOne", true)).toBe("business");
    expect(muteKindForVote("sms", "CarrierTwo", true)).toBe("business");
    // Private phone number saved under a company-looking display name ("MOBILECO", "PARCEL123", "12345") -> person template mute.
    expect(muteKindForVote("sms", "MOBILECO", false)).toBe("person");
    expect(muteKindForVote("sms", "PARCEL123", false)).toBe("person");
    expect(muteKindForVote("sms", "12345", false)).toBe("person");
    // Email-to-SMS addresses ("@") with null/absent report stay person even when short and uppercase.
    expect(muteKindForVote("sms", "someone@example.invalid", null)).toBe("person");
    expect(muteKindForVote("sms", "A@B.CO", null)).toBe("person");
    // Absent/null (older app) preserves legacy display-name classification.
    expect(muteKindForVote("sms", "MOBILECO", null)).toBe("business");
    expect(muteKindForVote("sms", "TelcoOne", null)).toBe("person");
    expect(muteKindForVote("sms", "MOBILECO", undefined)).toBe("business");
    // Chat apps stay person even if senderIsService=true is passed (osra-security#121).
    expect(muteKindForVote("whatsapp", "TelcoOne", true)).toBe("person");
  });
});

describe("#1575 personal template expiry reconciliation on vote withdrawal", () => {
  type MemVote = {
    socialEventId: string;
    parentId: string;
    verdict: "concerning" | "not_concerning";
    lastChangedAt: Date;
    socialEvent: {
      id: string;
      childId: string;
      app: string;
      contact: string;
      contactUncertain: boolean;
      senderIsService: boolean | null;
      severity: string;
      concernTypes: string[];
      templateHash: string;
    };
  };
  type MemMute = {
    id: string;
    familyId: string;
    childId: string;
    senderKey: string;
    kind: string;
    app: string;
    templateHash: string;
    expiresAt: Date | null;
  };

  function makeMemoryPrisma(initialVotes: MemVote[], initialMutes: MemMute[]) {
    const votes = [...initialVotes];
    const mutes = [...initialMutes];
    const matchesDateFilter = (val: Date | null, filter: unknown): boolean => {
      if (filter && typeof filter === "object" && "gt" in (filter as Record<string, unknown>)) {
        const bound = (filter as { gt: Date }).gt;
        return val !== null && val > bound;
      }
      return true;
    };
    const api = {
      $transaction: async <T>(fn: (tx: unknown) => Promise<T>) => fn(api),
      socialEventFeedback: {
        findUnique: async ({ where }: { where: { socialEventId_parentId: { socialEventId: string; parentId: string } } }) =>
          votes.find(
            (v) =>
              v.socialEventId === where.socialEventId_parentId.socialEventId &&
              v.parentId === where.socialEventId_parentId.parentId,
          ) ?? null,
        deleteMany: async ({ where }: { where: { socialEventId: string; parentId: string } }) => {
          let count = 0;
          for (let i = votes.length - 1; i >= 0; i--) {
            if (votes[i]!.socialEventId === where.socialEventId && votes[i]!.parentId === where.parentId) {
              votes.splice(i, 1);
              count++;
            }
          }
          return { count };
        },
        count: async ({ where }: { where: Record<string, unknown> }) =>
          votes.filter(
            (v) =>
              v.socialEventId === where.socialEventId &&
              v.verdict === where.verdict &&
              matchesDateFilter(v.lastChangedAt, where.lastChangedAt),
          ).length,
        findFirst: async ({ where }: { where: Record<string, unknown> }) => {
          const matched = votes
            .filter(
              (v) =>
                v.socialEventId === where.socialEventId &&
                v.verdict === where.verdict &&
                matchesDateFilter(v.lastChangedAt, where.lastChangedAt),
            )
            .sort((a, b) => b.lastChangedAt.getTime() - a.lastChangedAt.getTime());
          return matched[0] ?? null;
        },
        findMany: async ({ where }: { where: Record<string, unknown> }) => {
          const notId =
            where.socialEventId && typeof where.socialEventId === "object" && "not" in (where.socialEventId as Record<string, unknown>)
              ? (where.socialEventId as { not: string }).not
              : null;
          const evWhere = (where.socialEvent ?? {}) as Record<string, unknown>;
          return votes.filter((v) => {
            if (where.verdict && v.verdict !== where.verdict) return false;
            if (typeof where.socialEventId === "string" && v.socialEventId !== where.socialEventId) return false;
            if (notId && v.socialEventId === notId) return false;
            if (!matchesDateFilter(v.lastChangedAt, where.lastChangedAt)) return false;
            if (evWhere.childId && v.socialEvent.childId !== evWhere.childId) return false;
            if (evWhere.app && v.socialEvent.app !== evWhere.app) return false;
            if ("senderIsService" in evWhere && v.socialEvent.senderIsService !== evWhere.senderIsService) return false;
            if (evWhere.templateHash && v.socialEvent.templateHash !== evWhere.templateHash) return false;
            return true;
          });
        },
      },
      socialSenderMute: {
        findMany: async ({ where }: { where: Record<string, unknown> }) => {
          const orList = (where.OR as Array<Record<string, unknown>> | undefined) ?? [];
          return mutes.filter((m) => {
            if (m.childId !== where.childId || m.senderKey !== where.senderKey || m.app !== where.app) return false;
            if (orList.length === 0) return true;
            return orList.some(
              (cond) =>
                m.kind === cond.kind &&
                (cond.templateHash === undefined || m.templateHash === cond.templateHash),
            );
          });
        },
        upsert: async ({
          where,
          create,
          update,
        }: {
          where: { childId_senderKey_app_templateHash: { childId: string; senderKey: string; app: string; templateHash: string } };
          create: Omit<MemMute, "id">;
          update: { kind: string; expiresAt: Date | null };
        }) => {
          const k = where.childId_senderKey_app_templateHash;
          const existing = mutes.find(
            (m) => m.childId === k.childId && m.senderKey === k.senderKey && m.app === k.app && m.templateHash === k.templateHash,
          );
          if (existing) {
            existing.kind = update.kind;
            existing.expiresAt = update.expiresAt;
            return existing;
          }
          const created = { id: `m-${mutes.length + 1}`, ...create };
          mutes.push(created);
          return created;
        },
        updateMany: async ({
          where,
          data,
        }: {
          where: {
            childId: string;
            senderKey: string;
            app: string;
            kind: string;
            templateHash: string;
            OR?: Array<{ expiresAt: null } | { expiresAt: { gt: Date } }>;
          };
          data: { expiresAt: Date | null };
        }) => {
          let count = 0;
          for (const m of mutes) {
            if (
              m.childId !== where.childId ||
              m.senderKey !== where.senderKey ||
              m.app !== where.app ||
              m.kind !== where.kind ||
              m.templateHash !== where.templateHash
            ) {
              continue;
            }
            const orOk =
              !where.OR ||
              where.OR.some((c) => {
                if (c.expiresAt === null) return m.expiresAt === null;
                return m.expiresAt !== null && m.expiresAt > c.expiresAt.gt;
              });
            if (orOk) {
              m.expiresAt = data.expiresAt;
              count++;
            }
          }
          return { count };
        },
        deleteMany: async ({ where }: { where: Record<string, unknown> }) => {
          let count = 0;
          for (let i = mutes.length - 1; i >= 0; i--) {
            const m = mutes[i]!;
            if (
              m.childId === where.childId &&
              m.senderKey === where.senderKey &&
              m.app === where.app &&
              (where.kind === undefined || m.kind === where.kind) &&
              (where.templateHash === undefined || m.templateHash === where.templateHash)
            ) {
              mutes.splice(i, 1);
              count++;
            }
          }
          return { count };
        },
      },
    };
    return { client: api as never, votes, mutes };
  }

  const day = (n: number) => new Date(Date.UTC(2026, 11, 1 + n, 0, 0, 0));
  const baseEvent = {
    id: "ev-1",
    childId: "c-1",
    app: "sms",
    contact: "MOBILECO",
    contactUncertain: false,
    senderIsService: false as boolean | null,
    severity: "warning",
    concernTypes: ["cyberbullying"],
    templateHash: "tpl-1",
  };
  const senderKey = socialContactKey("c-1", "MOBILECO");

  // Mutants: returning early on same-event vote OR returning early on other-event vote leaves
  // B's day-13 expiry standing instead of capping to A's day-7 expiry (or removing at boundary).
  it("caps personal template expiry to remaining vote + 7d on both same-event and different-event withdrawals, removes at exact 7d boundary, and never extends or resurrects", async () => {
    // 1. Same event: A votes day 0, B votes day 6 and withdraws day 6 -> capped at day 7 (active day 6, inactive day 7 and day 12).
    {
      const { client, mutes } = makeMemoryPrisma(
        [
          { socialEventId: "ev-1", parentId: "p-a", verdict: "not_concerning", lastChangedAt: day(0), socialEvent: baseEvent },
          { socialEventId: "ev-1", parentId: "p-b", verdict: "not_concerning", lastChangedAt: day(6), socialEvent: baseEvent },
        ],
        [],
      );
      await applyVoteMute({ familyId: "f-1", childId: "c-1", senderKey, kind: "person", app: "sms", templateHash: "tpl-1", now: day(0) }, client);
      await applyVoteMute({ familyId: "f-1", childId: "c-1", senderKey, kind: "person", app: "sms", templateHash: "tpl-1", now: day(6) }, client);
      await withdrawFeedbackVote({ event: baseEvent, parentId: "p-b", now: day(6) }, client);
      expect(mutes[0]?.expiresAt?.toISOString()).toBe(day(7).toISOString());
      expect(await findActiveMute({ childId: "c-1", senderKey, app: "sms", templateHash: "tpl-1" }, day(6), client)).not.toBeNull();
      expect(await findActiveMute({ childId: "c-1", senderKey, app: "sms", templateHash: "tpl-1" }, day(7), client)).toBeNull();
      expect(await findActiveMute({ childId: "c-1", senderKey, app: "sms", templateHash: "tpl-1" }, day(12), client)).toBeNull();
    }

    // 2. Different event, same key/template: A votes ev-1 day 0, B votes ev-2 day 6 and withdraws day 6 -> capped at day 7.
    {
      const ev2 = { ...baseEvent, id: "ev-2" };
      const { client, mutes } = makeMemoryPrisma(
        [
          { socialEventId: "ev-1", parentId: "p-a", verdict: "not_concerning", lastChangedAt: day(0), socialEvent: baseEvent },
          { socialEventId: "ev-2", parentId: "p-b", verdict: "not_concerning", lastChangedAt: day(6), socialEvent: ev2 },
        ],
        [],
      );
      await applyVoteMute({ familyId: "f-1", childId: "c-1", senderKey, kind: "person", app: "sms", templateHash: "tpl-1", now: day(0) }, client);
      await applyVoteMute({ familyId: "f-1", childId: "c-1", senderKey, kind: "person", app: "sms", templateHash: "tpl-1", now: day(6) }, client);
      await withdrawFeedbackVote({ event: ev2, parentId: "p-b", now: day(6) }, client);
      expect(mutes[0]?.expiresAt?.toISOString()).toBe(day(7).toISOString());
      expect(await findActiveMute({ childId: "c-1", senderKey, app: "sms", templateHash: "tpl-1" }, day(7), client)).toBeNull();
    }

    // 3. Day 0 + Day 3 + Day 6 (with day 6 withdrawn on day 6, plus ineligible day-5 null-classification vote) -> capped at day 10.
    {
      const ev2 = { ...baseEvent, id: "ev-2" };
      const evNull = { ...baseEvent, id: "ev-null", senderIsService: null };
      const { client, mutes } = makeMemoryPrisma(
        [
          { socialEventId: "ev-1", parentId: "p-a", verdict: "not_concerning", lastChangedAt: day(0), socialEvent: baseEvent },
          { socialEventId: "ev-2", parentId: "p-c", verdict: "not_concerning", lastChangedAt: day(3), socialEvent: ev2 },
          { socialEventId: "ev-null", parentId: "p-d", verdict: "not_concerning", lastChangedAt: day(5), socialEvent: evNull },
          { socialEventId: "ev-1", parentId: "p-b", verdict: "not_concerning", lastChangedAt: day(6), socialEvent: baseEvent },
        ],
        [],
      );
      await applyVoteMute({ familyId: "f-1", childId: "c-1", senderKey, kind: "person", app: "sms", templateHash: "tpl-1", now: day(6) }, client);
      await withdrawFeedbackVote({ event: baseEvent, parentId: "p-b", now: day(6) }, client);
      expect(mutes[0]?.expiresAt?.toISOString()).toBe(day(10).toISOString());
    }

    // 4. Exact 7-day boundary: A voted day 0, B votes and withdraws on day 7 (A.lastChangedAt === personCutoff) -> mute removed.
    {
      const { client, mutes } = makeMemoryPrisma(
        [
          { socialEventId: "ev-1", parentId: "p-a", verdict: "not_concerning", lastChangedAt: day(0), socialEvent: baseEvent },
          { socialEventId: "ev-1", parentId: "p-b", verdict: "not_concerning", lastChangedAt: day(7), socialEvent: baseEvent },
        ],
        [],
      );
      await applyVoteMute({ familyId: "f-1", childId: "c-1", senderKey, kind: "person", app: "sms", templateHash: "tpl-1", now: day(7) }, client);
      await withdrawFeedbackVote({ event: baseEvent, parentId: "p-b", now: day(7) }, client);
      expect(mutes).toHaveLength(0);
    }

    // 5. Never extends an earlier existing expiry, and never resurrects a missing row.
    {
      const { client, mutes } = makeMemoryPrisma(
        [
          { socialEventId: "ev-1", parentId: "p-a", verdict: "not_concerning", lastChangedAt: day(4), socialEvent: baseEvent },
          { socialEventId: "ev-1", parentId: "p-b", verdict: "not_concerning", lastChangedAt: day(6), socialEvent: baseEvent },
        ],
        [
          { id: "m-early", familyId: "f-1", childId: "c-1", senderKey, kind: "person", app: "sms", templateHash: "tpl-1", expiresAt: day(8) },
        ],
      );
      await withdrawFeedbackVote({ event: baseEvent, parentId: "p-b", now: day(6) }, client);
      expect(mutes[0]?.expiresAt?.toISOString()).toBe(day(8).toISOString());

      // Missing row: withdrawing p-b with p-a still present must NOT create a row.
      const { client: missingClient, mutes: missingMutes } = makeMemoryPrisma(
        [
          { socialEventId: "ev-1", parentId: "p-a", verdict: "not_concerning", lastChangedAt: day(4), socialEvent: baseEvent },
          { socialEventId: "ev-1", parentId: "p-b", verdict: "not_concerning", lastChangedAt: day(6), socialEvent: baseEvent },
        ],
        [],
      );
      await withdrawFeedbackVote({ event: baseEvent, parentId: "p-b", now: day(6) }, missingClient);
      expect(missingMutes).toHaveLength(0);
    }
  });
});
