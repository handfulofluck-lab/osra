import { prismaMock } from "./helpers.js";

/** An in-memory `family_purchases` with its refunded and replaced records, so billing rows run the real entitlement store. */
export type Row = Record<string, any>;
export interface PurchaseTables {
  rows: Row[];
  refunded: Row[];
  replaced: Row[];
  unanswered: Row[];
}

/** One family, `fam-1`, with the given store account id. Assign `rows` to replace the table. */
export function installPurchaseTables(accountId: string): PurchaseTables {
  const t: PurchaseTables = { rows: [], refunded: [], replaced: [], unanswered: [] };
  const key = (where: Row) => where.source_storeRefHash as { source: string; storeRefHash: string };
  const byKey = (table: Row[], where: Row) =>
    table.find((r) => r.source === key(where).source && r.storeRefHash === key(where).storeRefHash) ?? null;
  const purchase = prismaMock.familyPurchase;
  purchase.findUnique.mockImplementation(async ({ where }: Row) => {
    const row = byKey(t.rows, where);
    return row ? { ...row } : null;
  });
  purchase.findMany.mockImplementation(async ({ where }: Row) => t.rows.filter((r) => r.familyId === where.familyId));
  purchase.findFirst.mockImplementation(async ({ where }: Row) =>
    t.rows.find((r) => r.familyId === where.familyId && !where.source.notIn.includes(r.source) && where.status.in.includes(r.status)
      && r.expiresAt > where.expiresAt.gt && !(r.source === where.NOT.source && r.storeRefHash === where.NOT.storeRefHash)) ?? null);
  purchase.create.mockImplementation(async ({ data }: Row) => { t.rows.push({ ...data }); return data; });
  purchase.update.mockImplementation(async ({ where, data }: Row) => Object.assign(byKey(t.rows, where)!, data));
  purchase.updateMany.mockImplementation(async ({ where, data }: Row) => {
    const hit = t.rows.filter((r) => r.familyId === where.familyId && r.source === where.source
      && r.storeRefHash === where.storeRefHash && where.status.in.includes(r.status));
    hit.forEach((r) => Object.assign(r, data));
    return { count: hit.length };
  });
  prismaMock.refundedPurchase.findUnique.mockImplementation(async ({ where }: Row) => byKey(t.refunded, where));
  prismaMock.refundedPurchase.upsert.mockImplementation(async ({ where, create, update }: Row) => {
    const known = byKey(t.refunded, where);
    if (known) return Object.assign(known, update);
    t.refunded.push({ ...create });
    return create;
  });
  const sameRefund = (r: Row, k: Row) => ["source", "storeRefHash", "periodRefHash"].every((f) => r[f] === k[f]);
  prismaMock.unansweredRefund.upsert.mockImplementation(async ({ where, create }: Row) => {
    const known = t.unanswered.find((r) => sameRefund(r, where.source_storeRefHash_periodRefHash));
    if (known) known.tries++;
    else t.unanswered.push({ tries: 1, ...create });
  });
  prismaMock.unansweredRefund.deleteMany.mockImplementation(async ({ where }: Row) => {
    t.unanswered = t.unanswered.filter((r) => !sameRefund(r, where));
  });
  const replacedRow = (where: Row) => t.replaced.find((r) =>
    Object.entries(where.source_storeRefHash_familyId as Row).every(([k, v]) => r[k] === v)) ?? null;
  prismaMock.replacedPurchase.findUnique.mockImplementation(async ({ where }: Row) => replacedRow(where));
  prismaMock.replacedPurchase.findFirst.mockImplementation(async ({ where }: Row) =>
    t.replaced.find((r) => r.source === where.source && r.storeRefHash === where.storeRefHash && r.familyId !== where.familyId.not) ?? null);
  prismaMock.replacedPurchase.upsert.mockImplementation(async ({ where, create }: Row) => {
    if (!replacedRow(where)) t.replaced.push(create);
    return create;
  });
  prismaMock.family.findUnique.mockImplementation(async ({ where }: Row) =>
    where.id === "fam-1" || where.storeAccountId === accountId ? { id: "fam-1", storeAccountId: accountId, timezone: "UTC" } : null);
  return t;
}
