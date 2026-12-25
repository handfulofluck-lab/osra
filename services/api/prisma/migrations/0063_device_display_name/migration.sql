-- #1574: family-scoped parent-chosen display label for an enrolled device.
-- Nullable by design: null falls back to hardware `model`, and a re-paired phone starts null.
ALTER TABLE "Device" ADD COLUMN "displayName" TEXT;
