-- #1575: boolean service-sender classification from Android Full SMS raw address (never stores the address itself).
ALTER TABLE "SocialEvent" ADD COLUMN "senderIsService" BOOLEAN;
