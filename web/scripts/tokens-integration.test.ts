import { NextRequest } from "next/server";
import { Pool } from "pg";

import { GAME_PROTOCOL } from "@/lib/market/validation";
import {
    DAILY_GRANT,
    easternDay,
    MAX_TOKEN_AMOUNT,
} from "@/lib/tokens/procedures";

import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readdir, readFile } from "node:fs/promises";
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
    const { grantDaily } = await import("@/lib/tokens/procedures");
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
            ]) {
                const body = {
                    sessionId: a.sessionId,
                    playerId: a.id,
                    amount: 1,
                    reason: "casino_win",
                    requestId: randomUUID(),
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
                ["tokenAccount", "findMany"],
                ["tokenLedgerEntry", "findMany"],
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
            assert.deepEqual(await credit(b.id, 25), {
                balance: 25,
                lifetimeEarned: DAILY_GRANT + 25,
                amount: 25,
                replayed: false,
            });
            // A win where only part counts as earned (the stake coming back).
            assert.deepEqual(await credit(b.id, 10, { earned: 4 }), {
                balance: 35,
                lifetimeEarned: DAILY_GRANT + 29,
                amount: 10,
                replayed: false,
            });
            // A refund is the player's own tokens: nothing earned.
            assert.deepEqual(
                await credit(b.id, 5, { reason: "casino_refund" }),
                {
                    balance: 40,
                    lifetimeEarned: DAILY_GRANT + 29,
                    amount: 5,
                    replayed: false,
                },
            );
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
                lifetimeEarned: DAILY_GRANT + 29,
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
            lifetimeEarned: DAILY_GRANT + 29,
            amount: -7,
            replayed: false,
        });
        // The reply was lost and the game server asks again.
        assert.deepEqual(await bet(), {
            balance: 33,
            lifetimeEarned: DAILY_GRANT + 29,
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
        const mixed = await Promise.allSettled([
            debit(b.sessionId, 5),
            debit(b.sessionId, 5),
            credit(b.id, 30),
            join(b.sessionId),
            debit(b.sessionId, 5),
        ]);
        assert.ok(mixed.every((r) => r.status === "fulfilled"));
        const joined = (mixed[3] as PromiseFulfilledResult<Joined>).value
            .granted;
        assert.equal(
            (await getTokenSummary(b.id)).balance,
            13 - 15 + 30 + joined,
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

            // A win of 45 lands exactly on level 5's threshold.
            assert.equal((await credit(a.id, 45)).lifetimeEarned, 125);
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

            // The level is worked out from the scans the player has now, like
            // the 3D scans count beside it: deleting one takes its XP away.
            await db.scanJob.delete({ where: { id: scans[0].id } });
            assert.deepEqual((await profile(a.id)).level, {
                level: 4,
                xp: 450,
                xpIntoLevel: 75,
                xpForNextLevel: 175,
                title: "Window Shopper",
            });
            await db.scanJob.deleteMany({ where: { name: "Level scan" } });
            assert.deepEqual((await profile(a.id)).level, {
                level: 3,
                xp: 250,
                xpIntoLevel: 25,
                xpForNextLevel: 150,
                title: "Window Shopper",
            });
            await consistent(a.id);
        },
    );
});
