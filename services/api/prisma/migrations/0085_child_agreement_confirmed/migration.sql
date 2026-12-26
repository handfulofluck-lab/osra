-- Legal pack Schedule 3.2 (#1374): when the parent confirmed that they explained OSRA to the child and that the child
-- agreed. NULL on records made before OSRA asked: it is never filled in later, because nobody confirmed it then.
-- Rollback: ALTER TABLE "ConsentRecord" DROP COLUMN "childAgreementConfirmedAt";
-- AlterTable
ALTER TABLE "ConsentRecord" ADD COLUMN "childAgreementConfirmedAt" TIMESTAMP(3);
