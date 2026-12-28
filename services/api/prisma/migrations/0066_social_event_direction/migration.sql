-- #1708: Preserve existing rows as unconfirmed. Keep the validation scan
-- separate from the short lock needed to add the nullable column.
ALTER TABLE "SocialEvent"
    ADD COLUMN "direction" TEXT,
    ADD CONSTRAINT "SocialEvent_direction_check"
        CHECK ("direction" IN ('inbound', 'outbound')) NOT VALID;

ALTER TABLE "SocialEvent" VALIDATE CONSTRAINT "SocialEvent_direction_check";
