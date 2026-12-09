import type { ProceduresOptions } from "@zenstackhq/orm";

import type { SchemaType } from "~/zenstack/schema";

import { type Client, identity, type Tx } from "../market/procedures";
import { fail, text } from "../market/validation";
import { randomUUID } from "node:crypto";

// Tokens are play money. A player is given DAILY_GRANT of them the first time
// they join the game each day, and can win or lose them in the casino. They
// cannot be bought, sold, cashed out or passed to another player: the only
// ways a balance changes are the functions in this file.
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
// Like the market procedures, these run on the internal client after the HTTP
// adapter (serverOperation in ../market/service.ts) has authenticated the game
// server. Never expose them through the generic model API.

/** Tokens given the first time a player joins the game each day. */
export const DAILY_GRANT = 10;
/** The most one spend or win can move. */
export const MAX_TOKEN_AMOUNT = 1_000_000;
// Balances are 32-bit integer columns.
const MAX_BALANCE = 2_147_483_647;

// Why a balance changed, as recorded in the ledger. They are stored as text,
// so adding one here needs no migration. "daily_grant" is written only by
// the daily grant and cannot be requested.
/** Reasons the game server may give for taking tokens. */
export const DEBIT_REASONS = ["casino_bet"] as const;
/**
 * Reasons the game server may give for adding tokens, and whether the tokens
 * count towards the lifetime total unless the request says otherwise. A
 * refund returns a player's own tokens, so it earns them nothing.
 */
export const CREDIT_REASONS = {
    casino_win: { earns: true },
    casino_refund: { earns: false },
} as const;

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
) {
    const requestKey = text(entry.requestKey, "Request ID", 100);
    const account = await lockAccount(tx, userId);
    const before = await tx.tokenLedgerEntry.findUnique({
        where: { userId_requestKey: { userId, requestKey } },
        select: { amount: true, earned: true, reason: true },
    });
    if (before) {
        if (
            before.amount !== entry.amount ||
            before.earned !== entry.earned ||
            before.reason !== entry.reason
        )
            fail(
                409,
                "REQUEST_REUSED",
                "Request ID was already used for different data.",
            );
        return { ...account, amount: entry.amount, replayed: true };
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
    const after = await record(tx, userId, { ...entry, requestKey });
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
    // total: all of it for a win unless the caller says otherwise. With a
    // `round`, this is what the player's bets on that round came to: it
    // settles them, and fails with BET_NOT_OPEN if they have none open there.
    tokenCredit: async ({ client, args }) => {
        const amount = tokenAmount(args.amount);
        const reason = Object.hasOwn(CREDIT_REASONS, args.reason)
            ? CREDIT_REASONS[args.reason as keyof typeof CREDIT_REASONS]
            : fail(422, "INVALID_REASON", "Unknown reason for adding tokens.");
        const earned = tokenEarned(
            args.earned ?? (reason.earns ? amount : 0),
            amount,
        );
        const userId = text(args.userId, "Player ID");
        const settle = args.round == null ? undefined : casinoRound(args.round);
        return client.$transaction(async (tx) => {
            const player = await tx.user.findUnique({
                where: { id: userId },
                select: { id: true },
            });
            if (!player) fail(404, "NOT_FOUND", "Player not found.");
            return change(
                tx,
                userId,
                {
                    amount,
                    earned,
                    reason: args.reason,
                    requestKey: args.requestKey,
                },
                { settle },
            );
        });
    },
    // Calls one bet off: if it is open, the player gets its tokens back.
    // `refunded` is how many that was, 0 when there is no such open bet
    // (it was never taken, or has been settled). The game server asks this
    // when it could not learn whether a bet's tokens were taken.
    casinoVoid: async ({ client, args }) => {
        const userId = text(args.userId, "Player ID");
        const requestKey = betKey(args.requestKey);
        const where = { userId_requestKey: { userId, requestKey } };
        // Looked up before taking the account, so that asking about a bet
        // which was never made creates nothing.
        if (!(await client.casinoBet.findUnique({ where }))) {
            const player = await client.user.findUnique({
                where: { id: userId },
                select: { id: true },
            });
            if (!player) fail(404, "NOT_FOUND", "Player not found.");
            return { refunded: 0, ...(await tokenBalance(client, userId)) };
        }
        return client.$transaction(async (tx) => {
            const account = await lockAccount(tx, userId);
            // Again now that nothing else can settle it.
            const bet = await tx.casinoBet.findUnique({ where });
            if (!bet)
                return {
                    refunded: 0,
                    balance: account.balance,
                    lifetimeEarned: account.lifetimeEarned,
                };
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
    //
    // Players are taken one at a time, in a fixed order, each in a transaction
    // of their own that holds their account. Two calls at once therefore take
    // turns on each player, and the second finds nothing left to refund.
    casinoRefund: async ({ client, args }) => {
        const round = args?.round == null ? undefined : casinoRound(args.round);
        const players = await client.casinoBet.findMany({
            where: { round },
            select: { userId: true },
            distinct: ["userId"],
            orderBy: { userId: "asc" },
        });
        const refunded = [];
        let count = 0;
        for (const { userId } of players) {
            const result = await client.$transaction(async (tx) => {
                await lockAccount(tx, userId);
                const bets = await tx.casinoBet.findMany({
                    where: { userId, round },
                    select: { requestKey: true, amount: true },
                    orderBy: { createdAt: "asc" },
                });
                if (bets.length === 0) return null;
                return {
                    playerId: userId,
                    amount: bets.reduce((sum, bet) => sum + bet.amount, 0),
                    bets: bets.length,
                    ...(await refundBets(tx, userId, bets)),
                };
            });
            if (!result) continue;
            const { bets, ...player } = result;
            count += bets;
            refunded.push(player);
        }
        return { bets: count, refunded };
    },
} satisfies Partial<ProceduresOptions<SchemaType>>;
