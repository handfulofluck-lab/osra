import { z } from "zod";

/**
 * What a store charged for one paid period (#1477). A payment for a US child under 13 has to be real money, and the
 * parent is told the amount, so this is read from the store and never taken from an app.
 */
export const StoreCharge = z.object({
  /** The store's own number for this charge: Google's order, Apple's transaction. */
  ref: z.string().min(1).max(200),
  /** In whole currency units, such as `4.99`. Google's includes tax. Apple's is the price before US sales tax. */
  amount: z.string().regex(/^\d{1,15}(\.\d{1,9})?$/),
  currency: z.string().regex(/^[A-Z]{3}$/),
  chargedAt: z.string().datetime(),
  state: z.enum(["paid", "waiting", "refunded"]),
  trial: z.boolean(),
  /** Bought in a store's test environment, where no money moves. */
  test: z.boolean(),
});
export type StoreCharge = z.infer<typeof StoreCharge>;

/** `units` whole and `fraction` parts of `scale` decimals, as a plain number: (4, 990000000, 9) is `4.99`. */
export function decimalAmount(units: string, fraction: number, scale: number): string {
  const decimals = String(fraction).padStart(scale, "0").replace(/0+$/, "");
  return decimals ? `${units}.${decimals}` : units;
}
