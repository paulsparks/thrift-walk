import type { ProceduresOptions } from "@zenstackhq/orm";

import type { SchemaType } from "~/zenstack/schema";

import { type Client, identity, type Tx } from "../market/procedures";
import { fail, MarketError, text } from "../market/validation";
import { randomUUID } from "node:crypto";

// Tokens are play money. A player is given DAILY_GRANT of them the first time
// they join the game each day, and can win or lose them in the casino. They
// cannot be bought, sold or cashed out, and one player cannot hand them to
// another (though at the casino's poker table what one player wins the
// others lost): the only ways a balance changes are the functions in this
// file.
//
// Each player has a balance (what they can spend) and a lifetime total (what
// they have been given or have won, which spending never lowers). Every change
// also adds a row to the ledger (TokenLedgerEntry), which is never edited.
//
// A casino bet is also remembered as open (CasinoBet) from the moment its
// tokens are taken until the game server settles it: pays it as a win, closes
// it as a loss or refunds it. The game server holds a round's bets in memory
// only, so the open bets are what lets a round that never finished (the game
// server stopped or was restarted) be refunded when it next starts. Those
// rows are deleted as bets are settled; the ledger keeps the history.
//
// Casino winnings count towards the lifetime total only up to
// CASINO_DAILY_EARN_CAP tokens per player per day. Past that a win is still
// paid in full; it just adds nothing more to the lifetime total that day.
//
// Like the market procedures, these run on the internal client after the HTTP
// adapter (serverOperation in ../market/service.ts) has authenticated the game
// server. Never expose them through the generic model API.

/** Tokens given the first time a player joins the game each day. */
export const DAILY_GRANT = 10;
/** The most one spend or win can move. */
export const MAX_TOKEN_AMOUNT = 1_000_000;
// Balances are 32-bit integer columns.
const MAX_BALANCE = 2_147_483_647;
/**
 * The most that casino winnings add to a player's lifetime total in one day
 * (a calendar day in US Eastern time, like the daily grant). The lifetime
 * total feeds a player's level, and this keeps a lucky or a long day at the
 * tables from deciding it. Winnings past the cap are still paid to the
 * balance in full. The daily grant is not counted against it.
 */
export const CASINO_DAILY_EARN_CAP = 20;

// Why a balance changed, as recorded in the ledger. They are stored as text,
// so adding one here needs no migration. "daily_grant" is written only by
// the daily grant and cannot be requested.
/** Reasons the game server may give for taking tokens. */
export const DEBIT_REASONS = ["casino_bet"] as const;
/**
 * Reasons the game server may give for adding tokens, and whether the tokens
 * count towards the lifetime total unless the request says otherwise. A
 * refund returns a player's own tokens, so it earns them nothing.
 * `dailyEarnCap` is the most that credits with this reason add to a player's
 * lifetime total in one Eastern day; without it there is no limit.
 */
export const CREDIT_REASONS: Record<
    "casino_win" | "casino_refund",
    { earns: boolean; dailyEarnCap?: number }
> = {
    casino_win: { earns: true, dailyEarnCap: CASINO_DAILY_EARN_CAP },
    casino_refund: { earns: false },
};

const easternDate = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/New_York",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
});
/**
 * The calendar day in US Eastern time ("2026-12-09") that an instant falls
 * on. The daily grant is counted by this day, so it resets at midnight in New
 * York, in winter and in summer time alike.
 */
export function easternDay(at: Date): string {
    const parts = Object.fromEntries(
        easternDate.formatToParts(at).map((part) => [part.type, part.value]),
    );
    return `${parts.year}-${parts.month}-${parts.day}`;
}

// Midnight in New York as an instant, for a day given as "2026-12-09".
// Midnight there is 04:00 UTC in summer time and 05:00 UTC in winter time
// (the clocks change at 2 a.m., never at midnight), so it is whichever of
// the two falls on that day.
function easternMidnight(day: string): Date {
    const summer = new Date(`${day}T04:00:00Z`);
    return easternDay(summer) === day ? summer : new Date(`${day}T05:00:00Z`);
}
/**
 * The Eastern day an instant falls on, as the instants it starts and ends
 * (`end` is the next day's midnight, so the day is start <= t < end). A day
 * is 23 or 25 hours long when the clocks change.
 */
export function easternDayBounds(at: Date): { start: Date; end: Date } {
    const day = easternDay(at);
    const [year, month, date] = day.split("-").map(Number);
    // The calendar date after `day`; Date.UTC carries month and year ends.
    const next = new Date(Date.UTC(year, month - 1, date + 1))
        .toISOString()
        .slice(0, 10);
    return { start: easternMidnight(day), end: easternMidnight(next) };
}

/** A whole number of tokens from 1 to MAX_TOKEN_AMOUNT. */
export function tokenAmount(value: unknown): number {
    if (
        typeof value !== "number" ||
        !Number.isInteger(value) ||
        value < 1 ||
        value > MAX_TOKEN_AMOUNT
    )
        fail(
            422,
            "INVALID_AMOUNT",
            `Token amounts are whole numbers from 1 to ${MAX_TOKEN_AMOUNT}.`,
        );
    return value;
}

// A refund's request key is its bet's with this on the end, so a bet is
// refunded once however often it is asked for.
const REFUND_SUFFIX = ":refund";
/** The longest request key a bet may have: its refund's key must fit too. */
export const MAX_BET_KEY = 100 - REFUND_SUFFIX.length;

/** The game server's name for the spin a bet rides on. */
export function casinoRound(value: unknown): string {
    return text(value, "Round", 100);
}

const RUN = /^[0-9a-f]{16}$/;

/**
 * The ID a game server gives itself each time it starts. It names every round
 * "<game>-<run>-<rest>", so a round says which run it belongs to. An ID begins
 * with the time of the start, so the older of two runs sorts first.
 */
export function casinoRun(value: unknown): string {
    if (typeof value !== "string" || !RUN.test(value))
        fail(422, "INVALID_INPUT", "A run is 16 hexadecimal digits.");
    return value;
}
/** Rounds named before runs had IDs count as older than any run. */
const isOlder = (round: string, run: string) => {
    const [, its = ""] = round.split("-");
    return !RUN.test(its) || its < run;
};

/** A bet's request key, short enough that its refund can be recorded. */
export function betKey(value: unknown): string {
    return text(value, "Request ID", MAX_BET_KEY);
}

/** How much of `amount` counts towards the lifetime total: 0 to all of it. */
export function tokenEarned(value: unknown, amount: number): number {
    if (
        typeof value !== "number" ||
        !Number.isInteger(value) ||
        value < 0 ||
        value > amount
    )
        fail(
            422,
            "INVALID_AMOUNT",
            "Earned tokens are a whole number from 0 to the amount added.",
        );
    return value;
}

// Takes the player's account row for the rest of the transaction (creating it
// if this is their first time), so everything that changes one player's
// tokens happens one at a time. Returns the balance as it now stands.
async function lockAccount(tx: Tx, userId: string) {
    await tx.$qb
        .insertInto("TokenAccount")
        .values({ userId })
        .onConflict((oc) => oc.column("userId").doNothing())
        .execute();
    return tx.$qb
        .selectFrom("TokenAccount")
        .select(["balance", "lifetimeEarned"])
        .where("userId", "=", userId)
        .forUpdate()
        .executeTakeFirstOrThrow();
}

// Changes a balance and records why. `amount` is negative to take tokens.
// The caller holds the account (lockAccount).
async function record(
    tx: Tx,
    userId: string,
    entry: {
        amount: number;
        earned: number;
        reason: string;
        grantDay?: string;
        requestKey?: string;
        // Left out, the database's clock is used.
        createdAt?: Date;
    },
) {
    const account = await tx.$qb
        .updateTable("TokenAccount")
        .set((eb) => ({
            balance: eb("balance", "+", entry.amount),
            lifetimeEarned: eb("lifetimeEarned", "+", entry.earned),
            updatedAt: eb.fn<string>("now", []),
        }))
        .where("userId", "=", userId)
        // A balance never goes below zero. (The table refuses it as well.)
        .where("balance", ">=", -entry.amount)
        .returning(["balance", "lifetimeEarned"])
        .executeTakeFirst();
    if (!account) fail(409, "INSUFFICIENT_TOKENS", "Not enough tokens.");
    await tx.tokenLedgerEntry.create({
        data: {
            id: randomUUID(),
            userId,
            ...entry,
            balanceAfter: account.balance,
        },
    });
    return account;
}

/**
 * Gives a player the day's free tokens unless they have already had them.
 * `granted` is how many were added just now: DAILY_GRANT or 0.
 *
 * Safe to call any number of times at once: the calls take turns on the
 * player's account, and the ledger allows one daily grant per player per day.
 */
export async function grantDaily(tx: Tx, userId: string, now = new Date()) {
    const day = easternDay(now);
    const account = await lockAccount(tx, userId);
    const already = await tx.tokenLedgerEntry.findUnique({
        where: { userId_grantDay: { userId, grantDay: day } },
        select: { id: true },
    });
    if (already) return { ...account, granted: 0, day };
    const after = await record(tx, userId, {
        amount: DAILY_GRANT,
        earned: DAILY_GRANT,
        reason: "daily_grant",
        grantDay: day,
    });
    return { ...after, granted: DAILY_GRANT, day };
}

// A spend (negative amount) or a win, applied once per requestKey: asking
// again with the same key returns the balance without changing it.
//
// `bets.open` names the round a spend is a bet on: the bet is recorded as
// open along with it. `bets.settle` names the round a win is for: the
// player's open bets in that round are settled along with it, and there must
// be some, so a round is never paid twice or paid after it was refunded.
// Neither happens on a replay, which changes nothing at all.
//
// `earnCap` limits how much credits with this entry's reason add to the
// lifetime total in one Eastern day (the day `earnCap.now` falls on). What
// the entry asks to count as earned is cut down to what is left of the day's
// allowance, possibly to nothing; the amount itself is always added in full.
// The player's account is held while the day's total is read and the entry
// is written, so wins arriving together cannot each take the same allowance.
async function change(
    tx: Tx,
    userId: string,
    entry: {
        amount: number;
        earned: number;
        reason: string;
        requestKey: string;
    },
    bets: { open?: string; settle?: string } = {},
    earnCap?: { cap: number; now: Date },
) {
    const requestKey = text(entry.requestKey, "Request ID", 100);
    const account = await lockAccount(tx, userId);
    const before = await tx.tokenLedgerEntry.findUnique({
        where: { userId_requestKey: { userId, requestKey } },
        select: { amount: true, earned: true, reason: true },
    });
    if (before) {
        // The same request must ask for the same thing. Under a daily cap
        // the ledger holds what was counted, which may be less than what was
        // asked for (and the request is not kept), so there a retry is
        // recognised by having asked for at least as much.
        const sameEarned = earnCap
            ? before.earned <= entry.earned
            : before.earned === entry.earned;
        if (
            before.amount !== entry.amount ||
            !sameEarned ||
            before.reason !== entry.reason
        )
            fail(
                409,
                "REQUEST_REUSED",
                "Request ID was already used for different data.",
            );
        return { ...account, amount: entry.amount, replayed: true };
    }
    // A bet the game server has already called off (casinoVoid found nothing
    // to give back) must not be taken now. The account is held, and the void
    // held it too while it wrote its marker, so the marker is seen here.
    if (
        entry.amount < 0 &&
        (await tx.casinoVoidMarker.findUnique({
            where: { userId_requestKey: { userId, requestKey } },
            select: { userId: true },
        }))
    )
        fail(409, "BET_VOIDED", "That bet was called off before it was taken.");
    if (earnCap) {
        const { start, end } = easternDayBounds(earnCap.now);
        const today = await tx.tokenLedgerEntry.aggregate({
            where: {
                userId,
                createdAt: { gte: start, lt: end },
                reason: entry.reason,
            },
            _sum: { earned: true },
        });
        const left = Math.max(0, earnCap.cap - (today._sum.earned ?? 0));
        entry = { ...entry, earned: Math.min(entry.earned, left) };
    }
    if (
        account.balance + entry.amount > MAX_BALANCE ||
        account.lifetimeEarned + entry.earned > MAX_BALANCE
    )
        fail(409, "TOKEN_LIMIT", "That is more tokens than can be held.");
    if (bets.settle !== undefined) {
        const settled = await tx.casinoBet.deleteMany({
            where: { userId, round: bets.settle },
        });
        if (settled.count === 0)
            fail(409, "BET_NOT_OPEN", "That bet has already been settled.");
    }
    const after = await record(tx, userId, {
        ...entry,
        requestKey,
        // The time the day's allowance was worked out for, so the entry is
        // counted on that same day by the wins that follow.
        ...(earnCap ? { createdAt: earnCap.now } : {}),
    });
    if (bets.open !== undefined)
        await tx.casinoBet.create({
            data: {
                userId,
                requestKey,
                amount: -entry.amount,
                round: bets.open,
            },
        });
    return { ...after, amount: entry.amount, replayed: false };
}

/**
 * Adds tokens to a player: a win or a refund, applied once per requestKey.
 * `earned` is how much of the amount is asked to count towards their lifetime
 * total. For a reason with a daily cap (casino winnings) no more of it counts
 * than is left of the day's allowance, `now` deciding which day that is.
 * With a `round`, the player's open bets on that round are settled as well,
 * and there must be some.
 */
export async function creditTokens(
    tx: Tx,
    userId: string,
    entry: {
        amount: number;
        earned: number;
        reason: keyof typeof CREDIT_REASONS;
        requestKey: string;
        round?: string;
    },
    now = new Date(),
) {
    const { round, ...credit } = entry;
    const cap = CREDIT_REASONS[entry.reason].dailyEarnCap;
    return change(
        tx,
        userId,
        credit,
        { settle: round },
        cap === undefined ? undefined : { cap, now },
    );
}

// Gives a player back the stake of each of these open bets and settles them.
// The caller holds the account (lockAccount) and has just read the bets, so
// they are still open. Returns the account as it now stands.
async function refundBets(
    tx: Tx,
    userId: string,
    bets: { requestKey: string; amount: number }[],
) {
    let account = await lockAccount(tx, userId);
    for (const bet of bets) {
        account = await change(tx, userId, {
            amount: bet.amount,
            earned: 0,
            reason: "casino_refund",
            requestKey: bet.requestKey + REFUND_SUFFIX,
        });
        await tx.casinoBet.delete({
            where: {
                userId_requestKey: { userId, requestKey: bet.requestKey },
            },
        });
    }
    return {
        balance: account.balance,
        lifetimeEarned: account.lifetimeEarned,
    };
}

/** The most seats one hand can settle; the poker table has five. */
const MAX_HAND_SEATS = 10;

type HandSeat = {
    userId: string;
    round: string;
    amount: number;
    earned: number;
    chips: number;
    newRound?: string;
};

// One seat of a hand, checked. See casinoHand.
function handSeat(value: unknown): HandSeat {
    if (!value || typeof value !== "object" || Array.isArray(value))
        fail(422, "INVALID_INPUT", "Each seat is an object.");
    const seat = value as Record<string, unknown>;
    const amount = seat.amount === 0 ? 0 : tokenAmount(seat.amount);
    const chips = seat.chips === 0 ? 0 : tokenAmount(seat.chips);
    // Chips are only ever bought with what the same seat is paid here, so
    // settling a hand can never take tokens from a balance.
    if (chips > amount)
        fail(422, "INVALID_AMOUNT", "A seat cannot keep more than it is paid.");
    const round = casinoRound(seat.round);
    const newRound = chips > 0 ? casinoRound(seat.newRound) : undefined;
    if (newRound === round)
        fail(422, "INVALID_INPUT", "The chips kept need a round of their own.");
    return {
        userId: text(seat.playerId, "Player ID"),
        round,
        amount,
        earned: tokenEarned(seat.earned, amount),
        chips,
        newRound,
    };
}

/**
 * Settles a whole poker hand: every seat whose chips changed, or none of
 * them. A game server that stops at any moment therefore leaves open either
 * everyone's chips from before the hand or everyone's from after it, and
 * refunding them (casinoRefund) neither makes nor loses tokens.
 *
 * For each seat, the player's open bets on `round` are settled for `amount`
 * tokens (0 closes them as lost), of which `earned` are asked to count
 * towards the lifetime total, as in tokenCredit. Then `chips` of those tokens
 * (0 for a player who has got up) are taken again as an open bet on
 * `newRound`. The player's session is not asked for: they were at the table,
 * and only what they have just been paid is taken.
 *
 * Applied once per `requestId`, which the ledger's keys are made from.
 *
 * Not a ZenStack procedure: serverOperation (../market/service.ts) calls it
 * on the internal client once it has authenticated the game server.
 */
export async function casinoHand(
    client: Client,
    args: { requestId: unknown; seats: unknown },
    now = new Date(),
) {
    const requestId = text(args.requestId, "Request ID", 80);
    const winKey = `${requestId}:win`;
    const chipsKey = betKey(`${requestId}:chips`);
    if (
        !Array.isArray(args.seats) ||
        args.seats.length < 1 ||
        args.seats.length > MAX_HAND_SEATS
    )
        fail(422, "INVALID_INPUT", `A hand has 1 to ${MAX_HAND_SEATS} seats.`);
    // Accounts are always taken in the same order, so that two hands at once
    // wait for each other rather than deadlock.
    const seats = args.seats
        .map(handSeat)
        .sort((a, b) => (a.userId < b.userId ? -1 : 1));
    const ids = seats.map((seat) => seat.userId);
    if (new Set(ids).size !== ids.length)
        fail(422, "INVALID_INPUT", "A player has one seat in a hand.");
    return client.$transaction(async (tx) => {
        const found = await tx.user.count({ where: { id: { in: ids } } });
        if (found !== ids.length) fail(404, "NOT_FOUND", "Player not found.");
        const players = [];
        // How the seats that are paid went: all are new, or all replays.
        const paid = { fresh: 0, replayed: 0 };
        let notOpen = 0;
        for (const {
            userId,
            round,
            amount,
            earned,
            chips,
            newRound,
        } of seats) {
            let account = await lockAccount(tx, userId);
            if (amount > 0) {
                const win = await creditTokens(
                    tx,
                    userId,
                    {
                        amount,
                        earned,
                        reason: "casino_win",
                        requestKey: winKey,
                        round,
                    },
                    now,
                );
                paid[win.replayed ? "replayed" : "fresh"]++;
                account = win;
            } else {
                const closed = await tx.casinoBet.deleteMany({
                    where: { userId, round },
                });
                if (closed.count === 0) notOpen++;
            }
            if (chips > 0)
                account = await change(
                    tx,
                    userId,
                    {
                        amount: -chips,
                        earned: 0,
                        reason: "casino_bet",
                        requestKey: chipsKey,
                    },
                    { open: newRound },
                );
            players.push({
                playerId: userId,
                balance: account.balance,
                lifetimeEarned: account.lifetimeEarned,
            });
        }
        if (paid.fresh > 0 && paid.replayed > 0)
            fail(
                409,
                "REQUEST_REUSED",
                "Request ID was already used for different data.",
            );
        // A losing seat leaves nothing in the ledger, so a repeated request
        // is known by the seats that were paid. If this is the first time,
        // a loser whose bet is gone was refunded: the winners must not be
        // paid with it. (A hand that pays nobody makes no tokens either way.)
        if (paid.fresh > 0 && notOpen > 0)
            fail(409, "BET_NOT_OPEN", "That bet has already been settled.");
        return { players, replayed: paid.replayed > 0 };
    });
}

/** A player's tokens. Someone who has never had any has none. */
export async function tokenBalance(client: Client, userId: string) {
    const account = await client.tokenAccount.findUnique({
        where: { userId: text(userId, "Player ID") },
        select: { balance: true, lifetimeEarned: true },
    });
    return account ?? { balance: 0, lifetimeEarned: 0 };
}

export const tokenProcedures = {
    // A player has just entered the mall: gives them the day's free tokens if
    // they have not had them yet, and says what they now hold.
    tokenJoin: async ({ client, args }) =>
        client.$transaction(async (tx) =>
            grantDaily(tx, await identity(tx, args.sessionId)),
        ),
    tokenBalance: async ({ client, args }) => tokenBalance(client, args.userId),
    // Takes tokens from a player who is in the game (their session must be
    // live), or fails with INSUFFICIENT_TOKENS and changes nothing. With a
    // `round`, the tokens are a bet on that round, remembered as open until
    // the game server settles it.
    tokenDebit: async ({ client, args }) => {
        const amount = tokenAmount(args.amount);
        if (!(DEBIT_REASONS as readonly string[]).includes(args.reason))
            fail(422, "INVALID_REASON", "Unknown reason for taking tokens.");
        const open = args.round == null ? undefined : casinoRound(args.round);
        // An open bet's refund is recorded under a longer key, which must fit.
        if (open !== undefined) betKey(args.requestKey);
        return client.$transaction(async (tx) =>
            change(
                tx,
                await identity(tx, args.sessionId),
                {
                    amount: -amount,
                    earned: 0,
                    reason: args.reason,
                    requestKey: args.requestKey,
                },
                { open },
            ),
        );
    },
    // Adds tokens to a player, who may have left the game since (a win is
    // still theirs). `earned` is how much of it counts towards their lifetime
    // total: all of it for a win unless the caller says otherwise, and for
    // casino winnings no more than is left of the day's allowance
    // (CASINO_DAILY_EARN_CAP). The amount is added in full either way. With a
    // `round`, this is what the player's bets on that round came to: it
    // settles them, and fails with BET_NOT_OPEN if they have none open there.
    tokenCredit: async ({ client, args }) => {
        const amount = tokenAmount(args.amount);
        const reason = Object.hasOwn(CREDIT_REASONS, args.reason)
            ? (args.reason as keyof typeof CREDIT_REASONS)
            : fail(422, "INVALID_REASON", "Unknown reason for adding tokens.");
        const earned = tokenEarned(
            args.earned ?? (CREDIT_REASONS[reason].earns ? amount : 0),
            amount,
        );
        // A refund is the player's own tokens: it never counts as earned.
        if (!CREDIT_REASONS[reason].earns && earned !== 0)
            fail(
                422,
                "INVALID_AMOUNT",
                "Tokens given back are not earned: send earned 0 or leave it out.",
            );
        const userId = text(args.userId, "Player ID");
        const settle = args.round == null ? undefined : casinoRound(args.round);
        return client.$transaction(async (tx) => {
            const player = await tx.user.findUnique({
                where: { id: userId },
                select: { id: true },
            });
            if (!player) fail(404, "NOT_FOUND", "Player not found.");
            return creditTokens(tx, userId, {
                amount,
                earned,
                reason,
                requestKey: args.requestKey,
                round: settle,
            });
        });
    },
    // Calls one bet off: if it is open, the player gets its tokens back.
    // `refunded` is how many that was, 0 when there is no such open bet
    // (it was never taken, or has been settled). The game server asks this
    // when it could not learn whether a bet's tokens were taken. With no open
    // bet, the key is marked as called off (CasinoVoidMarker): a debit with it
    // that arrives later is refused with BET_VOIDED rather than taken.
    casinoVoid: async ({ client, args }) => {
        const userId = text(args.userId, "Player ID");
        const requestKey = betKey(args.requestKey);
        const where = { userId_requestKey: { userId, requestKey } };
        return client.$transaction(async (tx) => {
            const player = await tx.user.findUnique({
                where: { id: userId },
                select: { id: true },
            });
            if (!player) fail(404, "NOT_FOUND", "Player not found.");
            // Take the account before looking for the bet, so a debit that
            // already holds it (its bet not yet committed) is waited for and
            // its bet given back. A debit still on its way (not yet holding
            // the account) finds the marker written below and is refused, so
            // "nothing to give back" stays true. The account is created if
            // need be (balance 0), so that even a player's first debit takes
            // turns with this.
            const account = await lockAccount(tx, userId);
            const bet = await tx.casinoBet.findUnique({ where });
            if (!bet) {
                await tx.$qb
                    .insertInto("CasinoVoidMarker")
                    .values({ userId, requestKey })
                    .onConflict((oc) =>
                        oc.columns(["userId", "requestKey"]).doNothing(),
                    )
                    .execute();
                return {
                    refunded: 0,
                    balance: account.balance,
                    lifetimeEarned: account.lifetimeEarned,
                };
            }
            return {
                refunded: bet.amount,
                ...(await refundBets(tx, userId, [bet])),
            };
        });
    },
    // Settles every bet still open in a round as lost: the tokens stay
    // taken. The game server calls this once the round's winners are paid.
    casinoClose: async ({ client, args }) => {
        const closed = await client.casinoBet.deleteMany({
            where: { round: casinoRound(args.round) },
        });
        return { closed: closed.count };
    },
    // Gives back every open bet in a round that will not be played out, or,
    // with no round, every open bet there is. The game server asks for them
    // all when it starts: it has no rounds under way yet, so any bet still
    // open was left by a game server that stopped in the middle of a round.
    // That request can be held up on the way and arrive once players are
    // betting again, even those of the next game server. So it says which `run`
    // it is from, and only the bets of older runs are given back. (A named
    // round is refunded whoever asks: `run` makes no difference to it.)
    //
    // Players are taken one at a time, in a fixed order, each in a transaction
    // of their own that holds their account. Two calls at once therefore take
    // turns on each player, and the second finds nothing left to refund.
    //
    // A player whose refund is refused keeps their open bets and is listed in
    // `failed`; the others still get theirs. Any other error (the database is
    // away) ends the call, and the game server asks again.
    casinoRefund: async ({ client, args }) => {
        const round = args?.round == null ? undefined : casinoRound(args.round);
        const run = args?.run == null ? undefined : casinoRun(args.run);
        const leftOver = (bet: { round: string }) =>
            round !== undefined || run === undefined || isOlder(bet.round, run);
        const open = await client.casinoBet.findMany({
            where: { round },
            select: { userId: true, round: true },
            distinct: ["userId", "round"],
            orderBy: { userId: "asc" },
        });
        const players = new Set(open.filter(leftOver).map((bet) => bet.userId));
        const refunded = [];
        const failed: { playerId: string; code: string }[] = [];
        let count = 0;
        for (const userId of players) {
            const result = await client
                .$transaction(async (tx) => {
                    await lockAccount(tx, userId);
                    const bets = (
                        await tx.casinoBet.findMany({
                            where: { userId, round },
                            select: {
                                requestKey: true,
                                amount: true,
                                round: true,
                            },
                            orderBy: { createdAt: "asc" },
                        })
                    ).filter(leftOver);
                    if (bets.length === 0) return null;
                    return {
                        playerId: userId,
                        amount: bets.reduce((sum, bet) => sum + bet.amount, 0),
                        bets: bets.length,
                        ...(await refundBets(tx, userId, bets)),
                    };
                })
                .catch((e: unknown) => {
                    if (!(e instanceof MarketError)) throw e;
                    console.error(
                        `Casino: could not refund the open bets of player ${userId}: ${e.code}`,
                    );
                    failed.push({ playerId: userId, code: e.code });
                    return null;
                });
            if (!result) continue;
            const { bets, ...player } = result;
            count += bets;
            refunded.push(player);
        }
        return { bets: count, refunded, failed };
    },
} satisfies Partial<ProceduresOptions<SchemaType>>;
