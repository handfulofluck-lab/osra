/**
 * Every column of every table, and what a restore from a backup means for it. `restore-record-db.test.ts` compares it with
 * the schema, so a new column needs an answer here before it can merge:
 *
 * - `recorded`: by the kind of act that does it again. Without a parent's choice in it, a deleted row is recorded all the same.
 * - `safe`: something a family can take back or make narrower that isn't in the record, and why an old value does no harm.
 * - `notCovered`: the backup's value comes back. The person who runs the restore and the family have to know it.
 * - `fact`: nothing a family decides: ids, times, reports of a phone, texts, counters.
 *   The id of a parent, child, family or device is one only while no code changes it in an existing row.
 */
export interface Answer {
  recorded?: Record<string, string>;
  safe?: Record<string, string>;
  notCovered?: Record<string, string>;
  fact?: string;
}

const ENDED = "every replay ends it, whatever the record says";
const BY_AGE = "deleted by age, which the replay does again";
const STORE = "asked again at the store";
const REPORTED = "the phone or computer reports it again";

export const RESTORE_INVENTORY: Record<string, Answer> = {
  Family: {
    recorded: {
      family_deleted: "id", time_zone_changed: "timezone timezoneSource",
      previews_off: "incomingPreviewsEnabled incomingPreviewsVersion incomingPreviewsChangedAt",
    },
    safe: { "every replay sets it to now, so what needs 14 quiet days waits": "membersChangedAt" },
    notCovered: { "the family's name": "name" },
    fact: "region createdAt storeAccountId incomingPreviewsChangedBy",
  },
  Parent: {
    recorded: {
      parent_deleted: "id", family_left: "familyId role permissions", password_changed: "passwordHash",
      second_step_changed: "mfaEnabled mfaSecret mfaSmsEnabled lastSecurityChangeAt", phone_changed: "phoneNumber phoneVerifiedAt",
      sessions_ended: "sessionVersion", alert_levels_changed: "notificationLevels notificationLevelsOnSince",
    },
    safe: { "the parent's app reports it again": "language" },
    fact: "email displayName createdAt emailVerifiedAt emailVerificationRequiredAt",
  },
  Child: {
    recorded: {
      child_deleted: "id", protection_ended: "protectionEndConfirmedAt protectionEndConfirmedBy",
      protection_on_again: "protectionRestartedAt", birth_date_changed: "birthYear birthDate",
      consent_wait_ended: "consentDueAt",
    },
    notCovered: { "a child's name and picture": "displayName avatarUrl" },
    fact: "familyId createdAt usageLocalStartDay usageCutoverAt",
  },
  Device: {
    recorded: { device_removed: "id" },
    safe: {
      [REPORTED]: "osVersion status batteryPct lastSeen lastBootAt lastBootCount pushToken appsReportedAt appliedRulesVersion appsVersion appInfoShared "
        + "locationGrant locationGrantReportedAt capabilities capabilitiesReportedAt childAccountSince clientApp clientVersion clientBuild clientFlavour",
      "without access or the notice on the phone it sends no previews": "previewDisclosureId previewAccess previewRevision previewReportedAt",
      "a phone paired again is a new row, and the old one is recorded as removed": "internalSecret deviceFingerprint pairedAt",
    },
    notCovered: { "a phone's name": "displayName", "the PIN took the app off a phone, so the parents hear that it is silent": "protectionRemovedAt protectionRemovedReason" },
    fact: "childId platform model updateChannel setupCompletedAt legacyFullSeenAt clientChangedAt previousClientVersion previousClientBuild",
  },
  ConsentRecord: {
    recorded: { consent_withdrawn: "revokedAt", consent_narrowed: "thirdPartySharing expiresAt" },
    fact: "id childId parentId method jurisdiction grantedAt ageGroup textVersion textLocale textHash",
  },
  UsChildConsent: {
    recorded: { us_consent_withdrawn: "id withdrawnAt" },
    notCovered: { "an agreement given after the backup, so the parent reads the notice again": "agreedAt confirmedAt" },
    fact: "childId parentId noticeVersion noticeHash openedAt noticeEmailedAt noticeMessageId chargeId consentRecordId",
  },
  ParentConsentEvent: {
    recorded: { parent_consent_withdrawn: "purpose action" },
    fact: "id parentId textVersion documentVersion locale textHash surface clientVersion eventType documentHashes exactWording authEvent authorityConfirmed region createdAt",
  },
  RuleSet: {
    recorded: {
      monitoring_changed: "socialMonitoring socialMonitoringOrigin incomingPreviewRevisions",
      contacts_changed: "contactAllowlist",
    },
    safe: { "no code reads it": "incomingPreviews" },
    notCovered: {
      "time limits, bedtime and school hours": "dailyLimitMinutes weekendLimitMinutes bedtimeStart bedtimeEnd bedtimeEnabled schoolHoursEnabled "
        + "schoolHoursOnIphone schoolHoursStart schoolHoursEnd schoolDays bonusMinutesToday routines",
      "blocked and allowed sites and apps": "blockedCategories allowedDomains blockedDomains safeSearchEnforced youtubeRestrictedMode alwaysAllowedApps appRules appGroupRules",
    },
    fact: "id childId rulesVersion updatedAt",
  },
  SocialSenderMute: {
    recorded: { mutes_changed: "id senderKey kind app templateHash expiresAt" },
    fact: "familyId childId createdAt",
  },
  DigestPrefs: {
    recorded: { digest_switched: "dailyEmail weeklyEmail pushEnabled", digest_recipients_fewer: "emails recipientsUnknown" },
    fact: "familyId",
  },
  DigestRecipient: { recorded: { digest_recipients_fewer: "id familyId email confirmedAt tokenHash tokenExpiresAt" }, fact: "createdAt" },
  ParentPushToken: {
    recorded: { push_token_removed: "id parentId token" },
    safe: { "older than the parent's `sessionVersion` means refused": "sessionVersion" },
    fact: "platform appVersion clientApp clientVersion clientBuild clientFlavour createdAt lastSeenAt",
  },
  RevokedToken: { recorded: { token_revoked: "jti parentId expiresAt" } },
  ParentMfaRecoveryCode: { recorded: { recovery_codes_used: "id codeHash usedAt" }, fact: "parentId createdAt" },
  MfaResetRequest: {
    recorded: { mfa_reset_closed: "id state outcomeAt cancelledReason completedAt" },
    safe: { [ENDED]: "emailConfirmedAt witnessKind witnessRef witnessAt windowEndsAt failedCodeAttempts codeHash codeExpiresAt" },
    fact: "parentId familyId createdAt",
  },
  FamilyInvite: { recorded: { invite_closed: "id status" }, safe: { [ENDED]: "email role permissions" }, fact: "familyId createdAt" },
  PhoneVerificationChallenge: {
    safe: { [ENDED]: "id purpose targetPhone codeDigest expiresAt attempts lockedAt usedAt invalidatedAt parentSessionVersion" }, fact: "parentId createdAt",
  },
  AccountDeletionToken: { safe: { [ENDED]: "id tokenHash expiresAt usedAt" }, fact: "parentId createdAt" },
  FamilyDeletionRequest: {
    safe: { [ENDED]: "state deleteAt remindedAt claimedAt outcomeAt", "read only while the request is open": "days ownerOnly withoutAuthenticator" },
    fact: "id familyId parentId createdAt",
  },
  EmailVerificationToken: { safe: { [ENDED]: "id tokenHash expiresAt usedAt" }, fact: "parentId createdAt" },
  DeviceCommand: {
    safe: { [ENDED]: "id type payload status expiresAt supersededAt" }, fact: "deviceId requestedBy attempts createdAt deliveredAt ackedAt result",
  },
  Geofence: { recorded: { place_deleted: "id label lat lng radiusM notifyOnEnter notifyOnExit routineId" }, fact: "childId" },
  HelpRequest: { recorded: { help_message_deleted: "id messageEncrypted recipientIds" }, fact: "familyId childId deviceId clientRequestId createdAt" },
  Alert: {
    recorded: { sos_closed: "acknowledged" },
    safe: { "removed by age or for a deleted child, which the replay does again": "title body metadata dedupeKey" },
    fact: "id childId familyId deviceId severity category attemptCount createdAt lastActivityAt heldDuringSetup",
  },
  SocialEventFeedback: {
    recorded: { vote_withdrawn: "id socialEventId parentId" },
    notCovered: { "a vote changed to the opposite": "verdict" },
    fact: "firstVotedAt lastChangedAt changeCount modelVersion lang topCategory topScore cutoff path severity",
  },
  TrainingFeedbackSample: {
    recorded: { vote_withdrawn: "id socialEventId parentId messageCipher", parent_consent_withdrawn: "consentTextVersion" },
    notCovered: { "a vote changed to the opposite": "verdict" },
    fact: "childId familyId app concernTypes modelVersion lang topCategory topScore cutoff path severity createdAt updatedAt exportedBatchId",
  },
  ChildInternetOperation: {
    notCovered: { "internet paused or on, until a parent presses again": "desiredPaused" }, fact: "childId id generation requestedAt targets",
  },
  ComputerZone: {
    notCovered: { "the answer about a computer's time zone": "chosenZone previousZone keptAgainst" }, fact: "deviceId currentZone followedZone alertedZone alertedAt",
  },
  ComputerZoneAnswer: { notCovered: { "the answer about a computer's time zone": "answer followsZone" }, fact: "id deviceId askedZone actorName actorParentId answeredAt" },
  TimeRequestResolution: { notCovered: { "the answer to a child's request": "action minutes" }, fact: "alertId actorName resolvedAt" },
  AccessRequestResolution: { notCovered: { "the answer to a child's request": "action" }, fact: "alertId actorName actorParentId resolvedAt" },
  InstallRequest: { notCovered: { "the answer to a child's request": "status" }, fact: "id childId packageId appName createdAt" },
  PairingDecision: {
    safe: { "a refused phone has no row of its own, and every open pairing ends": "decision" }, fact: "id familyId childId parentId claimId platform model createdAt",
  },
  FamilyPurchase: {
    safe: { [STORE]: "familyId status expiresAt endedAt autoRenews heldCoverage nextCheckAt storeNewsAt" },
    fact: "id source productId storeRefHash storeRefEnc periodRefHash periodStartedAt lastVerifiedAt cause createdAt",
  },
  UnansweredRefund: { safe: { [STORE]: "refundedAt nextTryAt" }, fact: "source storeRefHash periodRefHash firstTriedAt tries" },
  ServicePause: {
    safe: { [STORE]: "state pausesAt source storeRefHash", "raised for every family by --after-restore before the server answers": "version" },
    notCovered: { "the team ended a wrong pause": "excusedRef" },
    fact: "familyId since warnedAt lastPausedAt",
  },
  PauseWarning: { fact: "familyId parentId sentAt" },
  PauseControl: { safe: { "the job stops again at a mass pause": "stoppedAt releasedAt" }, fact: "id leaseUntil" },
  FamilyCharge: {
    notCovered: { "a payment refunded after the backup counts until the store is asked again": "verdict" },
    fact: "id familyId source storeRefHash periodRefHash productId amount currency chargedAt orderRefEnc emailedAt messageId tries nextTryAt createdAt",
  },
  RefundedPurchase: { safe: { [STORE]: "decidedAt reversed" }, fact: "source storeRefHash createdAt" },
  ReplacedPurchase: { fact: "source storeRefHash familyId createdAt" },
  ActivityEvent: { safe: { [BY_AGE]: "type payload" }, fact: "id childId deviceId ts usageLocalDay" },
  AppUsageDaily: { safe: { [BY_AGE]: "app minutes" }, fact: "id childId deviceId day updatedAt" },
  AppUsageLocalDaily: { safe: { [BY_AGE]: "app telemetryMinutes activityMinutes" }, fact: "childId deviceId day" },
  WebVisit: { safe: { [BY_AGE]: "domain url category" }, fact: "id childId deviceId ts blocked" },
  LocationPing: { safe: { [BY_AGE]: "lat lng accuracyM" }, fact: "id childId deviceId timestamp receivedAt" },
  SocialEvent: {
    safe: { [BY_AGE]: "contact previewCipher contextCipher" },
    fact: "id childId app severity modelVersion lang topCategory topScore cutoff path aiStatus aiReason templateHash contactUncertain direction senderIsService origin replayKey "
      + "alertSettledAt capturedAt writtenAt noticeDeviceId noticeUsedById concernTypes createdAt",
  },
  DeviceApp: { safe: { [REPORTED]: "packageId label isSystem essential icon" }, fact: "id deviceId updatedAt" },
  // Written by the server or a phone, never by a parent. They go with the family, parent, child or device that is in the record.
  AiScanUsage: { fact: "id familyId day scans aiCalls" },
  // The running total of the monthly SMS limit. After a restore it lacks only the texts sent after the backup.
  SmsSpend: { fact: "month micro sosRefusedAt" },
  DigestSend: { fact: "id familyId kind period sentAt failedReason" },
  ChildBirthYearChange: { fact: "id familyId childId parentId fromYear toYear fromDate toDate createdAt" },
  PinOpening: { fact: "deviceId reportId openedAt openUntil ended wokenAt lockedAgainAt closedAt" },
  UsageTelemetryWindow: { fact: "deviceId windowId childId childLocalDate startedAt endedAt createdAt" },
  ActivityEventReceipt: { fact: "deviceId eventId outcome reason storedTs createdAt" },
  UploadReceipt: { fact: "deviceId route eventId fingerprint claimToken claimedAt flagged socialEventId createdAt" },
  ActivityGapCounter: { fact: "deviceId lastSeq lastDroppedUrl lastDroppedLock lastExpiredUrl lastExpiredLock droppedUrl droppedLock expiredUrl expiredLock updatedAt" },
  SocialLineSeen: { fact: "parentId socialEventId createdAt" },
  AlertSummarySkip: { fact: "parentId alertId deliveryId" },
  StagingScanOutcome: { fact: "traceId childId socialEventId providers createdAt" },
  DeviceClientBuild: { fact: "id deviceId app version build flavour osVersion firstSeenAt seq" },
  TrainingBatchRun: { fact: "id monthKey status threshold eligibleCount exportedCount artifactUri artifactSha256 startedAt completedAt" },
  RestoreAct: { fact: "id seq kind subjectId detail at" },
  RestoreRecordState: { fact: "id lastFile lastHash sealedAt completeTo bucket home aliveAt restoreId lostAt openedAt lookAgain" },
};
