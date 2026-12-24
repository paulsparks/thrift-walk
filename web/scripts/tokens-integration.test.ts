import { NextRequest } from "next/server";
import { Pool } from "pg";

import { GAME_PROTOCOL } from "@/lib/market/validation";
import {
    CASINO_DAILY_EARN_CAP,
    DAILY_GRANT,
    easternDay,
    easternDayBounds,
    MAX_TOKEN_AMOUNT,
} from "@/lib/tokens/procedures";

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";

// Run ONLY against a disposable Postgres server (see README): the test makes
// its own database there and drops it. Never the development database.
const origin = "http://localhost:3000";
const secret = "integration-test-server-secret-32-characters";
process.env.GAME_SERVER_SECRET = secret;
const serverRequest = () =>
    new Request(`${origin}/api/market/server/token-join`, {
        method: "POST",
        headers: {
            authorization: `Bearer ${secret}`,
            "x-thrift-protocol": String(GAME_PROTOCOL),
        },
    });
async function rejects(
    fn: () => Promise<unknown>,
    status: number,
    code?: string,
) {
    await assert.rejects(fn, (e: unknown) => {
        const error = e as { status: number; code: string };
        return error.status === status && (!code || error.code === code);
    });
}
const utc = (iso: string) => new Date(`${iso}Z`);

test("the Eastern day changes at midnight in New York, summer and winter", () => {
    // Winter (EST, UTC-5) and summer (EDT, UTC-4).
    assert.equal(easternDay(utc("2026-12-09T04:59:59")), "2026-12-08");
    assert.equal(easternDay(utc("2026-12-09T05:00:00")), "2026-12-09");
    assert.equal(easternDay(utc("2026-07-01T03:59:59")), "2026-06-30");
    assert.equal(easternDay(utc("2026-07-01T04:00:00")), "2026-07-01");
    // Clocks go forward on 8 March 2026: that day is 23 hours long.
    assert.equal(easternDay(utc("2026-03-08T04:59:59")), "2026-03-07");
    assert.equal(easternDay(utc("2026-03-08T05:00:00")), "2026-03-08");
    assert.equal(easternDay(utc("2026-03-09T03:59:59")), "2026-03-08");
    assert.equal(easternDay(utc("2026-03-09T04:00:00")), "2026-03-09");
    // Clocks go back on 1 November 2026: that day is 25 hours long.
    assert.equal(easternDay(utc("2026-11-01T03:59:59")), "2026-10-31");
    assert.equal(easternDay(utc("2026-11-01T04:00:00")), "2026-11-01");
    assert.equal(easternDay(utc("2026-11-02T04:59:59")), "2026-11-01");
    assert.equal(easternDay(utc("2026-11-02T05:00:00")), "2026-11-02");
    // The year turns over five hours after it does in UTC.
    assert.equal(easternDay(utc("2027-01-01T04:59:59")), "2026-12-31");
    assert.equal(easternDay(utc("2027-01-01T05:00:00")), "2027-01-01");
});

test("an Eastern day runs from midnight to midnight in New York", () => {
    const bounds = (iso: string) => {
        const { start, end } = easternDayBounds(utc(iso));
        return [start.toISOString(), end.toISOString()];
    };
    // Winter (EST) and summer (EDT).
    assert.deepEqual(bounds("2026-12-09T15:00:00"), [
        "2026-12-09T05:00:00.000Z",
        "2026-12-10T05:00:00.000Z",
    ]);
    assert.deepEqual(bounds("2026-07-01T03:59:59"), [
        "2026-06-30T04:00:00.000Z",
        "2026-07-01T04:00:00.000Z",
    ]);
    // The first and the last instant of a day belong to it.
    assert.deepEqual(bounds("2026-07-01T04:00:00"), [
        "2026-07-01T04:00:00.000Z",
        "2026-07-02T04:00:00.000Z",
    ]);
    assert.deepEqual(bounds("2026-07-02T03:59:59.999"), [
        "2026-07-01T04:00:00.000Z",
        "2026-07-02T04:00:00.000Z",
    ]);
    // Clocks go forward on 8 March 2026 (23 hours) and back on 1 November
    // 2026 (25 hours).
    assert.deepEqual(bounds("2026-03-08T12:00:00"), [
        "2026-03-08T05:00:00.000Z",
        "2026-03-09T04:00:00.000Z",
    ]);
    assert.deepEqual(bounds("2026-11-01T12:00:00"), [
        "2026-11-01T04:00:00.000Z",
        "2026-11-02T05:00:00.000Z",
    ]);
    // The last day of a month and of a year.
    assert.deepEqual(bounds("2026-05-01T03:00:00"), [
        "2026-04-30T04:00:00.000Z",
        "2026-05-01T04:00:00.000Z",
    ]);
    assert.deepEqual(bounds("2027-01-01T04:59:59"), [
        "2026-12-31T05:00:00.000Z",
        "2027-01-01T05:00:00.000Z",
    ]);
    // Every instant falls inside its own day, hour by hour through a year.
    for (
        let at = utc("2026-01-01T00:30:00").getTime();
        at < utc("2027-01-02T00:00:00").getTime();
        at += 3_600_000
    ) {
        const { start, end } = easternDayBounds(new Date(at));
        const day = easternDay(new Date(at));
        assert.ok(start.getTime() <= at && at < end.getTime());
        assert.equal(easternDay(start), day);
        assert.equal(easternDay(new Date(end.getTime() - 1)), day);
        assert.notEqual(easternDay(new Date(start.getTime() - 1)), day);
        assert.notEqual(easternDay(end), day);
    }
});

test("tokens: daily grant, spending, winning and races", async (t) => {
    assert.match(
        process.env.DATABASE_URL || "",
        /:554\d\d\//,
        "Use a disposable test Postgres server on a 554xx port",
    );
    const databaseName = `tokens_test_${randomUUID().replaceAll("-", "")}`;
    const admin = new Pool({ connectionString: process.env.DATABASE_URL });
    await admin.query(`CREATE DATABASE "${databaseName}"`);
    // The server's own zone must not matter: the app pins its sessions to UTC
    // and works the Eastern day out itself.
    await admin.query(
        `ALTER DATABASE "${databaseName}" SET timezone TO 'Asia/Tokyo'`,
    );
    const url = new URL(process.env.DATABASE_URL as string);
    url.pathname = `/${databaseName}`;
    process.env.DATABASE_URL = url.href;
    // Separate driver access, for migrations and for checking the tables.
    const pool = new Pool({ connectionString: process.env.DATABASE_URL });
    const { db, dbWithAuth } = await import("@/lib/db");
    const { auth } = await import("@/lib/auth");
    const { serverOperation } = await import("@/lib/market/service");
    const { creditTokens, grantDaily } = await import(
        "@/lib/tokens/procedures"
    );
    const { getTokenSummary } = await import("@/lib/tokens/summary");
    const { getProfileData } = await import("@/lib/profile");
    // What the profile page shows, loaded as the signed-in player.
    const profile = (userId: string) =>
        getProfileData(dbWithAuth.$setAuth({ id: userId }), userId);
    const profileTokens = async (userId: string) =>
        (await profile(userId)).tokenBalance;
    t.after(async () => {
        await db.$disconnect();
        await pool.end();
        await admin.query(`DROP DATABASE "${databaseName}"`);
        await admin.end();
    });
    for (const name of (await readdir("zenstack/migrations"))
        .filter((n) => /^\d/.test(n))
        .sort())
        await pool.query(
            await readFile(`zenstack/migrations/${name}/migration.sql`, "utf8"),
        );

    const users = [];
    for (const name of ["Alice", "Bob", "Cy", "Dee"]) {
        const r = await auth.api.signUpEmail({
            body: {
                name,
                email: `${name.toLowerCase()}@example.test`,
                password: "TestPassword123!",
            },
            asResponse: true,
        });
        assert.equal(r.status, 200, await r.clone().text());
        const cookie = r.headers
            .getSetCookie()
            .map((h) => h.split(";")[0])
            .join("; ");
        const s = await auth.api.getSession({
            headers: new Headers({ cookie }),
        });
        assert.ok(s);
        users.push({ cookie, id: s.user.id, sessionId: s.session.id });
    }
    const [a, b, c, d] = users;
    // Cy stays unapproved.
    await db.user.updateMany({
        where: { id: { in: [a.id, b.id, d.id] } },
        data: { approved: true },
    });

    const grant = (userId: string, at: string) =>
        db.$transaction((tx) => grantDaily(tx, userId, utc(at)));
    const ledger = async (userId: string) =>
        (
            await pool.query(
                `SELECT amount, earned, reason, "balanceAfter", "grantDay", "requestKey"
                 FROM token_ledger WHERE "userId"=$1 ORDER BY "createdAt", "balanceAfter"`,
                [userId],
            )
        ).rows;
    // What the ledger adds up to must be what the account says.
    const consistent = async (userId: string) => {
        const sums = (
            await pool.query(
                `SELECT coalesce(sum(amount),0)::int AS balance, coalesce(sum(earned),0)::int AS earned
                 FROM token_ledger WHERE "userId"=$1`,
                [userId],
            )
        ).rows[0];
        assert.deepEqual(await getTokenSummary(userId), {
            balance: sums.balance,
            lifetimeEarned: sums.earned,
        });
    };
    // The game server's calls, as its HTTP requests reach the service.
    type Held = { balance: number; lifetimeEarned: number };
    type Joined = Held & { granted: number; day: string };
    type Changed = Held & { amount: number; replayed: boolean };
    const join = (sessionId: string) =>
        serverOperation(serverRequest(), "token-join", {
            sessionId,
        }) as Promise<Joined>;
    const debit = (sessionId: string, amount: unknown, extra = {}) =>
        serverOperation(serverRequest(), "token-debit", {
            sessionId,
            amount,
            reason: "casino_bet",
            requestId: randomUUID(),
            ...extra,
        }) as Promise<Changed>;
    const credit = (playerId: string, amount: unknown, extra = {}) =>
        serverOperation(serverRequest(), "token-credit", {
            playerId,
            amount,
            reason: "casino_win",
            requestId: randomUUID(),
            ...extra,
        }) as Promise<Changed>;

    // Casino bets the backend is holding open, oldest first.
    type Voided = Held & { refunded: number };
    type Refunds = {
        bets: number;
        refunded: (Held & { playerId: string; amount: number })[];
        failed: { playerId: string; code: string }[];
    };
    const openBets = async () =>
        (
            await pool.query(
                `SELECT "userId", "requestKey", amount, round FROM casino_bet
                 ORDER BY "createdAt", "requestKey"`,
            )
        ).rows;
    const voidBet = (playerId: string, requestId: unknown) =>
        serverOperation(serverRequest(), "casino-void", {
            playerId,
            requestId,
        }) as Promise<Voided>;
    const closeRound = (round: unknown) =>
        serverOperation(serverRequest(), "casino-close", {
            round,
        }) as Promise<{ closed: number }>;
    const refundBets = (body: Record<string, unknown> = {}) =>
        serverOperation(
            serverRequest(),
            "casino-refund",
            body,
        ) as Promise<Refunds>;
    const refundOlder = (run: unknown) =>
        serverOperation(serverRequest(), "casino-refund-older", {
            run,
        }) as Promise<Refunds>;
    // The ledger's refunds of one bet: there must never be two.
    const refundsOf = async (userId: string, requestId: string) =>
        (
            await pool.query(
                `SELECT amount, earned, reason FROM token_ledger
                 WHERE "userId"=$1 AND "requestKey"=$2`,
                [userId, `${requestId}:refund`],
            )
        ).rows;

    await t.test("a player who has never joined has no tokens", async () => {
        assert.deepEqual(await getTokenSummary(a.id), {
            balance: 0,
            lifetimeEarned: 0,
        });
        assert.equal(await profileTokens(a.id), 0);
        assert.deepEqual(
            await serverOperation(serverRequest(), "token-balance", {
                playerId: a.id,
            }),
            { balance: 0, lifetimeEarned: 0 },
        );
        // Looking does not create anything.
        assert.equal(
            (await pool.query("SELECT 1 FROM token_account")).rowCount,
            0,
        );
    });

    await t.test("the grant lands once per Eastern day", async () => {
        // 9 December 2026, 10:00 in New York.
        assert.deepEqual(await grant(a.id, "2026-12-09T15:00:00"), {
            balance: DAILY_GRANT,
            lifetimeEarned: DAILY_GRANT,
            granted: DAILY_GRANT,
            day: "2026-12-09",
        });
        assert.equal(await profileTokens(a.id), DAILY_GRANT);
        // Again that afternoon, and one second before midnight in New York
        // (already 10 December in UTC).
        for (const at of ["2026-12-09T20:00:00", "2026-12-10T04:59:59"])
            assert.deepEqual(await grant(a.id, at), {
                balance: DAILY_GRANT,
                lifetimeEarned: DAILY_GRANT,
                granted: 0,
                day: "2026-12-09",
            });
        // Midnight in New York: a new day, and what was unspent carries over.
        assert.deepEqual(await grant(a.id, "2026-12-10T05:00:00"), {
            balance: 2 * DAILY_GRANT,
            lifetimeEarned: 2 * DAILY_GRANT,
            granted: DAILY_GRANT,
            day: "2026-12-10",
        });
        assert.deepEqual(await ledger(a.id), [
            {
                amount: 10,
                earned: 10,
                reason: "daily_grant",
                balanceAfter: 10,
                grantDay: "2026-12-09",
                requestKey: null,
            },
            {
                amount: 10,
                earned: 10,
                reason: "daily_grant",
                balanceAfter: 20,
                grantDay: "2026-12-10",
                requestKey: null,
            },
        ]);
        await consistent(a.id);
    });

    await t.test("the day follows New York's clock changes", async () => {
        const granted = async (at: string) => (await grant(a.id, at)).granted;
        // Clocks go back on 1 November 2026, so that day lasts 25 hours:
        // from 04:00 UTC to 05:00 UTC the next day.
        assert.equal(await granted("2026-11-01T04:00:00"), DAILY_GRANT);
        // 24.5 hours later it is 23:30 on the same day in New York. (At the
        // summer offset this would already count as 2 November.)
        assert.equal(await granted("2026-11-02T04:30:00"), 0);
        assert.equal(await granted("2026-11-02T04:59:59"), 0);
        assert.equal(await granted("2026-11-02T05:00:00"), DAILY_GRANT);
        // Clocks go forward on 8 March 2026, so that day lasts 23 hours.
        assert.equal(await granted("2026-03-08T05:00:00"), DAILY_GRANT);
        assert.equal(await granted("2026-03-09T03:59:59"), 0);
        // 23 hours after the day began, the next one has. (At the winter
        // offset this would still count as 8 March.)
        assert.equal(await granted("2026-03-09T04:00:00"), DAILY_GRANT);
        assert.equal((await getTokenSummary(a.id)).balance, 6 * DAILY_GRANT);
        await consistent(a.id);
    });

    await t.test("joins at the same moment are granted once", async () => {
        // Alice already has an account row.
        const again = await Promise.all(
            Array.from({ length: 8 }, () => grant(a.id, "2026-12-11T15:00:00")),
        );
        assert.deepEqual(again.map((r) => r.granted).sort(), [
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            DAILY_GRANT,
        ]);
        assert.ok(again.every((r) => r.balance === 7 * DAILY_GRANT));
        // Bob has never had tokens: the joins also race to create his account.
        const first = await Promise.all(
            Array.from({ length: 8 }, () => grant(b.id, "2026-12-11T15:00:00")),
        );
        assert.equal(first.filter((r) => r.granted === DAILY_GRANT).length, 1);
        assert.equal(first.filter((r) => r.granted === 0).length, 7);
        assert.deepEqual(await getTokenSummary(b.id), {
            balance: DAILY_GRANT,
            lifetimeEarned: DAILY_GRANT,
        });
        assert.equal((await ledger(b.id)).length, 1);
        // The table itself refuses a second grant for a day, whatever the
        // application does.
        await assert.rejects(
            pool.query(
                `INSERT INTO token_ledger(id,"userId",amount,earned,reason,"balanceAfter","grantDay")
                 VALUES('forged',$1,10,10,'daily_grant',20,'2026-12-11')`,
                [b.id],
            ),
            /token_ledger_userId_grantDay_key/,
        );
        await consistent(a.id);
        await consistent(b.id);
    });

    await t.test(
        "the game server grants on join, and only it can",
        async () => {
            // Dee joins for the first time, in two tabs at once. This uses the
            // real clock, so allow for the test straddling midnight in New York.
            const before = easternDay(new Date());
            const joins = await Promise.all([
                join(d.sessionId),
                join(d.sessionId),
            ]);
            if (easternDay(new Date()) === before) {
                assert.deepEqual(joins.map((r) => r.granted).sort(), [
                    0,
                    DAILY_GRANT,
                ]);
                assert.ok(joins.every((r) => r.balance === DAILY_GRANT));
                assert.ok(joins.every((r) => r.day === before));
                assert.deepEqual(await join(d.sessionId), {
                    balance: DAILY_GRANT,
                    lifetimeEarned: DAILY_GRANT,
                    granted: 0,
                    day: before,
                });
            }
            // A caller without the game server's secret, or on an old protocol.
            const cookieOnly = new Request(origin, {
                method: "POST",
                headers: { cookie: a.cookie, origin },
            });
            const outdated = new Request(origin, {
                method: "POST",
                headers: {
                    authorization: `Bearer ${secret}`,
                    "x-thrift-protocol": String(GAME_PROTOCOL - 1),
                },
            });
            for (const op of [
                "token-join",
                "token-balance",
                "token-debit",
                "token-credit",
                "casino-void",
                "casino-close",
                "casino-refund",
                "casino-refund-older",
                "casino-hand",
            ]) {
                const body = {
                    sessionId: a.sessionId,
                    playerId: a.id,
                    amount: 1,
                    reason: "casino_win",
                    requestId: randomUUID(),
                    round: "round-1",
                };
                await rejects(() => serverOperation(cookieOnly, op, body), 403);
                await rejects(() => serverOperation(outdated, op, body), 426);
            }
            // The same over HTTP, where a client naming a user is refused outright.
            const { POST } = await import("@/app/api/market/[...path]/route");
            const post = (
                path: string[],
                headers: Record<string, string>,
                body: unknown,
            ) =>
                POST(
                    new NextRequest(`${origin}/api/market/${path.join("/")}`, {
                        method: "POST",
                        headers: {
                            "content-type": "application/json",
                            ...headers,
                        },
                        body: JSON.stringify(body),
                    }),
                    { params: Promise.resolve({ path }) },
                );
            const trusted = {
                authorization: `Bearer ${secret}`,
                "x-thrift-protocol": String(GAME_PROTOCOL),
            };
            const win = {
                playerId: a.id,
                amount: 1000,
                reason: "casino_win",
                requestId: randomUUID(),
            };
            assert.equal(
                (
                    await post(
                        ["server", "token-credit"],
                        { cookie: a.cookie, origin },
                        win,
                    )
                ).status,
                403,
            );
            assert.equal(
                (
                    await post(
                        ["token-credit"],
                        { cookie: a.cookie, origin },
                        win,
                    )
                ).status,
                405,
            );
            assert.equal(
                (
                    await post(["server", "token-credit"], trusted, {
                        ...win,
                        userId: a.id,
                    })
                ).status,
                422,
            );
            const viaHttp = await post(["server", "token-balance"], trusted, {
                playerId: a.id,
            });
            assert.equal(viaHttp.status, 200);
            assert.deepEqual(await viaHttp.json(), {
                balance: 7 * DAILY_GRANT,
                lifetimeEarned: 7 * DAILY_GRANT,
            });
            // Nor do the procedures or the tables answer on the generic model API.
            const model = await import("@/app/api/model/[...path]/route");
            for (const path of [
                ["$procs", "tokenCredit"],
                ["$procs", "tokenJoin"],
                ["$procs", "casinoRefund"],
                ["tokenAccount", "findMany"],
                ["tokenLedgerEntry", "findMany"],
                ["casinoBet", "findMany"],
            ]) {
                const response = await model.POST(
                    new NextRequest(`${origin}/api/model/${path.join("/")}`, {
                        method: "POST",
                        headers: {
                            cookie: a.cookie,
                            origin,
                            "content-type": "application/json",
                        },
                        body: JSON.stringify({
                            args: { userId: a.id, amount: 1000 },
                        }),
                    }),
                    { params: Promise.resolve({ path }) },
                );
                assert.equal(response.status, 403);
            }
            const asAlice = dbWithAuth.$setAuth({ id: a.id });
            assert.deepEqual(await asAlice.tokenAccount.findMany(), []);
            assert.deepEqual(await asAlice.tokenLedgerEntry.findMany(), []);
            assert.deepEqual(await asAlice.casinoBet.findMany(), []);
            // A session that has ended, an account awaiting approval, no session.
            await rejects(() => join(c.sessionId), 401);
            await rejects(() => join("no-such-session"), 401);
            await rejects(() => join(""), 422);
            await pool.query(
                `UPDATE session SET "expiresAt" = '2026-01-01' WHERE id=$1`,
                [d.sessionId],
            );
            await rejects(() => join(d.sessionId), 401);
            await rejects(() => debit(d.sessionId, 1), 401);
            assert.deepEqual(await getTokenSummary(c.id), {
                balance: 0,
                lifetimeEarned: 0,
            });
            await consistent(a.id);
        },
    );

    await t.test("spending never takes a balance below zero", async () => {
        // Bob holds 10.
        await rejects(() => debit(b.sessionId, 11), 409, "INSUFFICIENT_TOKENS");
        assert.equal((await ledger(b.id)).length, 1);
        assert.deepEqual(await debit(b.sessionId, 4), {
            balance: 6,
            lifetimeEarned: DAILY_GRANT,
            amount: -4,
            replayed: false,
        });
        // Spending everything is allowed; one more token is not.
        assert.equal((await debit(b.sessionId, 6)).balance, 0);
        await rejects(() => debit(b.sessionId, 1), 409, "INSUFFICIENT_TOKENS");
        assert.deepEqual(await getTokenSummary(b.id), {
            balance: 0,
            // Losing tokens does not lower what was earned.
            lifetimeEarned: DAILY_GRANT,
        });
        // Cy has no account at all, and no approved session either.
        await rejects(() => debit(c.sessionId, 1), 401);
        for (const amount of [
            0,
            -5,
            1.5,
            "5",
            null,
            Number.NaN,
            MAX_TOKEN_AMOUNT + 1,
        ]) {
            await rejects(
                () => debit(b.sessionId, amount),
                422,
                "INVALID_AMOUNT",
            );
            await rejects(() => credit(b.id, amount), 422, "INVALID_AMOUNT");
        }
        for (const reason of ["casino_win", "daily_grant", "gift", ""])
            await rejects(() => debit(b.sessionId, 1, { reason }), 422);
        await rejects(() => debit(b.sessionId, 1, { requestId: "" }), 422);
        // The table refuses a negative balance too.
        await assert.rejects(
            pool.query(
                `UPDATE token_account SET balance = -1 WHERE "userId"=$1`,
                [b.id],
            ),
            /token_account_balance_check/,
        );
        await consistent(b.id);
    });

    await t.test(
        "winnings add to the balance and to what was earned",
        async () => {
            // (These stay under the day's cap on what winnings add to the
            // lifetime total, which has a test of its own below.)
            assert.deepEqual(await credit(b.id, 15), {
                balance: 15,
                lifetimeEarned: DAILY_GRANT + 15,
                amount: 15,
                replayed: false,
            });
            // A win where only part counts as earned (the stake coming back).
            assert.deepEqual(await credit(b.id, 20, { earned: 4 }), {
                balance: 35,
                lifetimeEarned: DAILY_GRANT + 19,
                amount: 20,
                replayed: false,
            });
            // A refund is the player's own tokens: nothing earned.
            assert.deepEqual(
                await credit(b.id, 5, { reason: "casino_refund" }),
                {
                    balance: 40,
                    lifetimeEarned: DAILY_GRANT + 19,
                    amount: 5,
                    replayed: false,
                },
            );
            // ...and asking for it to count is refused, changing nothing.
            await rejects(
                () => credit(b.id, 5, { reason: "casino_refund", earned: 5 }),
                422,
                "INVALID_AMOUNT",
            );
            assert.deepEqual(await getTokenSummary(b.id), {
                balance: 40,
                lifetimeEarned: DAILY_GRANT + 19,
            });
            // A player keeps what they won even if they have left: Dee's session
            // ended above.
            const held = (await getTokenSummary(d.id)).balance;
            assert.equal((await credit(d.id, 3)).balance, held + 3);
            for (const reason of ["casino_bet", "daily_grant", "purchase", ""])
                await rejects(() => credit(b.id, 1, { reason }), 422);
            for (const earned of [-1, 2, 0.5, "1"])
                await rejects(
                    () => credit(b.id, 1, { earned }),
                    422,
                    "INVALID_AMOUNT",
                );
            await rejects(() => credit("no-such-player", 1), 404);
            await rejects(() => credit(b.id, 1, { requestId: "" }), 422);
            // Balances are 32-bit: a win that would not fit is refused cleanly.
            await pool.query(
                `INSERT INTO token_account("userId", balance) VALUES($1, 2147483000)`,
                [c.id],
            );
            await rejects(() => credit(c.id, 1000), 409, "TOKEN_LIMIT");
            await pool.query(`DELETE FROM token_account WHERE "userId"=$1`, [
                c.id,
            ]);
            assert.deepEqual(await getTokenSummary(b.id), {
                balance: 40,
                lifetimeEarned: DAILY_GRANT + 19,
            });
            await consistent(b.id);
            await consistent(d.id);
        },
    );

    await t.test("a repeated request changes the balance once", async () => {
        // Bob holds 40.
        const requestId = randomUUID();
        const bet = () => debit(b.sessionId, 7, { requestId });
        assert.deepEqual(await bet(), {
            balance: 33,
            lifetimeEarned: DAILY_GRANT + 19,
            amount: -7,
            replayed: false,
        });
        // The reply was lost and the game server asks again.
        assert.deepEqual(await bet(), {
            balance: 33,
            lifetimeEarned: DAILY_GRANT + 19,
            amount: -7,
            replayed: true,
        });
        // The same ID for something else is a mistake, not a retry.
        await rejects(
            () => debit(b.sessionId, 8, { requestId }),
            409,
            "REQUEST_REUSED",
        );
        await rejects(
            () => credit(b.id, 7, { requestId }),
            409,
            "REQUEST_REUSED",
        );
        // Another player may use the same ID.
        await grant(a.id, "2026-12-12T15:00:00");
        assert.equal(
            (await debit(a.sessionId, 7, { requestId })).replayed,
            false,
        );
        // The same win sent four times at once.
        const winId = randomUUID();
        const wins = await Promise.all(
            Array.from({ length: 4 }, () =>
                credit(b.id, 20, { requestId: winId }),
            ),
        );
        assert.equal(wins.filter((r) => !r.replayed).length, 1);
        assert.ok(wins.every((r) => r.balance === 53));
        assert.equal((await getTokenSummary(b.id)).balance, 53);
        await consistent(a.id);
        await consistent(b.id);
    });

    await t.test("bets at the same moment cannot overspend", async () => {
        // Bob holds 53: five bets of 20 at once, and only two can be paid.
        const bets = await Promise.allSettled(
            Array.from({ length: 5 }, () => debit(b.sessionId, 20)),
        );
        assert.equal(bets.filter((r) => r.status === "fulfilled").length, 2);
        for (const bet of bets)
            if (bet.status === "rejected")
                assert.equal(bet.reason.code, "INSUFFICIENT_TOKENS");
        assert.equal((await getTokenSummary(b.id)).balance, 13);
        // Bets, a win and a join together: every one is applied in full.
        // (The bets come to 12 of his 13, so they fit in whatever order
        // the five take their turns.)
        const mixed = await Promise.allSettled([
            debit(b.sessionId, 4),
            debit(b.sessionId, 4),
            credit(b.id, 30),
            join(b.sessionId),
            debit(b.sessionId, 4),
        ]);
        assert.ok(mixed.every((r) => r.status === "fulfilled"));
        const joined = (mixed[3] as PromiseFulfilledResult<Joined>).value
            .granted;
        assert.equal(
            (await getTokenSummary(b.id)).balance,
            13 - 12 + 30 + joined,
        );
        const rows = await ledger(b.id);
        assert.ok(rows.every((row) => row.balanceAfter >= 0));
        await consistent(b.id);
    });

    await t.test(
        "the profile's level counts scans and tokens earned, not the balance",
        async () => {
            // Alice has had eight daily grants and lost a bet of 7.
            assert.deepEqual(await getTokenSummary(a.id), {
                balance: 73,
                lifetimeEarned: 80,
            });
            // 80 tokens earned are 160 XP: level 2 is at 100, level 3 at 225.
            const start = {
                level: 2,
                xp: 160,
                xpIntoLevel: 60,
                xpForNextLevel: 125,
                title: "Window Shopper",
            };
            assert.deepEqual((await profile(a.id)).level, start);
            // Someone with no scans and no tokens is level 1. (The profile
            // is read with Cy's own access, whatever their approval.)
            assert.deepEqual((await profile(c.id)).level, {
                level: 1,
                xp: 0,
                xpIntoLevel: 0,
                xpForNextLevel: 100,
                title: "Window Shopper",
            });
            // Losing every token empties the balance and leaves the level.
            assert.equal((await debit(a.sessionId, 73)).balance, 0);
            const broke = await profile(a.id);
            assert.equal(broke.tokenBalance, 0);
            assert.deepEqual(broke.level, start);

            // Only finished scans count, and only the owner's: 100 XP each.
            const bobBefore = (await profile(b.id)).level;
            const scans = await Promise.all(
                (
                    [
                        "Completed",
                        "Completed",
                        "Completed",
                        "Failed",
                        "Cancelled",
                        "Pending",
                        "Processing",
                    ] as const
                ).map((status) =>
                    db.scanJob.create({
                        data: {
                            name: "Level scan",
                            status,
                            imagePaths: [],
                            ownerId: a.id,
                        },
                    }),
                ),
            );
            // 460 XP: level 4 is at 375, level 5 at 550.
            const scanned = await profile(a.id);
            assert.equal(scanned.scanCount, 3);
            assert.deepEqual(scanned.level, {
                level: 4,
                xp: 460,
                xpIntoLevel: 85,
                xpForNextLevel: 175,
                title: "Window Shopper",
            });
            assert.deepEqual((await profile(b.id)).level, bobBefore);

            // 45 more earned lands exactly on level 5's threshold. Casino
            // winnings count for at most CASINO_DAILY_EARN_CAP a day, so the
            // wins are spread over three days long past, leaving today's
            // cap for the casino tests further on.
            let won = 0;
            for (const [day, amount] of [
                ["2025-01-06", 20],
                ["2025-01-07", 20],
                ["2025-01-08", 5],
            ] as const)
                won = (
                    await db.$transaction((tx) =>
                        creditTokens(
                            tx,
                            a.id,
                            {
                                amount,
                                earned: amount,
                                reason: "casino_win",
                                requestKey: randomUUID(),
                            },
                            utc(`${day}T16:00:00`),
                        ),
                    )
                ).lifetimeEarned;
            assert.equal(won, 125);
            const levelFive = {
                level: 5,
                xp: 550,
                xpIntoLevel: 0,
                xpForNextLevel: 200,
                title: "Bargain Hunter",
            };
            assert.deepEqual((await profile(a.id)).level, levelFive);
            // Tokens that are not earned (a stake handed back) add nothing,
            // and betting them all away takes nothing.
            await credit(a.id, 500, { reason: "casino_refund" });
            assert.equal((await profile(a.id)).tokenBalance, 545);
            assert.deepEqual((await profile(a.id)).level, levelFive);
            assert.equal((await debit(a.sessionId, 545)).balance, 0);
            assert.deepEqual((await profile(a.id)).level, levelFive);

            // The level counts every scan ever finished; the 3D scans count
            // beside it is the scans the player has now. Deleting a scan
            // lowers that count and leaves the level alone.
            await db.scanJob.delete({ where: { id: scans[0].id } });
            const oneDeleted = await profile(a.id);
            assert.equal(oneDeleted.scanCount, 2);
            assert.deepEqual(oneDeleted.level, levelFive);
            await db.scanJob.deleteMany({ where: { name: "Level scan" } });
            const allDeleted = await profile(a.id);
            assert.equal(allDeleted.scanCount, 0);
            assert.deepEqual(allDeleted.scans, []);
            assert.deepEqual(allDeleted.level, levelFive);
            await consistent(a.id);
        },
    );

    await t.test(
        "a finished scan counts towards the level once, and for good",
        async () => {
            const { countLifetimeCompletedScans } = await import(
                "@/lib/completed-scans"
            );
            const { XP_PER_SCAN } = await import("@/lib/level");
            const scanRoute = await import("@/app/api/scan/[id]/route");
            const storage = await mkdtemp(
                path.join(tmpdir(), "thrift-level-test-"),
            );
            const oldStorage = process.env.SCAN_STORAGE_DIR;
            process.env.SCAN_STORAGE_DIR = storage;
            // The SQL the Python worker and the Runpod dispatcher run
            // (worker/run_worker.py, worker/scan_jobs.py): they are what
            // finishes a scan, never the web app.
            const claim = async (id: string) =>
                (
                    await pool.query(
                        `UPDATE scan_job SET status = 'Processing', progress = 1, error = NULL, "updatedAt" = now()
                         WHERE id = $1 AND status = 'Pending'`,
                        [id],
                    )
                ).rowCount;
            const complete = async (id: string) =>
                (
                    await pool.query(
                        `UPDATE scan_job SET status = 'Completed', progress = 100, "glbPath" = $2, "updatedAt" = now()
                         WHERE id = $1 AND status = 'Processing'`,
                        [id, `${id}/model.glb`],
                    )
                ).rowCount;
            const fail = (id: string) =>
                pool.query(
                    `UPDATE scan_job SET status = 'Failed', error = 'No model', "updatedAt" = now()
                     WHERE id = $1 AND status = 'Processing'`,
                    [id],
                );
            const upload = () =>
                db.scanJob.create({
                    data: {
                        name: "Lifetime scan",
                        imagePaths: ["a.jpg", "b.jpg"],
                        ownerId: b.id,
                    },
                });
            const remove = (id: string, cookie = b.cookie) =>
                scanRoute.DELETE(
                    new NextRequest(`${origin}/api/scan/${id}`, {
                        method: "DELETE",
                        headers: { cookie, origin },
                    }),
                    { params: Promise.resolve({ id }) },
                );
            const recorded = async (userId: string) =>
                (
                    await pool.query(
                        `SELECT count(*)::int AS n FROM scan_completion WHERE "userId"=$1`,
                        [userId],
                    )
                ).rows[0].n;
            // Bob's XP above where he started, and his 3D scans count.
            const bobStart = (await profile(b.id)).level.xp;
            const bob = async () => {
                const { level, scanCount } = await profile(b.id);
                return { xp: level.xp - bobStart, scanCount };
            };
            const others = await Promise.all(
                [a, c, d].map(async (user) => ({
                    id: user.id,
                    level: (await profile(user.id)).level,
                    recorded: await recorded(user.id),
                })),
            );
            try {
                assert.equal(await recorded(b.id), 0);
                // Waiting and running scans are worth nothing yet.
                const first = await upload();
                assert.deepEqual(await bob(), { xp: 0, scanCount: 0 });
                assert.equal(await claim(first.id), 1);
                await pool.query(
                    `UPDATE scan_job SET progress = 60, "updatedAt" = now() WHERE id = $1`,
                    [first.id],
                );
                assert.deepEqual(await bob(), { xp: 0, scanCount: 0 });
                // Finishing it is: one scan's XP.
                assert.equal(await complete(first.id), 1);
                assert.deepEqual(await bob(), {
                    xp: XP_PER_SCAN,
                    scanCount: 1,
                });

                // A worker that reports the same scan again changes nothing,
                // nor does the dispatcher clearing the photos afterwards.
                assert.equal(await complete(first.id), 0);
                await pool.query(
                    `UPDATE scan_job SET "imagePaths" = '{}' WHERE id = $1 AND status = 'Completed'`,
                    [first.id],
                );
                // Nor does marking it Completed again, by any route: written
                // over, or sent round the whole cycle a second time.
                await pool.query(
                    `UPDATE scan_job SET status = 'Completed', "updatedAt" = now() WHERE id = $1`,
                    [first.id],
                );
                await db.scanJob.update({
                    where: { id: first.id },
                    data: { status: "Completed", progress: 100 },
                });
                await pool.query(
                    `UPDATE scan_job SET status = 'Pending' WHERE id = $1`,
                    [first.id],
                );
                assert.deepEqual(await bob(), {
                    xp: XP_PER_SCAN,
                    scanCount: 0,
                });
                assert.equal(await claim(first.id), 1);
                assert.equal(await complete(first.id), 1);
                assert.deepEqual(await bob(), {
                    xp: XP_PER_SCAN,
                    scanCount: 1,
                });
                assert.equal(await recorded(b.id), 1);

                // Scans that fail or are cancelled never count.
                const failed = await upload();
                assert.equal(await claim(failed.id), 1);
                await fail(failed.id);
                assert.equal(await complete(failed.id), 0);
                const cancelled = await upload();
                assert.equal(
                    (
                        await scanRoute.POST(
                            new NextRequest(
                                `${origin}/api/scan/${cancelled.id}`,
                                {
                                    method: "POST",
                                    headers: { cookie: b.cookie, origin },
                                },
                            ),
                            { params: Promise.resolve({ id: cancelled.id }) },
                        )
                    ).status,
                    204,
                );
                assert.equal(await claim(cancelled.id), 0);
                assert.deepEqual(await bob(), {
                    xp: XP_PER_SCAN,
                    scanCount: 1,
                });

                // Two scans finishing at the same moment both count.
                const pair = await Promise.all([upload(), upload()]);
                for (const scan of pair) assert.equal(await claim(scan.id), 1);
                // The same scan reported twice at once is finished, and
                // counted, once.
                const reports = await Promise.all([
                    complete(pair[0].id),
                    complete(pair[1].id),
                    complete(pair[0].id),
                ]);
                assert.equal(reports.filter((rows) => rows === 1).length, 2);
                assert.deepEqual(await bob(), {
                    xp: 3 * XP_PER_SCAN,
                    scanCount: 3,
                });

                // Deleting scans (as the website does) takes them out of the
                // 3D scans count and Scan History, and leaves the level.
                const before = (await profile(b.id)).level;
                // Someone else's request deletes nothing.
                assert.equal((await remove(first.id, a.cookie)).status, 404);
                assert.equal((await remove(first.id)).status, 204);
                assert.deepEqual(await bob(), {
                    xp: 3 * XP_PER_SCAN,
                    scanCount: 2,
                });
                for (const scan of [...pair, failed, cancelled])
                    assert.equal((await remove(scan.id)).status, 204);
                assert.equal(
                    await db.scanJob.count({ where: { ownerId: b.id } }),
                    0,
                );
                const emptied = await profile(b.id);
                assert.equal(emptied.scanCount, 0);
                assert.deepEqual(emptied.scans, []);
                assert.deepEqual(emptied.level, before);
                assert.equal(await recorded(b.id), 3);
                // A scan made after the others were deleted adds to them.
                const later = await upload();
                assert.equal(await claim(later.id), 1);
                assert.equal(await complete(later.id), 1);
                assert.deepEqual(await bob(), {
                    xp: 4 * XP_PER_SCAN,
                    scanCount: 1,
                });
                assert.equal((await remove(later.id)).status, 204);
                assert.deepEqual(await bob(), {
                    xp: 4 * XP_PER_SCAN,
                    scanCount: 0,
                });

                // None of it touched anyone else.
                for (const other of others) {
                    assert.deepEqual(
                        (await profile(other.id)).level,
                        other.level,
                    );
                    assert.equal(await recorded(other.id), other.recorded);
                }

                // Players can read their own record and nobody else's, and
                // cannot add to it or clear it.
                const asBob = dbWithAuth.$setAuth({ id: b.id });
                const asAlice = dbWithAuth.$setAuth({ id: a.id });
                assert.equal(await countLifetimeCompletedScans(asBob, b.id), 4);
                assert.equal(
                    await countLifetimeCompletedScans(asAlice, b.id),
                    0,
                );
                assert.equal(
                    await countLifetimeCompletedScans(asAlice, a.id),
                    3,
                );
                await assert.rejects(() =>
                    asBob.scanCompletion.create({
                        data: { scanJobId: "made-up", userId: b.id },
                    }),
                );
                await assert.rejects(() =>
                    asBob.scanCompletion.update({
                        where: { scanJobId: later.id },
                        data: { userId: a.id },
                    }),
                );
                await assert.rejects(() =>
                    asBob.scanCompletion.delete({
                        where: { scanJobId: later.id },
                    }),
                );
                assert.equal(
                    (
                        await asBob.scanCompletion.deleteMany({
                            where: { userId: b.id },
                        })
                    ).count,
                    0,
                );
                assert.equal(await recorded(b.id), 4);
                assert.equal(await recorded(a.id), 3);
            } finally {
                if (oldStorage === undefined)
                    delete process.env.SCAN_STORAGE_DIR;
                else process.env.SCAN_STORAGE_DIR = oldStorage;
                await rm(storage, { recursive: true, force: true });
            }
        },
    );

    await t.test(
        "the migration counts the scans that were already finished",
        async () => {
            const migration = "20261213000000_scan_completions";
            const names = (await readdir("zenstack/migrations"))
                .filter((n) => /^\d/.test(n))
                .sort();
            assert.ok(names.includes(migration));
            const sql = (name: string) =>
                readFile(`zenstack/migrations/${name}/migration.sql`, "utf8");
            // A database as it was before the migration, with scans in it.
            const before = `${databaseName}_before`;
            await admin.query(`CREATE DATABASE "${before}"`);
            const beforeUrl = new URL(url.href);
            beforeUrl.pathname = `/${before}`;
            const old = new Pool({
                connectionString: beforeUrl.href,
                options: "-c timezone=UTC",
            });
            try {
                for (const name of names.filter((n) => n < migration))
                    await old.query(await sql(name));
                for (const id of ["ann", "ben", "cat"])
                    await old.query(
                        `INSERT INTO "user" (id, name, email) VALUES ($1, $1, $1 || '@example.test')`,
                        [id],
                    );
                const scan = (
                    id: string,
                    ownerId: string,
                    status: string,
                    updatedAt: string,
                ) =>
                    old.query(
                        `INSERT INTO scan_job (id, name, status, "ownerId", "updatedAt")
                         VALUES ($1, 'Old scan', $2::"ScanStatus", $3, $4)`,
                        [id, status, ownerId, updatedAt],
                    );
                await scan("ann-1", "ann", "Completed", "2026-11-20 10:00:00");
                await scan("ann-2", "ann", "Completed", "2026-11-25 18:30:00");
                await scan("ann-3", "ann", "Failed", "2026-11-26 09:00:00");
                await scan("ann-4", "ann", "Processing", "2026-12-01 09:00:00");
                await scan("ann-5", "ann", "Cancelled", "2026-12-01 09:05:00");
                await scan("ann-6", "ann", "Pending", "2026-12-01 09:10:00");
                await scan("ben-1", "ben", "Completed", "2026-12-02 12:00:00");

                await old.query(await sql(migration));
                assert.deepEqual(
                    (
                        await old.query(
                            `SELECT "scanJobId", "userId", "completedAt"::text
                             FROM scan_completion ORDER BY "scanJobId"`,
                        )
                    ).rows,
                    [
                        {
                            scanJobId: "ann-1",
                            userId: "ann",
                            completedAt: "2026-11-20 10:00:00",
                        },
                        {
                            scanJobId: "ann-2",
                            userId: "ann",
                            completedAt: "2026-11-25 18:30:00",
                        },
                        {
                            scanJobId: "ben-1",
                            userId: "ben",
                            completedAt: "2026-12-02 12:00:00",
                        },
                    ],
                );
                const counts = async () =>
                    (
                        await old.query(
                            `SELECT u.id, count(c."scanJobId")::int AS n FROM "user" u
                             LEFT JOIN scan_completion c ON c."userId" = u.id
                             GROUP BY u.id ORDER BY u.id`,
                        )
                    ).rows.map((row) => `${row.id} ${row.n}`);
                assert.deepEqual(await counts(), ["ann 2", "ben 1", "cat 0"]);

                // From here on the database keeps count: a scan that was
                // running during the upgrade is added when it finishes, and
                // deleting scans counted by the migration takes nothing away.
                await old.query(
                    `UPDATE scan_job SET status = 'Completed', "updatedAt" = now()
                     WHERE id = 'ann-4' AND status = 'Processing'`,
                );
                await old.query(
                    `UPDATE scan_job SET status = 'Completed' WHERE id = 'ann-1'`,
                );
                await old.query(
                    `DELETE FROM scan_job WHERE id IN ('ann-1', 'ann-2', 'ben-1')`,
                );
                assert.deepEqual(await counts(), ["ann 3", "ben 1", "cat 0"]);
                // The new row's time is the moment the scan finished.
                assert.equal(
                    (
                        await old.query(
                            `SELECT count(*)::int AS n FROM scan_completion
                             WHERE "scanJobId" = 'ann-4'
                             AND "completedAt" BETWEEN (now() AT TIME ZONE 'UTC') - interval '1 minute'
                             AND (now() AT TIME ZONE 'UTC')`,
                        )
                    ).rows[0].n,
                    1,
                );
                // The record goes only when the player's account does.
                await old.query(`DELETE FROM "user" WHERE id = 'ann'`);
                assert.deepEqual(await counts(), ["ben 1", "cat 0"]);
            } finally {
                await old.end();
                await admin.query(`DROP DATABASE "${before}"`);
            }
        },
    );

    await t.test(
        "casino winnings count towards the lifetime total up to a daily cap",
        async () => {
            assert.equal(CASINO_DAILY_EARN_CAP, 20);
            // Dee's wins, at chosen times. Unless said otherwise the whole
            // win is asked to count as earned.
            const winAt = (
                at: string,
                amount: number,
                extra: Record<string, unknown> = {},
            ) =>
                db.$transaction((tx) =>
                    creditTokens(
                        tx,
                        d.id,
                        {
                            amount,
                            earned: amount,
                            reason: "casino_win",
                            requestKey: randomUUID(),
                            ...extra,
                        },
                        utc(at),
                    ),
                );
            const counted = async (requestKey: string) =>
                (
                    await pool.query(
                        `SELECT amount, earned FROM token_ledger
                         WHERE "userId"=$1 AND "requestKey"=$2`,
                        [d.id, requestKey],
                    )
                ).rows;
            const start = await getTokenSummary(d.id);
            let balance = start.balance;
            let earned = start.lifetimeEarned;
            const held = () => ({ balance, lifetimeEarned: earned });
            // What Dee should hold once `paid` more tokens have arrived, of
            // which `counts` were added to her lifetime total.
            const after = (paid: number, counts: number) => {
                balance += paid;
                earned += counts;
                return held();
            };
            // 15 June 2026, noon in New York (16:00 UTC). Wins under the cap
            // count as asked: in full, or only the part above the stake.
            assert.deepEqual(await winAt("2026-06-15T16:00:00", 12), {
                ...after(12, 12),
                amount: 12,
                replayed: false,
            });
            assert.deepEqual(
                await winAt("2026-06-15T16:05:00", 5, { earned: 2 }),
                {
                    ...after(5, 2),
                    amount: 5,
                    replayed: false,
                },
            );
            // 14 of the day's 20 are used. A win of 10 is paid in full, and
            // only 6 of it counts.
            const straddling = randomUUID();
            const straddle = (at: string, extra = {}) =>
                winAt(at, 10, { requestKey: straddling, ...extra });
            assert.deepEqual(await straddle("2026-06-15T17:00:00"), {
                ...after(10, 6),
                amount: 10,
                replayed: false,
            });
            assert.deepEqual(await counted(straddling), [
                { amount: 10, earned: 6 },
            ]);
            // After that, wins still pay and count for nothing more.
            const past = randomUUID();
            assert.deepEqual(
                await winAt("2026-06-15T18:00:00", 7, { requestKey: past }),
                {
                    ...after(7, 0),
                    amount: 7,
                    replayed: false,
                },
            );
            assert.deepEqual(await counted(past), [{ amount: 7, earned: 0 }]);
            assert.equal(earned, start.lifetimeEarned + CASINO_DAILY_EARN_CAP);
            // The cut-down win asked for again (its reply was lost): answered
            // without changing anything, that day or the next, when it would
            // otherwise have counted in full.
            for (const at of ["2026-06-15T19:00:00", "2026-06-16T19:00:00"])
                assert.deepEqual(await straddle(at), {
                    ...held(),
                    amount: 10,
                    replayed: true,
                });
            assert.deepEqual(await counted(straddling), [
                { amount: 10, earned: 6 },
            ]);
            // The same ID for a different win is still a mistake.
            for (const different of [
                { amount: 11, earned: 10 },
                { earned: 5 },
                { reason: "casino_refund", earned: 0 },
            ])
                await rejects(
                    () => straddle("2026-06-15T19:00:00", different),
                    409,
                    "REQUEST_REUSED",
                );
            // The daily grant is not winnings: it counts in full on a day the
            // cap is used up, and takes nothing from the cap on a day it is not.
            assert.deepEqual(
                await db.$transaction((tx) =>
                    grantDaily(tx, d.id, utc("2026-06-15T20:00:00")),
                ),
                {
                    ...after(DAILY_GRANT, DAILY_GRANT),
                    granted: DAILY_GRANT,
                    day: "2026-06-15",
                },
            );
            // A refund earns nothing, capped day or not.
            assert.deepEqual(
                await winAt("2026-06-15T20:30:00", 5, {
                    reason: "casino_refund",
                    earned: 0,
                }),
                {
                    ...after(5, 0),
                    amount: 5,
                    replayed: false,
                },
            );
            // 23:59:59 in New York is already 16 June in UTC: still capped.
            assert.deepEqual(await winAt("2026-06-16T03:59:59", 4), {
                ...after(4, 0),
                amount: 4,
                replayed: false,
            });
            // Midnight in New York: a new day's allowance, all of it.
            await db.$transaction((tx) =>
                grantDaily(tx, d.id, utc("2026-06-16T04:00:00")),
            );
            balance += DAILY_GRANT;
            earned += DAILY_GRANT;
            assert.deepEqual(await winAt("2026-06-16T04:00:00", 20), {
                ...after(20, 20),
                amount: 20,
                replayed: false,
            });
            assert.equal(
                (await winAt("2026-06-16T04:00:01", 1)).lifetimeEarned,
                earned,
            );
            balance += 1;
            // One win larger than the whole allowance.
            assert.deepEqual(await winAt("2026-06-20T16:00:00", 360), {
                ...after(360, CASINO_DAILY_EARN_CAP),
                amount: 360,
                replayed: false,
            });
            // The day the clocks go back lasts 25 hours (04:00 UTC on
            // 1 November 2026 to 05:00 UTC on the 2nd), and the cap with it.
            assert.deepEqual(await getTokenSummary(d.id), held());
            assert.equal(
                (await winAt("2026-11-01T04:00:00", 20)).lifetimeEarned,
                after(20, 20).lifetimeEarned,
            );
            // 23:30 that evening, 24.5 hours in.
            assert.equal(
                (await winAt("2026-11-02T04:30:00", 5)).lifetimeEarned,
                after(5, 0).lifetimeEarned,
            );
            assert.equal(
                (await winAt("2026-11-02T05:00:00", 5)).lifetimeEarned,
                after(5, 5).lifetimeEarned,
            );
            // The day they go forward lasts 23 (05:00 UTC on 8 March 2026
            // to 04:00 UTC on the 9th).
            assert.equal(
                (await winAt("2026-03-08T05:00:00", 20)).lifetimeEarned,
                after(20, 20).lifetimeEarned,
            );
            assert.equal(
                (await winAt("2026-03-09T03:59:59", 5)).lifetimeEarned,
                after(5, 0).lifetimeEarned,
            );
            assert.equal(
                (await winAt("2026-03-09T04:00:00", 5)).lifetimeEarned,
                after(5, 5).lifetimeEarned,
            );
            assert.deepEqual(await getTokenSummary(d.id), held());
            // Eight wins of 5 at the same moment on a fresh day: all are
            // paid, and together they count for the cap and no more.
            const raced = await Promise.all(
                Array.from({ length: 8 }, () =>
                    winAt("2026-07-04T16:00:00", 5),
                ),
            );
            assert.ok(raced.every((r) => !r.replayed && r.amount === 5));
            assert.deepEqual(await getTokenSummary(d.id), {
                ...after(40, CASINO_DAILY_EARN_CAP),
            });
            assert.deepEqual(
                (
                    await pool.query(
                        `SELECT earned, count(*)::int AS wins FROM token_ledger
                         WHERE "userId"=$1 AND reason='casino_win'
                           AND "createdAt" >= '2026-07-04 04:00:00'
                           AND "createdAt" < '2026-07-05 04:00:00'
                         GROUP BY earned ORDER BY earned`,
                        [d.id],
                    )
                ).rows,
                [
                    { earned: 0, wins: 4 },
                    { earned: 5, wins: 4 },
                ],
            );
            // The game server's own call, on today's date. Dee won 3 earlier
            // today; Bob's and Alice's winnings are no business of hers.
            const today = easternDay(new Date());
            const won = await credit(d.id, 30);
            const more = await credit(d.id, 5, { earned: 5 });
            if (easternDay(new Date()) === today) {
                assert.deepEqual(won, {
                    ...after(30, CASINO_DAILY_EARN_CAP - 3),
                    amount: 30,
                    replayed: false,
                });
                assert.deepEqual(more, {
                    ...after(5, 0),
                    amount: 5,
                    replayed: false,
                });
            }
            // No day's winnings counted for more than the cap.
            assert.deepEqual(
                (
                    await pool.query(
                        `SELECT 1 FROM token_ledger WHERE reason='casino_win'
                         GROUP BY "userId",
                           (("createdAt" AT TIME ZONE 'UTC') AT TIME ZONE 'America/New_York')::date
                         HAVING sum(earned) > $1`,
                        [CASINO_DAILY_EARN_CAP],
                    )
                ).rows,
                [],
            );
            await consistent(d.id);
        },
    );

    // --- Open casino bets ---
    // One roulette spin that Alice and Bob both bet on, and a later one.
    const spin = `rt-${randomUUID()}`;
    const nextSpin = `rt-${randomUUID()}`;
    const keys = {
        first: randomUUID(),
        second: randomUUID(),
        later: randomUUID(),
        bob: randomUUID(),
    };

    await t.test("a bet is held open from the moment it is paid", async () => {
        // Enough for everything below.
        await credit(a.id, 100, { earned: 0 });
        await credit(b.id, 100, { earned: 0 });
        const before = await getTokenSummary(a.id);
        const bet = () =>
            debit(a.sessionId, 5, { requestId: keys.first, round: spin });
        assert.deepEqual(await bet(), {
            balance: before.balance - 5,
            lifetimeEarned: before.lifetimeEarned,
            amount: -5,
            replayed: false,
        });
        const open = [
            { userId: a.id, requestKey: keys.first, amount: 5, round: spin },
        ];
        assert.deepEqual(await openBets(), open);
        // The reply was lost and the game server asks again: still one bet.
        assert.equal((await bet()).replayed, true);
        assert.deepEqual(await openBets(), open);
        // A bet the player cannot afford is not taken and not held.
        await rejects(
            () => debit(a.sessionId, before.balance, { round: spin }),
            409,
            "INSUFFICIENT_TOKENS",
        );
        // Tokens taken without naming a round are not a held bet.
        await debit(a.sessionId, 1);
        await debit(a.sessionId, 1, { requestId: "k".repeat(100) });
        assert.deepEqual(await openBets(), open);
        // A round needs a name, and a bet's key must leave room for its
        // refund's (":refund" on the end, 100 characters at most).
        for (const round of ["", " ", "r".repeat(101), 7])
            await rejects(() => debit(a.sessionId, 1, { round }), 422);
        await rejects(
            () =>
                debit(a.sessionId, 1, {
                    requestId: "k".repeat(94),
                    round: spin,
                }),
            422,
        );
        assert.equal(
            (
                await debit(a.sessionId, 1, {
                    requestId: "q".repeat(93),
                    round: `long-${randomUUID()}`,
                })
            ).replayed,
            false,
        );
        assert.equal(
            (await voidBet(a.id, "q".repeat(93))).refunded,
            1,
            "the longest key allowed can still be refunded",
        );
        assert.deepEqual(await openBets(), open);
        assert.equal(
            (await getTokenSummary(a.id)).balance,
            before.balance - 5 - 2,
        );
        // The tokens and the open bet go together or not at all: if the bet
        // cannot be recorded, nothing is taken.
        const clash = randomUUID();
        await pool.query(
            `INSERT INTO casino_bet("userId", "requestKey", amount, round)
             VALUES($1, $2, 1, 'elsewhere')`,
            [a.id, clash],
        );
        await assert.rejects(() =>
            debit(a.sessionId, 4, { requestId: clash, round: spin }),
        );
        assert.equal(
            (await getTokenSummary(a.id)).balance,
            before.balance - 5 - 2,
        );
        assert.equal(
            (
                await pool.query(
                    `SELECT 1 FROM token_ledger WHERE "requestKey"=$1`,
                    [clash],
                )
            ).rowCount,
            0,
        );
        await pool.query(`DELETE FROM casino_bet WHERE "requestKey"=$1`, [
            clash,
        ]);
        // The table itself refuses a bet of nothing.
        await assert.rejects(
            pool.query(
                `INSERT INTO casino_bet("userId", "requestKey", amount, round)
                 VALUES($1, 'forged', 0, 'elsewhere')`,
                [a.id],
            ),
            /casino_bet_amount_check/,
        );
        assert.deepEqual(await openBets(), open);
        await consistent(a.id);
    });

    await t.test(
        "a win settles the player's bets on that round, once",
        async () => {
            await debit(a.sessionId, 3, {
                requestId: keys.second,
                round: spin,
            });
            await debit(a.sessionId, 2, {
                requestId: keys.later,
                round: nextSpin,
            });
            await debit(b.sessionId, 4, { requestId: keys.bob, round: spin });
            assert.equal((await openBets()).length, 4);
            const before = await getTokenSummary(a.id);
            const bobBefore = await getTokenSummary(b.id);
            // Alice staked 8 on the spin and it came to 16: 8 of it is earned.
            const winId = randomUUID();
            const win = () =>
                credit(a.id, 16, {
                    earned: 8,
                    round: spin,
                    requestId: winId,
                });
            assert.deepEqual(await win(), {
                balance: before.balance + 16,
                lifetimeEarned: before.lifetimeEarned + 8,
                amount: 16,
                replayed: false,
            });
            // Her bet on the later spin and Bob's on this one are still open.
            const left = [
                {
                    userId: a.id,
                    requestKey: keys.later,
                    amount: 2,
                    round: nextSpin,
                },
                { userId: b.id, requestKey: keys.bob, amount: 4, round: spin },
            ];
            assert.deepEqual(await openBets(), left);
            // The reply was lost: asking again is answered, not refused.
            assert.equal((await win()).replayed, true);
            // But the spin cannot be paid a second time.
            await rejects(
                () => credit(a.id, 16, { earned: 8, round: spin }),
                409,
                "BET_NOT_OPEN",
            );
            // Nor can someone who did not bet on it be paid for it.
            const deeBefore = await getTokenSummary(d.id);
            await rejects(
                () => credit(d.id, 36, { round: spin }),
                409,
                "BET_NOT_OPEN",
            );
            assert.deepEqual(await getTokenSummary(d.id), deeBefore);
            for (const round of ["", "r".repeat(101), 7])
                await rejects(() => credit(a.id, 1, { round }), 422);
            assert.deepEqual(await getTokenSummary(a.id), {
                balance: before.balance + 16,
                lifetimeEarned: before.lifetimeEarned + 8,
            });
            assert.deepEqual(await openBets(), left);
            // Bob lost: the round is closed and his tokens stay taken.
            assert.deepEqual(await closeRound(spin), { closed: 1 });
            assert.deepEqual(await closeRound(spin), { closed: 0 });
            assert.deepEqual(await openBets(), [left[0]]);
            assert.deepEqual(await getTokenSummary(b.id), bobBefore);
            await rejects(
                () => credit(b.id, 8, { round: spin }),
                409,
                "BET_NOT_OPEN",
            );
            for (const round of ["", null, undefined, 7])
                await rejects(() => closeRound(round), 422);
            await consistent(a.id);
            await consistent(b.id);
        },
    );

    await t.test("a bet can be called off, once", async () => {
        const before = await getTokenSummary(a.id);
        const round = `sl-${randomUUID()}`;
        const requestId = randomUUID();
        await debit(a.sessionId, 6, { requestId, round });
        assert.deepEqual(await voidBet(a.id, requestId), {
            refunded: 6,
            ...before,
        });
        assert.deepEqual(await refundsOf(a.id, requestId), [
            { amount: 6, earned: 0, reason: "casino_refund" },
        ]);
        assert.deepEqual(await voidBet(a.id, requestId), {
            refunded: 0,
            ...before,
        });
        // The debit arriving again (a late retry) does not reopen the bet,
        // and a win for it is refused.
        assert.equal(
            (await debit(a.sessionId, 6, { requestId, round })).replayed,
            true,
        );
        await rejects(() => credit(a.id, 12, { round }), 409, "BET_NOT_OPEN");
        // A bet that was never taken: nothing to give back. A player with no
        // account is given an empty one (the void holds it while it marks
        // the bet as called off), with nothing in it and nothing recorded.
        assert.deepEqual(await voidBet(a.id, randomUUID()), {
            refunded: 0,
            ...before,
        });
        assert.deepEqual(await voidBet(c.id, randomUUID()), {
            refunded: 0,
            balance: 0,
            lifetimeEarned: 0,
        });
        assert.deepEqual(await ledger(c.id), []);
        assert.deepEqual(await getTokenSummary(c.id), {
            balance: 0,
            lifetimeEarned: 0,
        });
        await rejects(() => voidBet("no-such-player", randomUUID()), 404);
        await rejects(() => voidBet(a.id, ""), 422);
        await rejects(() => voidBet(a.id, "k".repeat(94)), 422);
        // Asked four times at once, a bet is given back once.
        const raced = randomUUID();
        await debit(a.sessionId, 9, { requestId: raced, round });
        const voids = await Promise.all(
            Array.from({ length: 4 }, () => voidBet(a.id, raced)),
        );
        assert.deepEqual(voids.map((r) => r.refunded).sort(), [0, 0, 0, 9]);
        assert.equal((await refundsOf(a.id, raced)).length, 1);
        assert.deepEqual(await getTokenSummary(a.id), before);
        // A debit still being written when the void arrives (it holds the
        // account, its bet not yet committed) is waited for, and its bet is
        // given back rather than reported as never taken.
        const inFlight = randomUUID();
        const writing = await pool.connect();
        try {
            await writing.query("BEGIN");
            const { balance } = (
                await writing.query(
                    `UPDATE token_account SET balance = balance - 4
                     WHERE "userId"=$1 RETURNING balance`,
                    [a.id],
                )
            ).rows[0];
            await writing.query(
                `INSERT INTO token_ledger(id,"userId",amount,reason,"balanceAfter","requestKey","createdAt")
                 VALUES($1,$2,-4,'casino_bet',$3,$4,timezone('utc',now()))`,
                [randomUUID(), a.id, balance, inFlight],
            );
            await writing.query(
                `INSERT INTO casino_bet("userId","requestKey",amount,round,"createdAt")
                 VALUES($1,$2,4,$3,timezone('utc',now()))`,
                [a.id, inFlight, round],
            );
            const pid = (await writing.query("SELECT pg_backend_pid()")).rows[0]
                .pg_backend_pid;
            const voiding = voidBet(a.id, inFlight);
            voiding.catch(() => undefined);
            for (let i = 0; ; i++) {
                const blocked = await pool.query(
                    `SELECT 1 FROM pg_stat_activity
                     WHERE $1 = ANY(pg_blocking_pids(pid))`,
                    [pid],
                );
                if (blocked.rowCount) break;
                assert.ok(i < 200, "The void did not wait for the debit");
                await new Promise((r) => setTimeout(r, 25));
            }
            await writing.query("COMMIT");
            assert.deepEqual(await voiding, { refunded: 4, ...before });
        } finally {
            await writing.query("ROLLBACK").catch(() => undefined);
            writing.release();
        }
        assert.deepEqual(await refundsOf(a.id, inFlight), [
            { amount: 4, earned: 0, reason: "casino_refund" },
        ]);
        assert.deepEqual(await getTokenSummary(a.id), before);
        // Alice's bet on the later spin was not touched by any of this.
        assert.deepEqual(
            (await openBets()).map((bet) => bet.requestKey),
            [keys.later],
        );
        await consistent(a.id);
    });

    await t.test(
        "a bet called off before its debit arrives is never taken",
        async () => {
            // The game server gave up waiting for a debit and called the bet
            // off, while the debit was still on its way (waiting for a
            // connection or behind an earlier lock on the account).
            const before = await getTokenSummary(a.id);
            const round = `sl-${randomUUID()}`;
            const late = randomUUID();
            assert.deepEqual(await voidBet(a.id, late), {
                refunded: 0,
                ...before,
            });
            await rejects(
                () => debit(a.sessionId, 5, { requestId: late, round }),
                409,
                "BET_VOIDED",
            );
            // Not with a different amount or without a round either.
            await rejects(
                () => debit(a.sessionId, 1, { requestId: late }),
                409,
                "BET_VOIDED",
            );
            assert.deepEqual(await getTokenSummary(a.id), before);
            assert.deepEqual(
                (await openBets()).filter((bet) => bet.requestKey === late),
                [],
            );
            assert.equal(
                (await ledger(a.id)).filter((row) => row.requestKey === late)
                    .length,
                0,
            );
            // Calling it off again changes nothing.
            assert.equal((await voidBet(a.id, late)).refunded, 0);
            // The mark is the player's own: another player's key is theirs.
            await credit(b.id, 1, { earned: 0 });
            const bobBefore = await getTokenSummary(b.id);
            assert.equal(
                (await debit(b.sessionId, 1, { requestId: late, round }))
                    .balance,
                bobBefore.balance - 1,
            );
            await closeRound(round);
            // A debit that was taken before the void, and whose bet was
            // settled, is still recognised as taken when it is sent again.
            const settled = randomUUID();
            const lost = `sl-${randomUUID()}`;
            await debit(a.sessionId, 2, { requestId: settled, round: lost });
            await closeRound(lost);
            assert.equal((await voidBet(a.id, settled)).refunded, 0);
            assert.equal(
                (
                    await debit(a.sessionId, 2, {
                        requestId: settled,
                        round: lost,
                    })
                ).replayed,
                true,
            );
            // The cleanup job forgets marks after a day.
            const old = randomUUID();
            await pool.query(
                `INSERT INTO casino_void("userId","requestKey","createdAt")
                 VALUES($1,$2,timezone('utc',now())-interval '25 hours')`,
                [a.id, old],
            );
            const { cleanupMedia } = await import("@/lib/market/media");
            const previousRoot = process.env.MEDIA_ROOT;
            const mediaRoot = await mkdtemp(
                path.join(tmpdir(), "thrift-void-test-"),
            );
            process.env.MEDIA_ROOT = mediaRoot;
            try {
                await cleanupMedia();
            } finally {
                if (previousRoot === undefined) delete process.env.MEDIA_ROOT;
                else process.env.MEDIA_ROOT = previousRoot;
                await rm(mediaRoot, { recursive: true, force: true });
            }
            const marks = (
                await pool.query(
                    `SELECT "requestKey" FROM casino_void WHERE "userId"=$1`,
                    [a.id],
                )
            ).rows.map((row) => row.requestKey);
            assert.ok(!marks.includes(old));
            assert.ok(marks.includes(late));
            await consistent(a.id);
            await consistent(b.id);
        },
    );

    await t.test("a round that is not played out is refunded", async () => {
        const before = await getTokenSummary(a.id);
        const bobBefore = await getTokenSummary(b.id);
        const round = `rt-${randomUUID()}`;
        const aliceKeys = [randomUUID(), randomUUID()];
        const bobKey = randomUUID();
        await debit(a.sessionId, 2, { requestId: aliceKeys[0], round });
        await debit(a.sessionId, 3, { requestId: aliceKeys[1], round });
        await debit(b.sessionId, 4, { requestId: bobKey, round });
        const expected = [
            { playerId: a.id, amount: 5, ...before },
            { playerId: b.id, amount: 4, ...bobBefore },
        ].sort((x, y) => (x.playerId < y.playerId ? -1 : 1));
        assert.deepEqual(await refundBets({ round }), {
            bets: 3,
            refunded: expected,
            failed: [],
        });
        // Every bet has a refund of its own in the ledger, and a refund is
        // the player's own tokens: nothing was earned.
        for (const [userId, requestId, amount] of [
            [a.id, aliceKeys[0], 2],
            [a.id, aliceKeys[1], 3],
            [b.id, bobKey, 4],
        ] as const)
            assert.deepEqual(await refundsOf(userId, requestId), [
                { amount, earned: 0, reason: "casino_refund" },
            ]);
        assert.deepEqual(await getTokenSummary(a.id), before);
        assert.deepEqual(await getTokenSummary(b.id), bobBefore);
        assert.deepEqual(await refundBets({ round }), {
            bets: 0,
            refunded: [],
            failed: [],
        });
        // A round that was refunded cannot be paid as well, or closed.
        await rejects(() => credit(a.id, 10, { round }), 409, "BET_NOT_OPEN");
        assert.deepEqual(await closeRound(round), { closed: 0 });
        // Other rounds were left alone, and "" never means every round.
        assert.deepEqual(
            (await openBets()).map((bet) => bet.requestKey),
            [keys.later],
        );
        for (const bad of ["", " ", "r".repeat(101), 7])
            await rejects(() => refundBets({ round: bad }), 422);
        assert.equal((await openBets()).length, 1);
        await consistent(a.id);
        await consistent(b.id);
    });

    await t.test("a poker hand is settled whole or not at all", async () => {
        type Settled = {
            players: (Held & { playerId: string })[];
            replayed: boolean;
        };
        const settle = (requestId: unknown, seats: unknown) =>
            serverOperation(serverRequest(), "casino-hand", {
                requestId,
                seats,
            }) as Promise<Settled>;
        const kept = await openBets();
        // Dee's session ended in an earlier check: she signs in again.
        const { token } = await auth.api.signInEmail({
            body: { email: "dee@example.test", password: "TestPassword123!" },
        });
        const session = await db.session.findUniqueOrThrow({
            where: { token },
        });
        const dee = { ...d, sessionId: session.id };
        const start = {
            a: await getTokenSummary(a.id),
            b: await getTokenSummary(b.id),
            d: await getTokenSummary(d.id),
        };
        // Tokens to play with, which count as nothing earned.
        for (const player of [a, b, d])
            await credit(player.id, 40, { reason: "casino_refund" });
        const sit = async (player: typeof a, amount: number) => {
            const round = `poker-${randomUUID()}`;
            await debit(player.sessionId, amount, { round });
            return round;
        };
        const open = async () =>
            Object.fromEntries(
                (await openBets())
                    .filter((bet) => bet.round.startsWith("poker-"))
                    .map((bet) => [bet.round, [bet.userId, bet.amount]]),
            );
        const rounds = {
            a: await sit(a, 20),
            b: await sit(b, 20),
            d: await sit(dee, 10),
        };
        // Alice won 28: Bob has 2 of his 20 left, and Dee is out.
        const next = {
            a: `poker-${randomUUID()}`,
            b: `poker-${randomUUID()}`,
        };
        const hand = [
            {
                playerId: d.id,
                round: rounds.d,
                amount: 0,
                earned: 0,
                chips: 0,
            },
            {
                playerId: a.id,
                round: rounds.a,
                amount: 48,
                earned: 0,
                chips: 48,
                newRound: next.a,
            },
            {
                playerId: b.id,
                round: rounds.b,
                amount: 2,
                earned: 0,
                chips: 2,
                newRound: next.b,
            },
        ];
        const before = { open: await open(), a: await ledger(a.id) };
        const unchanged = async () => {
            assert.deepEqual(await open(), before.open);
            assert.deepEqual(await ledger(a.id), before.a);
            for (const player of [a, b, d]) await consistent(player.id);
        };
        const but = (index: number, change: object) =>
            hand.map((seat, i) =>
                i === index ? { ...seat, ...change } : seat,
            );
        // One seat that cannot be settled, whichever it is, and none is.
        for (const [index, change, status, code] of [
            [0, { round: "poker-gone" }, 409, "BET_NOT_OPEN"],
            [1, { round: "poker-gone" }, 409, "BET_NOT_OPEN"],
            [2, { round: "poker-gone" }, 409, "BET_NOT_OPEN"],
            [0, { playerId: "nobody" }, 404, "NOT_FOUND"],
            [0, { playerId: a.id }, 422, "INVALID_INPUT"],
            [2, { chips: 3 }, 422, "INVALID_AMOUNT"],
            [2, { earned: 3 }, 422, "INVALID_AMOUNT"],
            [2, { amount: -1 }, 422, "INVALID_AMOUNT"],
            [2, { amount: MAX_TOKEN_AMOUNT + 1 }, 422, "INVALID_AMOUNT"],
            [2, { newRound: undefined }, 422, undefined],
            [2, { newRound: rounds.b }, 422, "INVALID_INPUT"],
        ] as const) {
            await rejects(
                () => settle(randomUUID(), but(index, change)),
                status,
                code,
            );
            await unchanged();
        }
        for (const seats of [undefined, [], [null], Array(11).fill(hand[0])])
            await rejects(() => settle(randomUUID(), seats), 422);
        for (const bad of [undefined, "", "r".repeat(81)])
            await rejects(() => settle(bad, hand), 422);
        // An account that can hold no more stands in the way of them all.
        await pool.query(
            `UPDATE token_account SET balance = balance + 2147483000 WHERE "userId"=$1`,
            [b.id],
        );
        await rejects(
            () => settle(randomUUID(), but(2, { amount: 700 })),
            409,
            "TOKEN_LIMIT",
        );
        await pool.query(
            `UPDATE token_account SET balance = balance - 2147483000 WHERE "userId"=$1`,
            [b.id],
        );
        await unchanged();
        // The hand, sent twice at once and once more later: done once.
        const requestId = `hand-${randomUUID()}`;
        const twice = await Promise.all([
            settle(requestId, hand),
            settle(requestId, hand),
        ]);
        assert.deepEqual(twice.map((r) => r.replayed).sort(), [false, true]);
        const again = await settle(requestId, hand);
        assert.equal(again.replayed, true);
        assert.deepEqual(await open(), {
            [next.a]: [a.id, 48],
            [next.b]: [b.id, 2],
        });
        for (const [player, summary, spent] of [
            [a, start.a, 20],
            [b, start.b, 20],
            [d, start.d, 10],
        ] as const) {
            const now = {
                balance: summary.balance + 40 - spent,
                lifetimeEarned: summary.lifetimeEarned,
            };
            assert.deepEqual(await getTokenSummary(player.id), now);
            assert.deepEqual(
                again.players.find((p) => p.playerId === player.id),
                { playerId: player.id, ...now },
            );
            await consistent(player.id);
        }
        assert.deepEqual(
            (await ledger(a.id))
                .filter((entry) => entry.requestKey?.startsWith(requestId))
                .map((entry) => [entry.reason, entry.amount, entry.requestKey])
                .sort(),
            [
                ["casino_bet", -48, `${requestId}:chips`],
                ["casino_win", 48, `${requestId}:win`],
            ],
        );
        // The same ID for another hand is refused, and settles nothing.
        await rejects(
            () => settle(requestId, but(1, { amount: 50 })),
            409,
            "REQUEST_REUSED",
        );
        // Hands at the same moment between the same players, named in
        // opposite orders, take turns; two for the same chips cannot both be.
        for (let i = 0; i < 10; i++) {
            const tables = await Promise.all(
                [0, 1].map(async () => [await sit(a, 1), await sit(b, 1)]),
            );
            const hands = tables.map(([mine, theirs], side) => {
                const seats = [
                    { playerId: a.id, round: mine, amount: 2 },
                    { playerId: b.id, round: theirs, amount: 0 },
                ].map((seat) => ({ ...seat, earned: 0, chips: 0 }));
                return side ? seats.reverse() : seats;
            });
            const results = await Promise.allSettled(
                [...hands, ...hands].map((seats) =>
                    settle(randomUUID(), seats),
                ),
            );
            assert.equal(
                results.filter((r) => r.status === "fulfilled").length,
                2,
            );
            for (const result of results)
                if (result.status === "rejected")
                    assert.equal(result.reason.code, "BET_NOT_OPEN");
            // Bob gets his two tokens back for the next time round.
            await credit(b.id, 2, { reason: "casino_refund" });
        }
        // A server that stopped here gives back the chips after the hand,
        // and the hand it was still sending is refused.
        for (const round of Object.values(next)) await refundBets({ round });
        assert.equal(
            (await getTokenSummary(a.id)).balance,
            start.a.balance + 40 - 20 + 48 + 20,
        );
        assert.equal(
            (await getTokenSummary(b.id)).balance,
            start.b.balance + 40 - 20 + 2,
        );
        await rejects(
            () =>
                settle(randomUUID(), [
                    { ...hand[1], round: next.a, newRound: "poker-a" },
                    { ...hand[2], round: next.b, newRound: "poker-b" },
                ]),
            409,
            "BET_NOT_OPEN",
        );
        assert.deepEqual(await openBets(), kept);
        // Winnings count towards the lifetime total up to the day's cap. She
        // may have left by the time she is paid.
        const round = await sit(dee, 5);
        await db.session.delete({ where: { id: dee.sessionId } });
        await settle(randomUUID(), [
            {
                playerId: d.id,
                round,
                amount: 5 + 2 * CASINO_DAILY_EARN_CAP,
                earned: 2 * CASINO_DAILY_EARN_CAP,
                chips: 0,
            },
        ]);
        const capped = (await getTokenSummary(d.id)).lifetimeEarned;
        assert.ok(capped <= start.d.lifetimeEarned + CASINO_DAILY_EARN_CAP);
        for (const player of [a, b, d]) await consistent(player.id);
    });

    await t.test(
        "a game server that starts again gives every open bet back",
        async () => {
            // Alice's bet on the later spin (2) is still open. Since then
            // she has bet on a slot machine and Bob on another roulette spin,
            // and the game server stopped without settling any of them.
            const before = await getTokenSummary(a.id);
            const bobBefore = await getTokenSummary(b.id);
            const slot = randomUUID();
            const bobKey = randomUUID();
            await debit(a.sessionId, 1, {
                requestId: slot,
                round: `sl-${slot}`,
            });
            await debit(b.sessionId, 7, {
                requestId: bobKey,
                round: `rt-${randomUUID()}`,
            });
            assert.equal((await openBets()).length, 3);
            // Two game servers starting at the same moment.
            const results = await Promise.all([refundBets(), refundBets()]);
            assert.equal(results[0].bets + results[1].bets, 3);
            const refunded = results
                .flatMap((r) => r.refunded)
                .sort((x, y) => (x.playerId < y.playerId ? -1 : 1));
            assert.deepEqual(
                refunded,
                [
                    {
                        playerId: a.id,
                        amount: 3,
                        balance: before.balance + 2,
                        lifetimeEarned: before.lifetimeEarned,
                    },
                    { playerId: b.id, amount: 7, ...bobBefore },
                ].sort((x, y) => (x.playerId < y.playerId ? -1 : 1)),
            );
            assert.deepEqual(await openBets(), []);
            for (const [userId, requestId] of [
                [a.id, keys.later],
                [a.id, slot],
                [b.id, bobKey],
            ])
                assert.equal((await refundsOf(userId, requestId)).length, 1);
            assert.deepEqual(await refundBets(), {
                bets: 0,
                refunded: [],
                failed: [],
            });
            assert.deepEqual(await getTokenSummary(a.id), {
                balance: before.balance + 2,
                lifetimeEarned: before.lifetimeEarned,
            });
            assert.deepEqual(await getTokenSummary(b.id), bobBefore);
            // The results the old game server would have sent are refused.
            await rejects(
                () => credit(a.id, 10, { round: `sl-${slot}` }),
                409,
                "BET_NOT_OPEN",
            );
            // The same calls as the game server makes them, over HTTP.
            const { POST } = await import("@/app/api/market/[...path]/route");
            const post = async (op: string, body: unknown) => {
                const response = await POST(
                    new NextRequest(`${origin}/api/market/server/${op}`, {
                        method: "POST",
                        headers: {
                            "content-type": "application/json",
                            authorization: `Bearer ${secret}`,
                            "x-thrift-protocol": String(GAME_PROTOCOL),
                        },
                        body: JSON.stringify(body),
                    }),
                    { params: Promise.resolve({ path: ["server", op] }) },
                );
                return { status: response.status, data: await response.json() };
            };
            const viaHttp = randomUUID();
            const round = `sl-${viaHttp}`;
            const bet = {
                sessionId: a.sessionId,
                amount: 2,
                reason: "casino_bet",
                requestId: viaHttp,
                round,
            };
            assert.equal((await post("token-debit", bet)).status, 200);
            assert.equal((await openBets()).length, 1);
            const paid = await post("token-credit", {
                playerId: a.id,
                amount: 6,
                earned: 4,
                reason: "casino_win",
                requestId: `${viaHttp}:win`,
                round,
            });
            assert.equal(paid.status, 200);
            assert.equal(paid.data.balance, before.balance + 2 - 2 + 6);
            const again = await post("token-credit", {
                playerId: a.id,
                amount: 6,
                earned: 4,
                reason: "casino_win",
                requestId: randomUUID(),
                round,
            });
            assert.equal(again.status, 409);
            assert.equal(again.data.code, "BET_NOT_OPEN");
            assert.deepEqual(await post("casino-close", { round }), {
                status: 200,
                data: { closed: 0 },
            });
            assert.deepEqual(
                await post("casino-void", {
                    playerId: a.id,
                    requestId: viaHttp,
                }),
                {
                    status: 200,
                    data: {
                        refunded: 0,
                        balance: before.balance + 6,
                        lifetimeEarned: before.lifetimeEarned + 4,
                    },
                },
            );
            assert.deepEqual(await post("casino-refund", {}), {
                status: 200,
                data: { bets: 0, refunded: [], failed: [] },
            });
            // A player who is deleted takes their open bets with them.
            await debit(b.sessionId, 1, { round: spin });
            await pool.query(
                `UPDATE casino_bet SET "userId"=$1 WHERE "userId"=$2`,
                [c.id, b.id],
            );
            await pool.query(`DELETE FROM "user" WHERE id=$1`, [c.id]);
            assert.deepEqual(await openBets(), []);
            await consistent(a.id);
            await consistent(b.id);
        },
    );

    // Dee's session was ended above.
    {
        const again = await auth.api.signInEmail({
            body: { email: "dee@example.test", password: "TestPassword123!" },
            asResponse: true,
        });
        assert.equal(again.status, 200);
        d.cookie = again.headers
            .getSetCookie()
            .map((h) => h.split(";")[0])
            .join("; ");
        const s = await auth.api.getSession({
            headers: new Headers({ cookie: d.cookie }),
        });
        assert.ok(s);
        d.sessionId = s.session.id;
    }

    await t.test(
        "a late start-up refund leaves the present run's bets alone",
        async () => {
            // A game server names its rounds "<game>-<run>-<rest>".
            const run = "0123456789abcdef";
            const older = "0123456789abcdee";
            const newer = "0123456789abcdf0";
            const round = (of: string, game = "slot") =>
                `${game}-${of}-${randomUUID()}`;
            const present = round(run);
            const table = round(run, "round");
            const before = {
                a: await getTokenSummary(a.id),
                b: await getTokenSummary(b.id),
            };
            // Alice has a bet left over from an earlier run and one of this
            // run, Bob only one of this run. Dee's round was named by a game
            // server from before runs had names, and only looks like this one.
            const dee = await getTokenSummary(d.id);
            await debit(a.sessionId, 1, { round: round(older) });
            await debit(a.sessionId, 2, { round: present });
            await debit(b.sessionId, 3, { round: table });
            await credit(d.id, 4, { earned: 0 });
            await debit(d.sessionId, 4, { round: `sl-x-${run}` });
            assert.deepEqual(await refundBets({ run }), {
                bets: 2,
                refunded: [
                    {
                        playerId: a.id,
                        amount: 1,
                        balance: before.a.balance - 2,
                        lifetimeEarned: before.a.lifetimeEarned,
                    },
                    {
                        playerId: d.id,
                        amount: 4,
                        ...dee,
                        balance: dee.balance + 4,
                    },
                ].sort((x, y) => (x.playerId < y.playerId ? -1 : 1)),
                failed: [],
            });
            assert.deepEqual(
                (await openBets()).map((bet) => bet.round),
                [present, table],
            );
            assert.equal((await refundBets({ run })).bets, 0);
            // Nor does a request of an older run that arrives this late.
            assert.equal((await refundBets({ run: older })).bets, 0);
            assert.equal((await refundOlder(run)).bets, 0);
            // The bets it left alone are still settled as usual.
            await credit(a.id, 5, { earned: 0, round: present });
            // A round that is named is refunded, whichever run it is from.
            assert.equal((await refundBets({ round: table, run })).bets, 1);
            for (const bad of ["", "x", run.toUpperCase(), `${run}0`, 7, [run]])
                await rejects(() => refundBets({ run: bad }), 422);
            assert.deepEqual(await openBets(), []);
            // The next run gives back what this one leaves. Asked the way an
            // open game server does, it must say which run it is.
            await debit(b.sessionId, 3, { round: round(run) });
            await rejects(() => refundOlder(undefined), 422);
            assert.equal((await refundOlder(newer)).bets, 1);
            assert.equal(
                (await getTokenSummary(a.id)).balance,
                before.a.balance + 3,
            );
            assert.deepEqual(await getTokenSummary(b.id), before.b);
            for (const player of [a, b, d]) await consistent(player.id);
        },
    );

    await t.test(
        "a refund that is refused does not hold up the others",
        async () => {
            const players = [a, b, d].sort((x, y) => (x.id < y.id ? -1 : 1));
            const before: Held[] = [];
            for (const player of players) {
                await credit(player.id, 5, { earned: 0 });
                before.push(await getTokenSummary(player.id));
                await debit(player.sessionId, 2, {
                    round: `sl-${randomUUID()}`,
                });
            }
            // The first cannot hold its own refund: a balance has a limit.
            const [stuck, ...others] = players;
            const setBalance = (balance: number) =>
                pool.query(
                    `UPDATE token_account SET balance=$1 WHERE "userId"=$2`,
                    [balance, stuck.id],
                );
            await setBalance(2_147_483_646);
            const failed = [{ playerId: stuck.id, code: "TOKEN_LIMIT" }];
            assert.deepEqual(await refundBets(), {
                bets: 2,
                refunded: others.map(({ id }, i) => ({
                    playerId: id,
                    amount: 2,
                    ...before[i + 1],
                })),
                failed,
            });
            // Its bet stays open, for when it can be given back.
            assert.deepEqual(await refundBets(), {
                bets: 0,
                refunded: [],
                failed,
            });
            await setBalance(before[0].balance - 2);
            assert.equal((await refundBets()).bets, 1);
            for (const [i, player] of players.entries()) {
                assert.deepEqual(await getTokenSummary(player.id), before[i]);
                await consistent(player.id);
            }
        },
    );

    await t.test("scans are limited to so many a day", async () => {
        const uploads = await import("@/app/api/scan/route");
        const one = await import("@/app/api/scan/[id]/route");
        const { SCAN_MAX_PER_DAY } = await import("@/lib/scan-config");
        const storage = await mkdtemp(path.join(tmpdir(), "thrift-scan-day-"));
        const saved = {
            SCAN_STORAGE_DIR: process.env.SCAN_STORAGE_DIR,
            SCAN_BACKEND: process.env.SCAN_BACKEND,
        };
        process.env.SCAN_STORAGE_DIR = storage;
        // Rows only: nothing is pushed to a Redis queue.
        process.env.SCAN_BACKEND = "runpod";
        // The limit for each minute is not what is tested here.
        const forgetMinute = () =>
            pool.query(`DELETE FROM market_rate WHERE key = $1`, [
                `${d.id}:scan-upload`,
            ]);
        const start = async (photo = "0.jpg") => {
            const form = new FormData();
            for (const name of [photo, "1.jpg", "2.jpg"])
                form.append("photos", new File(["x"], name));
            const answer = await uploads.POST(
                new NextRequest(`${origin}/api/scan`, {
                    method: "POST",
                    headers: { cookie: d.cookie, origin },
                    body: form,
                }),
            );
            return { status: answer.status, data: await answer.json() };
        };
        const remove = async (id: string) => {
            const answer = await one.DELETE(
                new NextRequest(`${origin}/api/scan/${id}`, {
                    method: "DELETE",
                    headers: { cookie: d.cookie, origin },
                }),
                { params: Promise.resolve({ id }) },
            );
            assert.equal(answer.status, 204);
        };
        try {
            // Deleting each scan makes room for the next, but not in the day.
            for (let i = 0; i < SCAN_MAX_PER_DAY; i++) {
                await forgetMinute();
                const { status, data } = await start();
                assert.equal(status, 201, JSON.stringify(data));
                await remove(data.id);
                // An upload that becomes no scan is not counted.
                if (i === 0) assert.equal((await start("0.gif")).status, 400);
            }
            await forgetMinute();
            const refused = await start();
            assert.equal(refused.status, 429);
            assert.match(refused.data.error, /30 scans in 24 hours/);
            // The first of them is a day old: one place, however many ask.
            await pool.query(
                `UPDATE market_rate SET "expiresAt" = timezone('utc', now()) - interval '1 second'
                 WHERE key = (SELECT min(key) FROM market_rate WHERE key LIKE $1)`,
                [`${d.id}:scan-started:%`],
            );
            await forgetMinute();
            const rush = await Promise.all(
                Array.from({ length: 5 }, () => start()),
            );
            assert.deepEqual(
                rush.map(({ status }) => status).sort(),
                [201, 429, 429, 429, 429],
            );
            // Another member has a day of their own.
            assert.equal(
                await db.scanJob.count({ where: { ownerId: d.id } }),
                1,
            );
        } finally {
            for (const [key, value] of Object.entries(saved))
                if (value === undefined) delete process.env[key];
                else process.env[key] = value;
            await rm(storage, { recursive: true, force: true });
            await db.scanJob.deleteMany({ where: { ownerId: d.id } });
        }
    });

    await t.test(
        "the scan addresses refuse other sites, bad ids and crowded forms",
        async () => {
            const uploads = await import("@/app/api/scan/route");
            const one = await import("@/app/api/scan/[id]/route");
            const model = await import("@/app/api/scan/[id]/model/route");
            const { SCAN_MAX_PHOTOS, SCAN_MAX_UPLOADS_PER_MINUTE } =
                await import("@/lib/scan-config");
            const count = () => db.scanJob.count({ where: { ownerId: d.id } });
            const call = async (
                handler: (
                    req: NextRequest,
                    context: { params: Promise<{ id: string }> },
                ) => Promise<Response>,
                method: string,
                id: string,
                from?: string,
            ) => {
                const answer = await handler(
                    new NextRequest(`${origin}/api/scan/x`, {
                        method,
                        headers: {
                            cookie: d.cookie,
                            ...(from ? { origin: from } : {}),
                        },
                    }),
                    { params: Promise.resolve({ id }) },
                );
                const data = answer.status === 204 ? null : await answer.json();
                return { status: answer.status, data };
            };
            const forbidden = {
                status: 403,
                data: { error: "Request origin was rejected." },
            };
            const { id } = await db.scanJob.create({
                data: { name: "Mine", ownerId: d.id, status: "Processing" },
            });
            for (const from of [undefined, "null", "https://evil.example"]) {
                for (const [handler, method] of [
                    [one.POST, "POST"],
                    [one.DELETE, "DELETE"],
                ] as const)
                    assert.deepEqual(
                        await call(handler, method, id, from),
                        forbidden,
                    );
                const answer = await uploads.POST(
                    new NextRequest(`${origin}/api/scan`, {
                        method: "POST",
                        headers: {
                            cookie: d.cookie,
                            ...(from ? { origin: from } : {}),
                        },
                        body: new FormData(),
                    }),
                );
                assert.equal(answer.status, 403);
                assert.deepEqual(await answer.json(), forbidden.data);
            }
            assert.equal(
                (await db.scanJob.findUniqueOrThrow({ where: { id } })).status,
                "Processing",
            );
            // The database cannot even be asked for some ids.
            for (const bad of [
                "\0",
                `${id}\0`,
                "a b",
                "../x",
                "x".repeat(65),
            ]) {
                const missing = { status: 404, data: { error: "Not found" } };
                assert.deepEqual(
                    await call(one.POST, "POST", bad, origin),
                    missing,
                );
                assert.deepEqual(
                    await call(one.DELETE, "DELETE", bad, origin),
                    missing,
                );
                assert.deepEqual(
                    await call(model.GET, "GET", bad, origin),
                    missing,
                );
            }
            assert.equal(
                (await call(one.POST, "POST", id, origin)).status,
                204,
            );
            assert.equal(
                (await call(one.DELETE, "DELETE", id, origin)).status,
                204,
            );

            // Uploads. What is sent is taken in to the end even when it is
            // refused early on, so that the connection stays usable.
            const head = (name: string, extra = "") =>
                `--x\r\nContent-Disposition: form-data; name="${name}"; filename="a.jpg"\r\n${extra}\r\n\r\n`;
            const crowd = Buffer.from(
                `${head("photos").repeat(100_000)}--x--\r\n`,
            );
            const send = async (
                body: Uint8Array | string,
                type = "multipart/form-data; boundary=x",
            ) => {
                let sent = 0;
                const bytes = Buffer.from(body);
                const answer = await uploads.POST(
                    new NextRequest(`${origin}/api/scan`, {
                        method: "POST",
                        headers: {
                            cookie: d.cookie,
                            origin,
                            "content-type": type,
                        },
                        body: new ReadableStream<Uint8Array>(
                            {
                                pull(controller) {
                                    const chunk = bytes.subarray(
                                        sent,
                                        sent + 65536,
                                    );
                                    sent += chunk.length;
                                    if (chunk.length) controller.enqueue(chunk);
                                    else controller.close();
                                },
                            },
                            { highWaterMark: 0 },
                        ),
                        duplex: "half",
                    } as ConstructorParameters<typeof NextRequest>[1]),
                );
                const { error } = await answer.json();
                return { status: answer.status, error, read: sent };
            };
            await pool.query(`DELETE FROM market_rate`);
            const wrong = "Upload between 3 and 20 photos.";
            // The parser takes seconds over some small bodies, and everyone
            // else waits: none of these may get through it.
            let parsed = 0;
            const parse = Request.prototype.formData;
            const parsing = t.mock.method(
                Request.prototype,
                "formData",
                async function (this: Request) {
                    const form = await parse.call(this);
                    parsed++;
                    return form;
                },
            );
            try {
                assert.deepEqual(await send(crowd), {
                    status: 400,
                    error: wrong,
                    read: crowd.length,
                });
                assert.equal(
                    (await send(head("photos", "a: b\r\n".repeat(50_000))))
                        .error,
                    wrong,
                );
                assert.deepEqual(
                    await send(
                        "a=b&".repeat(1000),
                        "application/x-www-form-urlencoded",
                    ),
                    {
                        status: 400,
                        error: "Could not read the upload.",
                        read: 0,
                    },
                );
                assert.equal(parsed, 0);
            } finally {
                parsing.mock.restore();
            }
            // One photo too many is told as such.
            const over = await send(
                `${head("photos").repeat(SCAN_MAX_PHOTOS + 1)}--x--\r\n`,
            );
            assert.equal(over.error, wrong);
            // Whatever came of them, a member's uploads count each minute.
            for (let i = 4; i < SCAN_MAX_UPLOADS_PER_MINUTE; i++)
                assert.equal((await send("--x--\r\n")).status, 400);
            const often = await send("--x--\r\n");
            assert.equal(often.status, 429);
            assert.match(often.error, /Too many requests/);
            assert.equal(await count(), 0);
        },
    );

    await t.test(
        "deleting an account goes on after a deadlock with a bet",
        async () => {
            const user = await db.user.create({
                data: { name: "Eve", email: "eve@example.test" },
            });
            await credit(user.id, 5, { earned: 0 });
            const bet = await pool.connect();
            const media = await mkdtemp(path.join(tmpdir(), "thrift-delete-"));
            try {
                // As settling a bet does: the tokens first, the account next.
                // This side never gives way, so the deletion has to.
                await bet.query("BEGIN; SET LOCAL deadlock_timeout = '60s'");
                await bet.query(
                    `SELECT 1 FROM token_account WHERE "userId"=$1 FOR UPDATE`,
                    [user.id],
                );
                const script = spawn(
                    "node_modules/.bin/tsx",
                    ["scripts/delete-account.ts", "--id", user.id, "--confirm"],
                    { env: { ...process.env, MEDIA_ROOT: media } },
                );
                let output = "";
                for (const stream of [script.stdout, script.stderr])
                    stream.on("data", (chunk) => {
                        output += chunk;
                    });
                const ended = new Promise((resolve) =>
                    script.on("close", resolve),
                );
                const waiting = async () =>
                    (
                        await pool.query(
                            `SELECT 1 FROM pg_stat_activity
                             WHERE datname = current_database() AND wait_event_type = 'Lock'`,
                        )
                    ).rowCount;
                for (let i = 0; i < 300 && !(await waiting()); i++)
                    await new Promise((r) => setTimeout(r, 50));
                assert.equal(await waiting(), 1, output);
                await bet.query(
                    `SELECT 1 FROM "user" WHERE id=$1 FOR KEY SHARE`,
                    [user.id],
                );
                await bet.query("COMMIT");
                assert.equal(await ended, 0, output);
                assert.match(output, /Deleted account/);
                assert.equal(
                    await db.user.count({ where: { id: user.id } }),
                    0,
                );
            } finally {
                bet.release(true);
                await rm(media, { recursive: true, force: true });
            }
        },
    );
});
