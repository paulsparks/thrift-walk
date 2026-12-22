-- The welcome email the site sends when an address joins the mailing list
-- (web/src/lib/newsletter.ts). "welcomeSentAt" is when it went out, and NULL
-- until then. The send is claimed by setting it only while it is NULL, so an
-- address gets the welcome at most once, however often it signs up again; a
-- failed send sets it back to NULL so a later signup can try again.
-- AlterTable
ALTER TABLE "newsletter_subscriber" ADD COLUMN "welcomeSentAt" TIMESTAMP(3);
