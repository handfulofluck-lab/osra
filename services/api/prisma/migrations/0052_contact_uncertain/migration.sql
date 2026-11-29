-- #1305 item 6: uncertain messages still scan, but never share a confident chat identity.
ALTER TABLE "SocialEvent"
    ADD COLUMN "contactUncertain" BOOLEAN NOT NULL DEFAULT false;
