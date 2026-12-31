-- #287 (osra-security#287): the parent's current Lock decision for a pairing, carried in the device's poll answer
-- so an Unlock that expired before the phone came back is not lost. NULL means unknown (never decided, or dropped
-- by a restore across a record gap) and the header is left out. "lockDecidedAt" is the server time of the decision
-- and its revision: the createdAt of the Lock/Unlock command that made it, later than every earlier one.
ALTER TABLE "Device" ADD COLUMN "lockState" TEXT;
ALTER TABLE "Device" ADD COLUMN "lockDecidedAt" TIMESTAMPTZ(3);

-- After a restore from a backup an older decision may come back. The record of the newer one is kept outside
-- (migration 0107's "osra_note_act") and replayed by the lock_decided step, which only takes a strictly later
-- server time; a record gap makes the decision unknown again.
CREATE TRIGGER "restore_lock_decided" AFTER UPDATE OF "lockState", "lockDecidedAt" ON "Device"
  FOR EACH ROW WHEN (NEW."lockState" IS NOT NULL
    AND (NEW."lockState" IS DISTINCT FROM OLD."lockState" OR NEW."lockDecidedAt" IS DISTINCT FROM OLD."lockDecidedAt"))
  EXECUTE FUNCTION "osra_note_act"('lock_decided', 'id', 'lockState', 'lockDecidedAt');
