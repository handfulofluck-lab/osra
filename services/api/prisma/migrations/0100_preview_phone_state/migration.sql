-- ADR-0090 (#1981): what a phone said about message previews: the notice that was passed on it, and whether Android's
-- notification access is on. Null: the phone has never said, which is off. No existing phone starts with a value.
ALTER TABLE "Device"
  ADD COLUMN "previewDisclosureId" TEXT,
  ADD COLUMN "previewAccess" BOOLEAN,
  ADD COLUMN "previewRevision" INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN "previewReportedAt" TIMESTAMPTZ(3);
