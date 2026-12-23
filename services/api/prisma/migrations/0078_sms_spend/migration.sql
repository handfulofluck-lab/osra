-- #2027: one running total per month for the approved SMS limit. New table only; nothing existing changes.
CREATE TABLE "SmsSpend" (
    "month" TEXT NOT NULL,
    "micro" BIGINT NOT NULL,
    "sosRefusedAt" TIMESTAMPTZ(3),

    CONSTRAINT "SmsSpend_pkey" PRIMARY KEY ("month")
);
