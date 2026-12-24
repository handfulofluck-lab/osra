-- #2031 "Ask for help": one message a child chose to send to the parents named on the child's screen.
-- A table of its own, never an alert row: alerts are kept for 12 months and guardians can read them.
CREATE TABLE "help_requests" (
  "id" TEXT NOT NULL DEFAULT gen_random_uuid(),
  "family_id" TEXT NOT NULL,
  "child_id" TEXT NOT NULL,
  "device_id" TEXT NOT NULL,
  "client_request_id" TEXT NOT NULL,
  "message_encrypted" TEXT NOT NULL,
  "recipient_ids" TEXT[] NOT NULL,
  "created_at" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "help_requests_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "help_requests_child_id_fkey" FOREIGN KEY ("child_id") REFERENCES "Child"("id") ON DELETE CASCADE ON UPDATE CASCADE
);
CREATE UNIQUE INDEX "help_requests_device_id_client_request_id_key" ON "help_requests"("device_id", "client_request_id");
CREATE INDEX "help_requests_family_id_created_at_idx" ON "help_requests"("family_id", "created_at");
CREATE INDEX "help_requests_child_id_created_at_idx" ON "help_requests"("child_id", "created_at");
CREATE INDEX "help_requests_created_at_idx" ON "help_requests"("created_at");
