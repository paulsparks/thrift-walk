-- Tokens are play money: a player gets some for joining the game each day and
-- can win or lose them in the casino. They cannot be bought, sold, cashed out
-- or passed to another player.

-- One row per player who has ever held tokens. "balance" is what they can
-- spend and can never go below zero. "lifetimeEarned" is everything they have
-- been given or have won; spending does not lower it.
CREATE TABLE token_account (
 "userId" TEXT PRIMARY KEY REFERENCES "user"(id) ON DELETE CASCADE ON UPDATE CASCADE,
 balance INTEGER NOT NULL DEFAULT 0 CHECK (balance >= 0),
 "lifetimeEarned" INTEGER NOT NULL DEFAULT 0 CHECK ("lifetimeEarned" >= 0),
 "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
 "updatedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- Every change to a balance, one row each, never edited afterwards. "amount"
-- is what was added to the balance (negative when tokens were spent) and
-- "earned" how much of it counted towards "lifetimeEarned".
CREATE TABLE token_ledger (
 id TEXT PRIMARY KEY,
 "userId" TEXT NOT NULL REFERENCES "user"(id) ON DELETE CASCADE ON UPDATE CASCADE,
 amount INTEGER NOT NULL CHECK (amount <> 0),
 earned INTEGER NOT NULL DEFAULT 0 CHECK (earned >= 0 AND earned <= GREATEST(amount, 0)),
 reason TEXT NOT NULL CHECK (reason ~ '^[a-z][a-z0-9_]{0,39}$'),
 "balanceAfter" INTEGER NOT NULL CHECK ("balanceAfter" >= 0),
 -- Only on the daily grant: the US Eastern calendar day it was for.
 "grantDay" TEXT CHECK ("grantDay" ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'),
 -- The caller's ID for a spend or a win, so a retry is applied once.
 "requestKey" TEXT CHECK (length("requestKey") BETWEEN 1 AND 100),
 "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
 CHECK (("grantDay" IS NOT NULL) = (reason = 'daily_grant'))
);
-- One daily grant per player per Eastern day, however many joins race for it.
-- (Rows without a day or a key are not compared: NULLs never collide.)
CREATE UNIQUE INDEX "token_ledger_userId_grantDay_key" ON token_ledger("userId", "grantDay");
CREATE UNIQUE INDEX "token_ledger_userId_requestKey_key" ON token_ledger("userId", "requestKey");
CREATE INDEX "token_ledger_userId_createdAt_idx" ON token_ledger("userId", "createdAt");
