-- #1349: track latest activity timestamp on Alert so GET /v1/alerts orders grouped alerts by
-- latest activity (with id tie-breaker) before pagination instead of by initial createdAt.
ALTER TABLE "Alert" ADD COLUMN "lastActivityAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP;

-- Session-local helper (PostgreSQL 12+) so impossible calendar dates, overflow values
-- (e.g. "2026-13-45T10:00:00Z", "2026-02-30T10:00:00Z"), or far-future spoofed metadata timestamps
-- fall back cleanly to the next valid metadata timestamp or "createdAt" without aborting migration.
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
  WHEN invalid_datetime_format OR datetime_field_overflow THEN
    RETURN NULL;
END;
$$;

UPDATE "Alert"
SET "lastActivityAt" = COALESCE(
  pg_temp.osra_try_parse_utc_ts("metadata"->>'latestAt'),
  pg_temp.osra_try_parse_utc_ts("metadata"->>'lastAt'),
  "createdAt"
);

DROP FUNCTION pg_temp.osra_try_parse_utc_ts(TEXT);

CREATE INDEX "Alert_childId_lastActivityAt_id_idx" ON "Alert"("childId", "lastActivityAt", "id");
CREATE INDEX "Alert_familyId_lastActivityAt_id_idx" ON "Alert"("familyId", "lastActivityAt", "id");
