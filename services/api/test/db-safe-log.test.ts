import { afterEach, expect, it, vi } from "vitest";

const listeners = vi.hoisted(() => vi.fn());
const options = vi.hoisted(() => vi.fn());
vi.mock("@prisma/client", () => ({
  Prisma: {},
  PrismaClient: class {
    $on(event: string, fn: unknown) { listeners(event, fn); }
    constructor(value: unknown) { options(value); }
  },
}));

afterEach(() => {
  vi.unstubAllEnvs();
  vi.resetModules();
  options.mockClear();
  listeners.mockClear();
  vi.restoreAllMocks();
});

// Mutant: enable stdout for Prisma errors, either as "error" or as a log definition.
// It bypasses Fastify and prints the entire rejection before the route can sanitize it.
it.each(["development", "production"])("keeps driver errors off stdout in %s", async (mode) => {
  vi.stubEnv("NODE_ENV", mode);
  await import("../src/db.js");
  expect(options).toHaveBeenCalledTimes(1);
  const log = options.mock.calls[0][0].log;
  expect(log).toContainEqual({ emit: "event", level: "query" });
  expect(log).not.toContain("error");
  expect(log).not.toContainEqual(expect.objectContaining({ emit: "stdout", level: "error" }));
});

// Mutants: omit the error listener, or print a Prisma message or target.
it.each(["production", "development"])("keeps a fixed alarm line for driver errors in %s", async (mode) => {
  vi.stubEnv("NODE_ENV", mode);
  const output = vi.spyOn(console, "error").mockImplementation(() => {});
  const { prisma } = await import("../src/db.js");
  expect(prisma).toBeDefined();
  expect(options.mock.calls[0][0].log).toContainEqual({ emit: "event", level: "error" });
  const callbacks = listeners.mock.calls.filter(([name]) => name === "error");
  expect(callbacks).toHaveLength(1);
  const emit = callbacks[0][1];
  const fixed = "Timed out fetching a new connection from the connection pool";
  emit({ message: "SyntheticMarker " + fixed + ". More private detail", target: "SyntheticMarker" });
  emit({ message: "SyntheticMarker", target: "SyntheticMarker" });
  expect(output.mock.calls).toEqual([[fixed], ["database error"]]);
});
