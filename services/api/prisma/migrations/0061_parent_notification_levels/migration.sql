-- Parent notification levels per alert category (Settings > Notifications). `{}` = every category keeps
-- today's behaviour (notify with sound on the lock screen), so existing parents see no change.
ALTER TABLE "Parent"
  ADD COLUMN "notificationLevels" JSONB NOT NULL DEFAULT '{}';

-- When each category was last turned back on from "in the app only". An alert created before that time keeps
-- its original "in the app only" decision through the Android catch-up (Codex review, #1512).
ALTER TABLE "Parent"
  ADD COLUMN "notificationLevelsOnSince" JSONB NOT NULL DEFAULT '{}';
