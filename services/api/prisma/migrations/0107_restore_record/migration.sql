-- What has to be done again after the database was brought back from a backup: every deletion, withdrawal and ended
-- access, written by the database itself in the same transaction as the act, so no route can forget it. The server copies
-- the rows to a place outside the database (`src/lib/restoreRecord.ts`) and deletes them here.
-- A row holds the kind of act, a technical id, a few settings (never a list of people) and the time. Never a name, an
-- address, a number, a birth date, a text or a hash.
CREATE TABLE "RestoreAct" (
  "id" TEXT NOT NULL DEFAULT gen_random_uuid(),
  "seq" BIGSERIAL NOT NULL,
  "kind" TEXT NOT NULL,
  "subjectId" TEXT NOT NULL,
  "detail" JSONB NOT NULL DEFAULT '{}',
  "at" TIMESTAMPTZ(3) NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "RestoreAct_pkey" PRIMARY KEY ("id")
);
CREATE UNIQUE INDEX "RestoreAct_seq_key" ON "RestoreAct"("seq");

-- One row: the newest file of the record that this database knows, the address of this database (a copy has another one),
-- and the last restore it was repaired for.
CREATE TABLE "RestoreRecordState" (
  "id" INTEGER NOT NULL DEFAULT 1,
  "lastFile" INTEGER NOT NULL DEFAULT 0,
  "lastHash" TEXT NOT NULL DEFAULT '',
  "sealedAt" TIMESTAMPTZ(3),
  "completeTo" TIMESTAMPTZ(3),
  "bucket" TEXT NOT NULL DEFAULT '',
  "home" TEXT NOT NULL DEFAULT '',
  "aliveAt" TIMESTAMPTZ(3),
  "restoreId" TEXT NOT NULL DEFAULT '',
  "lostAt" TIMESTAMPTZ(3),
  "openedAt" TIMESTAMPTZ(3),
  "lookAgain" JSONB NOT NULL DEFAULT '{}',
  CONSTRAINT "RestoreRecordState_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "RestoreRecordState_one_row" CHECK ("id" = 1)
);
INSERT INTO "RestoreRecordState" DEFAULT VALUES;

-- Set by a replay when an address was taken off the list. An empty list means every parent, and that would be more people
-- than the family chose, so nobody gets a digest until the owner saves a list.
ALTER TABLE "DigestPrefs" ADD COLUMN "recipientsUnknown" BOOLEAN NOT NULL DEFAULT false;

-- osra_note_act(kind, column of the subject id, columns to keep as detail...). Only the named columns are stored.
CREATE FUNCTION "osra_note_act"() RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  subject_row JSONB := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
  kept JSONB := '{}';
BEGIN
  FOR i IN 2 .. TG_NARGS - 1 LOOP
    kept := kept || jsonb_build_object(TG_ARGV[i], subject_row -> TG_ARGV[i]);
  END LOOP;
  EXECUTE format('INSERT INTO %I."RestoreAct" ("kind", "subjectId", "detail") VALUES ($1, $2, $3)', TG_TABLE_SCHEMA)
    USING TG_ARGV[0], subject_row ->> TG_ARGV[1], kept;
  RETURN NULL;
END;
$$;

CREATE TRIGGER "restore_family_deleted" AFTER DELETE ON "Family"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('family_deleted', 'id');
CREATE TRIGGER "restore_previews_off" AFTER UPDATE OF "incomingPreviewsEnabled" ON "Family"
  FOR EACH ROW WHEN (OLD."incomingPreviewsEnabled" AND NOT NEW."incomingPreviewsEnabled")
  EXECUTE FUNCTION "osra_note_act"('previews_off', 'id');
CREATE TRIGGER "restore_child_deleted" AFTER DELETE ON "Child"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('child_deleted', 'id');
CREATE TRIGGER "restore_protection_ended" AFTER UPDATE OF "protectionEndConfirmedAt" ON "Child"
  FOR EACH ROW WHEN (OLD."protectionEndConfirmedAt" IS NULL AND NEW."protectionEndConfirmedAt" IS NOT NULL)
  EXECUTE FUNCTION "osra_note_act"('protection_ended', 'id', 'protectionEndConfirmedBy');
CREATE TRIGGER "restore_device_removed" AFTER DELETE ON "Device"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('device_removed', 'id');
CREATE TRIGGER "restore_consent_withdrawn" AFTER UPDATE OF "revokedAt" ON "ConsentRecord"
  FOR EACH ROW WHEN (OLD."revokedAt" IS NULL AND NEW."revokedAt" IS NOT NULL)
  EXECUTE FUNCTION "osra_note_act"('consent_withdrawn', 'childId');

-- The newest consent counts. One without sharing, or with an end, narrows an older one that is still valid.
CREATE TRIGGER "restore_consent_narrowed" AFTER INSERT ON "ConsentRecord"
  FOR EACH ROW WHEN (NOT NEW."thirdPartySharing" OR NEW."expiresAt" IS NOT NULL)
  EXECUTE FUNCTION "osra_note_act"('consent_narrowed', 'childId', 'thirdPartySharing', 'expiresAt');
-- The zone decides which country's rules hold for a child, so it can end protection and start it again.
CREATE TRIGGER "restore_time_zone_changed" AFTER UPDATE OF "timezone", "timezoneSource" ON "Family"
  FOR EACH ROW WHEN ((OLD."timezone", OLD."timezoneSource") IS DISTINCT FROM (NEW."timezone", NEW."timezoneSource"))
  EXECUTE FUNCTION "osra_note_act"('time_zone_changed', 'id', 'timezone', 'timezoneSource');
CREATE TRIGGER "restore_protection_on_again" AFTER UPDATE OF "protectionEndConfirmedAt" ON "Child"
  FOR EACH ROW WHEN (OLD."protectionEndConfirmedAt" IS NOT NULL AND NEW."protectionEndConfirmedAt" IS NULL)
  EXECUTE FUNCTION "osra_note_act"('protection_on_again', 'id');

CREATE TRIGGER "restore_parent_deleted" AFTER DELETE ON "Parent"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('parent_deleted', 'id');
CREATE TRIGGER "restore_family_left" AFTER UPDATE OF "familyId" ON "Parent"
  FOR EACH ROW WHEN (OLD."familyId" <> NEW."familyId")
  EXECUTE FUNCTION "osra_note_act"('family_left', 'id', 'familyId', 'role', 'permissions');
CREATE TRIGGER "restore_password_changed" AFTER UPDATE OF "passwordHash" ON "Parent"
  FOR EACH ROW WHEN (OLD."passwordHash" IS DISTINCT FROM NEW."passwordHash")
  EXECUTE FUNCTION "osra_note_act"('password_changed', 'id');
CREATE TRIGGER "restore_second_step_changed"
  AFTER UPDATE OF "mfaEnabled", "mfaSecret", "mfaSmsEnabled", "phoneNumber" ON "Parent"
  FOR EACH ROW WHEN (
    (OLD."mfaEnabled" OR NEW."mfaEnabled" OR OLD."mfaSmsEnabled" OR NEW."mfaSmsEnabled")
    AND (OLD."mfaEnabled", OLD."mfaSecret", OLD."mfaSmsEnabled", OLD."phoneNumber")
      IS DISTINCT FROM (NEW."mfaEnabled", NEW."mfaSecret", NEW."mfaSmsEnabled", NEW."phoneNumber"))
  EXECUTE FUNCTION "osra_note_act"('second_step_changed', 'id');
-- Also without a second step: a code to this number can prove a deletion.
CREATE TRIGGER "restore_phone_changed" AFTER UPDATE OF "phoneNumber" ON "Parent"
  FOR EACH ROW WHEN (OLD."phoneNumber" IS NOT NULL AND OLD."phoneNumber" IS DISTINCT FROM NEW."phoneNumber")
  EXECUTE FUNCTION "osra_note_act"('phone_changed', 'id');
CREATE TRIGGER "restore_sessions_ended" AFTER UPDATE OF "sessionVersion" ON "Parent"
  FOR EACH ROW WHEN (NEW."sessionVersion" > OLD."sessionVersion")
  EXECUTE FUNCTION "osra_note_act"('sessions_ended', 'id', 'sessionVersion');
CREATE TRIGGER "restore_token_revoked" AFTER INSERT ON "RevokedToken"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('token_revoked', 'jti', 'parentId', 'expiresAt');
CREATE TRIGGER "restore_push_token_removed" AFTER DELETE ON "ParentPushToken"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('push_token_removed', 'id');
-- The same phone signed in as another parent: its row moves to them, and the first one must not get it back.
CREATE TRIGGER "restore_push_token_moved" AFTER UPDATE OF "parentId" ON "ParentPushToken"
  FOR EACH ROW WHEN (OLD."parentId" <> NEW."parentId")
  EXECUTE FUNCTION "osra_note_act"('push_token_removed', 'id');
CREATE TRIGGER "restore_recovery_code_removed" AFTER DELETE ON "ParentMfaRecoveryCode"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('recovery_codes_used', 'parentId');
CREATE TRIGGER "restore_recovery_code_spent" AFTER UPDATE OF "usedAt" ON "ParentMfaRecoveryCode"
  FOR EACH ROW WHEN (OLD."usedAt" IS NULL AND NEW."usedAt" IS NOT NULL)
  EXECUTE FUNCTION "osra_note_act"('recovery_codes_used', 'parentId');
CREATE TRIGGER "restore_mfa_reset_closed" AFTER UPDATE OF "state" ON "MfaResetRequest"
  FOR EACH ROW WHEN (NEW."outcomeAt" IS NOT NULL AND OLD."outcomeAt" IS NULL)
  EXECUTE FUNCTION "osra_note_act"('mfa_reset_closed', 'id');
CREATE TRIGGER "restore_invite_closed" AFTER UPDATE OF "status" ON "FamilyInvite"
  FOR EACH ROW WHEN (OLD."status" = 'pending' AND NEW."status" <> 'pending')
  EXECUTE FUNCTION "osra_note_act"('invite_closed', 'id');

CREATE TRIGGER "restore_parent_consent_withdrawn" AFTER INSERT ON "parent_consent_events"
  FOR EACH ROW WHEN (NEW."action" = 'withdrawn')
  EXECUTE FUNCTION "osra_note_act"('parent_consent_withdrawn', 'parent_id', 'purpose');
CREATE TRIGGER "restore_vote_withdrawn" AFTER DELETE ON "SocialEventFeedback"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('vote_withdrawn', 'socialEventId', 'parentId');
CREATE TRIGGER "restore_help_message_deleted" AFTER DELETE ON "help_requests"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('help_message_deleted', 'id');
CREATE TRIGGER "restore_sos_closed" AFTER UPDATE OF "acknowledged" ON "Alert"
  FOR EACH ROW WHEN (NEW."category" = 'sos' AND NEW."acknowledged" AND NOT OLD."acknowledged")
  EXECUTE FUNCTION "osra_note_act"('sos_closed', 'id');
CREATE TRIGGER "restore_place_deleted" AFTER DELETE ON "Geofence"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('place_deleted', 'id');
-- The switches of `DigestPrefs`: mails and the family's routine alerts. The last value counts, so switching on is noted
-- too. Without a row everything is on, so a first row can be a withdrawal.
CREATE TRIGGER "restore_digest_switched" AFTER UPDATE OF "dailyEmail", "weeklyEmail", "pushEnabled" ON "DigestPrefs"
  FOR EACH ROW WHEN ((OLD."dailyEmail", OLD."weeklyEmail", OLD."pushEnabled") IS DISTINCT FROM (NEW."dailyEmail", NEW."weeklyEmail", NEW."pushEnabled"))
  EXECUTE FUNCTION "osra_note_act"('digest_switched', 'familyId', 'dailyEmail', 'weeklyEmail', 'pushEnabled');
CREATE TRIGGER "restore_digest_switched_first" AFTER INSERT ON "DigestPrefs"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('digest_switched', 'familyId', 'dailyEmail', 'weeklyEmail', 'pushEnabled');
-- An empty list or no row means every parent, so a first list can leave somebody out as well.
CREATE TRIGGER "restore_digest_recipients_fewer" AFTER UPDATE OF "emails" ON "DigestPrefs"
  FOR EACH ROW WHEN (NOT NEW."emails" @> OLD."emails" OR (OLD."emails" = '{}' AND NEW."emails" <> '{}'))
  EXECUTE FUNCTION "osra_note_act"('digest_recipients_fewer', 'familyId');
CREATE TRIGGER "restore_digest_recipients_first" AFTER INSERT ON "DigestPrefs"
  FOR EACH ROW WHEN (NEW."emails" <> '{}')
  EXECUTE FUNCTION "osra_note_act"('digest_recipients_fewer', 'familyId');
CREATE TRIGGER "restore_alert_levels_changed" AFTER UPDATE OF "notificationLevels" ON "Parent"
  FOR EACH ROW WHEN (OLD."notificationLevels" IS DISTINCT FROM NEW."notificationLevels")
  EXECUTE FUNCTION "osra_note_act"('alert_levels_changed', 'id', 'notificationLevels', 'notificationLevelsOnSince');
-- Which apps' messages are checked. The revisions refuse a preview that was read before its app was switched off.
CREATE TRIGGER "restore_monitoring_changed" AFTER UPDATE OF "socialMonitoring" ON "RuleSet"
  FOR EACH ROW WHEN (OLD."socialMonitoring" IS DISTINCT FROM NEW."socialMonitoring")
  EXECUTE FUNCTION "osra_note_act"('monitoring_changed', 'childId', 'socialMonitoring', 'socialMonitoringOrigin', 'incomingPreviewRevisions');
CREATE TRIGGER "restore_monitoring_first" AFTER INSERT ON "RuleSet"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('monitoring_changed', 'childId', 'socialMonitoring', 'socialMonitoringOrigin', 'incomingPreviewRevisions');

-- Only that it changed, never who or which date: the parents are asked to look at it again.
CREATE TRIGGER "restore_contacts_changed" AFTER UPDATE OF "contactAllowlist" ON "RuleSet"
  FOR EACH ROW WHEN (OLD."contactAllowlist" IS DISTINCT FROM NEW."contactAllowlist")
  EXECUTE FUNCTION "osra_note_act"('contacts_changed', 'childId');
CREATE TRIGGER "restore_contacts_first" AFTER INSERT ON "RuleSet"
  FOR EACH ROW WHEN (NEW."contactAllowlist" <> '{}')
  EXECUTE FUNCTION "osra_note_act"('contacts_changed', 'childId');
CREATE TRIGGER "restore_sender_muted" AFTER INSERT ON "SocialSenderMute"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('mutes_changed', 'childId');
CREATE TRIGGER "restore_sender_unmuted" AFTER DELETE ON "SocialSenderMute"
  FOR EACH ROW WHEN (OLD."expiresAt" IS NULL OR OLD."expiresAt" > now() AT TIME ZONE 'UTC')
  EXECUTE FUNCTION "osra_note_act"('mutes_changed', 'childId');
CREATE TRIGGER "restore_birth_date_changed" AFTER INSERT ON "ChildBirthYearChange"
  FOR EACH ROW EXECUTE FUNCTION "osra_note_act"('birth_date_changed', 'childId');
