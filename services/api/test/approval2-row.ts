import {
  APPROVAL2_AWS_REGION, APPROVAL2_EN_NOTICE_HASH, APPROVAL2_EVENT_TYPE, APPROVAL2_NOTICE_VERSION, APPROVAL2_PURPOSES,
  APPROVAL2_TRAINING_CATEGORIES,
} from "../src/lib/approval2Copy.js";

/** The parent's yes to AI model learning, as the ledger stores it. */
export const approval2Row = {
  id: "a2-1", consentId: "a2-consent-1", eventType: APPROVAL2_EVENT_TYPE, parentId: "parent-1", childId: null, state: "consented",
  noticeVersion: APPROVAL2_NOTICE_VERSION, noticeHash: APPROVAL2_EN_NOTICE_HASH,
  trainingCategories: [...APPROVAL2_TRAINING_CATEGORIES], purposes: [...APPROVAL2_PURPOSES], awsRegion: APPROVAL2_AWS_REGION,
  region: "EU", verificationStatus: "not_required", expiresAt: null, intakeStoppedAt: null,
};
