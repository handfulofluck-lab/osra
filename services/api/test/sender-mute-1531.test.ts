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
} from "../src/lib/senderMute.js";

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
