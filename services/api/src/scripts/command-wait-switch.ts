import { WAIT_OFF_KEY, WAIT_SWITCH_CHANNEL } from "../lib/commandWait.js";
import { getRedis } from "../redis.js";

/**
 * #2354: stops the waiting questions of computers on every task at once, and allows them again.
 *
 *   node dist/scripts/command-wait-switch.js off | on | status
 *
 * After `off` the computers ask once a minute, as before. The word is kept in Redis: for good, set
 * `COMMAND_WAIT_MAX_OPEN` to 0. `on` doesn't start anything where that setting is 0.
 */
const redis = getRedis();
const word = process.argv[2];
try {
  if (word === "off") {
    await redis.set(WAIT_OFF_KEY, new Date().toISOString());
    await redis.publish(WAIT_SWITCH_CHANNEL, "off");
  } else if (word === "on") {
    await redis.del(WAIT_OFF_KEY);
  } else if (word !== "status") {
    throw new Error("usage: command-wait-switch off | on | status");
  }
  const off = await redis.get(WAIT_OFF_KEY);
  console.log(off ? `command waits: switched off since ${off}` : "command waits: allowed, up to COMMAND_WAIT_MAX_OPEN per task");
} catch (err) {
  console.error(err instanceof Error ? err.message : err);
  process.exitCode = 1;
} finally {
  redis.disconnect();
}
