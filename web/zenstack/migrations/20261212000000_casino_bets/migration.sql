-- Casino bets the game server has taken tokens for and not yet settled.
-- The game server keeps a round's bets in memory, so if it stops in the middle
-- of a round it forgets them. A row here is written with the bet's debit and
-- deleted when the bet is settled (paid as a win, closed as a loss, or
-- refunded); whatever is left when the game server next starts is refunded.

-- "requestKey" is the request key of the bet's debit in token_ledger, and
-- "round" the game server's name for the spin the bet rides on.
CREATE TABLE casino_bet (
 "userId" TEXT NOT NULL REFERENCES "user"(id) ON DELETE CASCADE ON UPDATE CASCADE,
 "requestKey" TEXT NOT NULL CHECK (length("requestKey") BETWEEN 1 AND 100),
 amount INTEGER NOT NULL CHECK (amount > 0),
 round TEXT NOT NULL CHECK (length(round) BETWEEN 1 AND 100),
 "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY ("userId", "requestKey")
);
CREATE INDEX "casino_bet_round_idx" ON casino_bet(round);
CREATE INDEX "casino_bet_userId_round_idx" ON casino_bet("userId", round);
