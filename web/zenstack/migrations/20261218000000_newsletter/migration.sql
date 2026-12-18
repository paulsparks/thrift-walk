-- The mailing list the footer's "Join the market" form signs up to, so the
-- team can email product updates. Nothing sends email automatically.

-- One row per address. "email" is stored trimmed and lower-cased, so the
-- unique index holds however it was typed. Signing up again clears
-- "unsubscribedAt". "unsubscribeToken" (32 random bytes, base64url) goes in
-- every email's unsubscribe link. "userId" is the member who added the
-- address; the row goes with their account.
-- CreateTable
CREATE TABLE "newsletter_subscriber" (
    "id" TEXT NOT NULL,
    "email" TEXT NOT NULL CHECK (length("email") BETWEEN 3 AND 254 AND "email" = lower(btrim("email"))),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "unsubscribedAt" TIMESTAMP(3),
    "unsubscribeToken" TEXT NOT NULL CHECK ("unsubscribeToken" ~ '^[A-Za-z0-9_-]{43,}$'),
    "userId" TEXT,

    CONSTRAINT "newsletter_subscriber_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE UNIQUE INDEX "newsletter_subscriber_email_key" ON "newsletter_subscriber"("email");

-- CreateIndex
CREATE UNIQUE INDEX "newsletter_subscriber_unsubscribeToken_key" ON "newsletter_subscriber"("unsubscribeToken");

-- CreateIndex
CREATE INDEX "newsletter_subscriber_userId_idx" ON "newsletter_subscriber"("userId");

-- Unsubscribe links are looked up by the token's SHA-256, not the token
-- itself, so how long a lookup takes says nothing about which tokens exist
-- (web/src/lib/newsletter.ts). decode(..., 'escape') gives the token's bytes
-- unchanged, as a token has no backslashes, and unlike textsend it is allowed
-- in an index.
CREATE UNIQUE INDEX "newsletter_subscriber_unsubscribeToken_sha256_key" ON "newsletter_subscriber"(sha256(decode("unsubscribeToken", 'escape')));

-- AddForeignKey
ALTER TABLE "newsletter_subscriber" ADD CONSTRAINT "newsletter_subscriber_userId_fkey" FOREIGN KEY ("userId") REFERENCES "user"("id") ON DELETE CASCADE ON UPDATE CASCADE;
