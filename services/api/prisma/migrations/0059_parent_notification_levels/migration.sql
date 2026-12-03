-- Parent notification levels per alert category (Settings > Notifications). `{}` = every category keeps
-- today's behaviour (notify with sound on the lock screen), so existing parents see no change.
ALTER TABLE "Parent"
  ADD COLUMN "notificationLevels" JSONB NOT NULL DEFAULT '{}';
