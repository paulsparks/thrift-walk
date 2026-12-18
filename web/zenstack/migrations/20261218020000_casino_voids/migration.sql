-- Bets the game server called off when there was no open bet under the key:
-- the bet's debit may still have been on its way. casinoVoid writes a row
-- here and the debit path refuses a debit whose key is here, so tokens are
-- never taken for a bet that was already answered "nothing to give back".
-- (token_ledger cannot hold this: its amounts are never 0.) Rows older than
-- a day are deleted by the cleanup job (web/src/lib/market/media.ts).

-- "requestKey" is the request key the bet's debit was sent with.
CREATE TABLE casino_void (
 "userId" TEXT NOT NULL REFERENCES "user"(id) ON DELETE CASCADE ON UPDATE CASCADE,
 "requestKey" TEXT NOT NULL CHECK (length("requestKey") BETWEEN 1 AND 100),
 "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY ("userId", "requestKey")
);
CREATE INDEX "casino_void_createdAt_idx" ON casino_void("createdAt");
