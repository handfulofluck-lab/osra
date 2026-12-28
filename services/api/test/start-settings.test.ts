import { spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { fileURLToPath } from "node:url";
import { afterEach, describe, expect, it, vi } from "vitest";
import { MIN_SIGNING_SECRET_LENGTH, assertStartSettings } from "../src/lib/startSettings.js";

/** Production must not start with a missing or weak setting (gate #637). Values are made up per run. */
const secret = (length: number) => randomBytes(length).toString("hex").slice(0, length);
const live = (): NodeJS.ProcessEnv => ({
  NODE_ENV: "production",
  JWT_SECRET: secret(64),
  VAULT_KEY: randomBytes(32).toString("base64"),
  DATABASE_URL: "postgresql://nobody@127.0.0.1:1/none",
  INTERNAL_HMAC_SECRET: secret(64),
});
const without = (name: string, env = live()) => {
  delete env[name];
  return env;
};

describe("settings production can't start without (#637)", () => {
  afterEach(() => vi.restoreAllMocks());

  it("starts with the settings the live server has", () => {
    expect(() => assertStartSettings(live())).not.toThrow();
  });

  it.each(["staging", "loadtest"])("starts with the settings of the %s stack, which has no service credential", (scope) => {
    expect(() => assertStartSettings({ ...without("INTERNAL_HMAC_SECRET"), OSRA_DEPLOYMENT_SCOPE: scope })).not.toThrow();
  });

  it.each(["", "production", "Staging", "staging "])("scope %j doesn't excuse a missing service credential", (scope) => {
    expect(() => assertStartSettings({ ...without("INTERNAL_HMAC_SECRET"), OSRA_DEPLOYMENT_SCOPE: scope })).toThrow(
      /INTERNAL_HMAC_SECRET must be set/,
    );
  });

  it("starts on a staging stack without optional parts: no scope, only Terraform's word that it has no credential", () => {
    expect(() => assertStartSettings({ ...without("INTERNAL_HMAC_SECRET"), OSRA_NO_SERVICE_CREDENTIAL: "1" })).not.toThrow();
  });

  it.each(["", "0", "true", " 1"])("OSRA_NO_SERVICE_CREDENTIAL=%j excuses nothing", (value) => {
    expect(() => assertStartSettings({ ...without("INTERNAL_HMAC_SECRET"), OSRA_NO_SERVICE_CREDENTIAL: value })).toThrow(
      /INTERNAL_HMAC_SECRET must be set/,
    );
  });

  it.each(["JWT_SECRET", "VAULT_KEY", "DATABASE_URL"])("OSRA_NO_SERVICE_CREDENTIAL doesn't excuse a missing %s", (name) => {
    expect(() => assertStartSettings({ ...without(name), OSRA_NO_SERVICE_CREDENTIAL: "1" })).toThrow(new RegExp(`^${name} must be set`));
  });

  it.each(["JWT_SECRET", "VAULT_KEY", "DATABASE_URL", "INTERNAL_HMAC_SECRET"])("refuses a missing or blank %s", (name) => {
    expect(() => assertStartSettings(without(name))).toThrow(new RegExp(`^${name} must be set`));
    expect(() => assertStartSettings({ ...live(), [name]: "  " })).toThrow(new RegExp(`^${name} must be set`));
  });

  it("refuses a sign-in secret one character too short, takes one that is long enough", () => {
    const short = secret(MIN_SIGNING_SECRET_LENGTH - 1);
    expect(() => assertStartSettings({ ...live(), JWT_SECRET: short })).toThrow(/^JWT_SECRET is too short/);
    expect(() => assertStartSettings({ ...live(), JWT_SECRET: `${short}   ` })).toThrow(/^JWT_SECRET is too short/);
    expect(() => assertStartSettings({ ...live(), JWT_SECRET: secret(MIN_SIGNING_SECRET_LENGTH) })).not.toThrow();
  });

  it.each(["staging", "loadtest"])("a short sign-in secret is refused on the %s stack too", (scope) => {
    expect(() => assertStartSettings({ ...live(), OSRA_DEPLOYMENT_SCOPE: scope, JWT_SECRET: "short" })).toThrow(/too short/);
  });

  it.each(["dev-secret-change-me", "e2e-dev-secret"])("refuses the known dev value %s", (value) => {
    expect(() => assertStartSettings({ ...live(), JWT_SECRET: value })).toThrow(/non-dev value/);
  });

  it("only warns outside production", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    expect(() => assertStartSettings({ NODE_ENV: "test" })).not.toThrow();
    expect(warn).toHaveBeenCalledTimes(1);
  });
});

// The function alone proves nothing if the server doesn't call it, or calls it too late.
describe("the server itself refuses the start", () => {
  const apiDir = fileURLToPath(new URL("..", import.meta.url));
  const start = (env: NodeJS.ProcessEnv) =>
    spawnSync(process.execPath, ["--import", "tsx", "src/server.ts"], {
      cwd: apiDir,
      env: { PATH: process.env.PATH, ...env },
      encoding: "utf8",
      timeout: 60_000,
    });

  it.each([
    ["a short sign-in secret", "JWT_SECRET", "abcde-made-up"],
    ["no vault key", "VAULT_KEY", ""],
    ["no database address", "DATABASE_URL", ""],
    ["no service credential", "INTERNAL_HMAC_SECRET", ""],
  ])("%s", (_name, setting, value) => {
    const result = start({ ...live(), [setting]: value });
    expect(result.status).toBe(1);
    expect(result.stderr).toMatch(new RegExp(`Error: ${setting} (must be set|is too short)`));
    if (value) expect(result.stdout + result.stderr).not.toContain(value);
  }, 70_000);
});
