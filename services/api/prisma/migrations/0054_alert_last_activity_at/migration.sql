-- #1349: track latest activity timestamp on Alert so GET /v1/alerts orders grouped alerts by
-- latest activity (with id tie-breaker) before pagination instead of by initial createdAt.
ALTER TABLE "Alert" ADD COLUMN "lastActivityAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP;

-- Session-local helper (PostgreSQL 12+) so impossible calendar dates, bad timezone offsets/names
-- (e.g. "+99:00", "Mars/Phobos"), overflow values, or far-future spoofed metadata timestamps fall
-- back cleanly to the next valid metadata timestamp or "createdAt" without aborting migration.
CREATE FUNCTION pg_temp.osra_try_parse_utc_ts(raw TEXT) RETURNS TIMESTAMP(3)
LANGUAGE plpgsql
AS $$
DECLARE
  trimmed TEXT;
  parsed TIMESTAMP(3);
BEGIN
  IF raw IS NULL THEN
    RETURN NULL;
  END IF;
  trimmed := btrim(raw);
  IF trimmed !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}' THEN
    RETURN NULL;
  END IF;
  parsed := (trimmed::timestamptz AT TIME ZONE 'UTC');
  IF parsed > (CURRENT_TIMESTAMP AT TIME ZONE 'UTC') + INTERVAL '5 minutes' THEN
    RETURN NULL;
  END IF;
  RETURN parsed;
EXCEPTION
  WHEN OTHERS THEN
    RETURN NULL;
END;
$$;

-- Floor at "createdAt" so a spoofed/historical past timestamp (e.g. "... BC") never sinks an alert
-- below its own creation time.
UPDATE "Alert"
SET "lastActivityAt" = GREATEST(
  "createdAt",
  COALESCE(
    pg_temp.osra_try_parse_utc_ts("metadata"->>'latestAt'),
    pg_temp.osra_try_parse_utc_ts("metadata"->>'lastAt'),
    "createdAt"
  )
);

DROP FUNCTION pg_temp.osra_try_parse_utc_ts(TEXT);

CREATE INDEX "Alert_childId_lastActivityAt_id_idx" ON "Alert"("childId", "lastActivityAt", "id");
CREATE INDEX "Alert_familyId_lastActivityAt_id_idx" ON "Alert"("familyId", "lastActivityAt", "id");
