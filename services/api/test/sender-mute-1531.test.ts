import { describe, expect, it, vi } from "vitest";
import {
  applyVoteMute,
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
    expect(templateHash("Your balance is 5.500 BHD")).toBe(templateHash("Your balance is 20 BHD"));
    expect(templateHash("Your balance is 5.500 BHD")).not.toBe(templateHash("Your data pack expires today"));
  });

  it("a link is not part of the template, and empty text has none", () => {
    expect(templateHash("Top up at https://example.invalid/x now")).toBe(templateHash("Top up at now"));
    expect(templateHash("   ")).toBe("");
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
