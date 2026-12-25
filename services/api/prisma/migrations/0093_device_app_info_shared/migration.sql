-- #442: whether this phone sends the list of installed apps and the screen time (Agree in OSRA Kids).
-- Null: the phone has never said, so an older app or an iPhone is not shown as switched off.
ALTER TABLE "Device" ADD COLUMN "appInfoShared" BOOLEAN;
