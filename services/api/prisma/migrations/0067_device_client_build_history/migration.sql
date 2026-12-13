-- ADR-0060 (#1683): the server keeps which builds each device has run, and when it changed.
-- All additions are nullable or new, so existing rows and running tasks are untouched.
ALTER TABLE "Device"
    ADD COLUMN "clientChangedAt" TIMESTAMPTZ(3),
    ADD COLUMN "previousClientVersion" TEXT,
    ADD COLUMN "previousClientBuild" INTEGER;

ALTER TABLE "ParentPushToken" ADD COLUMN "clientVersion" TEXT;

CREATE TABLE "DeviceClientBuild" (
    "id" TEXT NOT NULL,
    "deviceId" TEXT NOT NULL,
    "app" TEXT NOT NULL,
    "version" TEXT NOT NULL,
    "build" INTEGER NOT NULL,
    "flavour" TEXT NOT NULL,
    "osVersion" TEXT,
    "firstSeenAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    -- Insertion order: reads and the prune order by this, because two changes can share a millisecond.
    "seq" BIGSERIAL NOT NULL,
    CONSTRAINT "DeviceClientBuild_pkey" PRIMARY KEY ("id"),
    CONSTRAINT "DeviceClientBuild_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "DeviceClientBuild_deviceId_seq_idx" ON "DeviceClientBuild"("deviceId", "seq");

-- Devices that already reported a build get it as their first history row, so nobody reads "no history"
-- for a phone whose build the server already knows. firstSeenAt is the migration time: the true first
-- time is not known, and the row says only "on this build at least since".
INSERT INTO "DeviceClientBuild" ("id", "deviceId", "app", "version", "build", "flavour", "osVersion", "firstSeenAt")
SELECT gen_random_uuid()::text, d."id", d."clientApp", d."clientVersion", d."clientBuild", d."clientFlavour", d."osVersion", CURRENT_TIMESTAMP
FROM "Device" d
WHERE d."clientApp" IS NOT NULL AND d."clientVersion" IS NOT NULL AND d."clientBuild" IS NOT NULL AND d."clientFlavour" IS NOT NULL;
