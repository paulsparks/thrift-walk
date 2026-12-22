-- A mailing-list row is the only record that an address has left the list
-- and has had its one welcome email. It used to be deleted with the account
-- that first typed the address in, so the address could be added and welcomed
-- again. Keep the row and forget only who added it.
ALTER TABLE "newsletter_subscriber" DROP CONSTRAINT "newsletter_subscriber_userId_fkey";
ALTER TABLE "newsletter_subscriber" ADD CONSTRAINT "newsletter_subscriber_userId_fkey" FOREIGN KEY ("userId") REFERENCES "user"("id") ON DELETE SET NULL ON UPDATE CASCADE;

-- A deleted account's own address stops getting mail: it is marked as
-- unsubscribed (and kept, so nobody else can add it back).
CREATE FUNCTION newsletter_forget_deleted_account() RETURNS trigger AS $$
BEGIN
    UPDATE "newsletter_subscriber"
       SET "unsubscribedAt" = now()
     WHERE "email" = lower(btrim(OLD."email"))
       AND "unsubscribedAt" IS NULL;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER newsletter_forget_deleted_account BEFORE DELETE ON "user"
    FOR EACH ROW EXECUTE FUNCTION newsletter_forget_deleted_account();
