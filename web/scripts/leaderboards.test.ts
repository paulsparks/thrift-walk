import { Pool } from "pg";

import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readdir, readFile } from "node:fs/promises";
import test from "node:test";

// The leaderboards page's boards (src/app/(site)/leaderboards/data.ts): what
// each one counts, who is left off, how ties are ranked and ordered, the
// top-10 cut, and the "your place" line for a viewer below it. Each board is
// checked against hand-worked numbers and against a plain JavaScript
// reference that ranks the same rows the slow way, including with thousands
// of players.
// Run ONLY against a disposable Postgres server (see README): the test makes
// its own database there and drops it. Never the development database.

type Row = {
    rank: number;
    name: string;
    detail?: string;
    count: number;
    you: boolean;
};
type Standing = {
    rank: number;
    tied: boolean;
    count: number;
    name?: string;
    detail?: string;
};
type Board = { rows: Row[]; you: Standing | null };

// Codepoint order, as Postgres compares text in the "C" collation and as
// JavaScript compares plain ASCII strings.
const cmp = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

// A board worked out the slow way: sort by count, then name (case ignored),
// then ID; a rank is one more than the entries with a higher count.
function slowBoard(
    entries: {
        id: string;
        name: string;
        detail?: string;
        count: number;
        mine: boolean;
    }[],
    named: boolean,
): Board {
    const sorted = [...entries].sort(
        (a, b) =>
            b.count - a.count ||
            cmp(a.name.toLowerCase(), b.name.toLowerCase()) ||
            cmp(a.id, b.id),
    );
    const rankOf = (count: number) =>
        1 + sorted.filter((e) => e.count > count).length;
    const top = sorted.slice(0, 10);
    const rows = top.map((e) => ({
        rank: rankOf(e.count),
        name: e.name,
        ...(e.detail === undefined ? {} : { detail: e.detail }),
        count: e.count,
        you: e.mine,
    }));
    const best = top.some((e) => e.mine) ? null : sorted.find((e) => e.mine);
    return {
        rows,
        you: best
            ? {
                  rank: rankOf(best.count),
                  tied: sorted.filter((e) => e.count === best.count).length > 1,
                  count: best.count,
                  ...(named
                      ? {
                            name: best.name,
                            ...(best.detail === undefined
                                ? {}
                                : { detail: best.detail }),
                        }
                      : {}),
              }
            : null,
    };
}

test("leaderboards: counts, exclusions, ties and your place", async (t) => {
    assert.match(
        process.env.DATABASE_URL || "",
        /:554\d\d\//,
        "Use a disposable test Postgres server on a 554xx port",
    );
    const databaseName = `leaderboards_test_${randomUUID().replaceAll("-", "")}`;
    const admin = new Pool({ connectionString: process.env.DATABASE_URL });
    // An English collation, as a server set up for US English has, where
    // names do not sort character by character: the boards must order ties
    // the same on any server. Postgres without ICU gets its default.
    await admin
        .query(
            `CREATE DATABASE "${databaseName}" TEMPLATE template0 LOCALE_PROVIDER icu ICU_LOCALE 'en-US' LOCALE 'C.UTF-8'`,
        )
        .catch(() => admin.query(`CREATE DATABASE "${databaseName}"`));
    const url = new URL(process.env.DATABASE_URL as string);
    url.pathname = `/${databaseName}`;
    process.env.DATABASE_URL = url.href;
    const pool = new Pool({ connectionString: process.env.DATABASE_URL });
    const { db } = await import("@/lib/db");
    const { levelFor } = await import("@/lib/level");
    const boards = await import("@/app/(site)/leaderboards/data");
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

    // --- Seeding, straight into the tables the app writes. ---
    const addUser = (id: string, name: string, approved = true) =>
        pool.query(
            `INSERT INTO "user" (id, name, email, approved) VALUES ($1, $2, $3, $4)`,
            [id, name, `${id}@example.test`, approved],
        );
    // Finished scans as the database records them (the scan_job trigger
    // writes these rows; nothing else does).
    const addScans = (userId: string, count: number) =>
        pool.query(
            `INSERT INTO scan_completion ("scanJobId", "userId")
             SELECT gen_random_uuid()::text, $1 FROM generate_series(1, $2)`,
            [userId, count],
        );
    // A token account and the ledger rows that explain it: a daily grant for
    // what was earned, then a bet lost or a win past the daily cap (which
    // earns nothing) to reach the balance.
    let day = 0;
    const addTokens = async (
        userId: string,
        balance: number,
        earned: number,
    ) => {
        await pool.query(
            `INSERT INTO token_account ("userId", balance, "lifetimeEarned") VALUES ($1, $2, $3)`,
            [userId, balance, earned],
        );
        const ledger = (
            amount: number,
            earnedNow: number,
            reason: string,
            after: number,
        ) =>
            pool.query(
                `INSERT INTO token_ledger (id, "userId", amount, earned, reason, "balanceAfter", "grantDay", "requestKey")
                 VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
                [
                    randomUUID(),
                    userId,
                    amount,
                    earnedNow,
                    reason,
                    after,
                    reason === "daily_grant"
                        ? `2026-12-${String((day++ % 28) + 1).padStart(2, "0")}`
                        : null,
                    reason === "daily_grant" ? null : randomUUID(),
                ],
            );
        if (earned > 0) await ledger(earned, earned, "daily_grant", earned);
        if (balance < earned)
            await ledger(balance - earned, 0, "casino_bet", balance);
        if (balance > earned)
            await ledger(balance - earned, 0, "casino_win", balance);
    };
    const addStore = async (ownerId: string, name: string) => {
        const id = randomUUID();
        await pool.query(
            `INSERT INTO store (id, "ownerId", name) VALUES ($1, $2, $3)`,
            [id, ownerId, name],
        );
        return id;
    };
    const addItem = async (storeId: string | null, name: string) => {
        const id = randomUUID();
        await pool.query(
            `INSERT INTO item (id, name, details, "storeId", "externalUrl") VALUES ($1, $2, '', $3, 'https://example.test/listing')`,
            [id, name, storeId],
        );
        return id;
    };
    // A claimed stall with `shown` of the store's items set out on its
    // tables, and `kept` more left in the store's inventory.
    const addStall = async (
        userId: string,
        stallId: string,
        storeName: string,
        shown: number,
        kept = 0,
    ) => {
        const storeId = await addStore(userId, storeName);
        await pool.query(
            `INSERT INTO stall_claim ("stallId", "userId", "storeId") VALUES ($1, $2, $3)`,
            [stallId, userId, storeId],
        );
        for (let i = 0; i < shown + kept; i++) {
            const itemId = await addItem(storeId, `${storeName} ${i + 1}`);
            if (i < shown)
                await pool.query(
                    `INSERT INTO item_placement (id, "itemId", "worldId", "surfaceId", x, y, z, yaw)
                     VALUES ($1, $2, 'demo_store', $3, $4, 0, 0, 0)`,
                    [randomUUID(), itemId, `${stallId}-table-left`, i * 0.3],
                );
        }
        return storeId;
    };
    const save = (userId: string, itemId: string) =>
        pool.query(
            `INSERT INTO wishlist_item (id, "userId", "itemId") VALUES ($1, $2, $3)`,
            [randomUUID(), userId, itemId],
        );

    const all = async (viewer: string) => ({
        levels: await boards.topLevels(viewer),
        scanners: await boards.topScanners(viewer),
        rollers: await boards.highRollers(viewer),
        stalls: await boards.busiestStalls(viewer),
        wishlisted: await boards.mostWishlisted(viewer),
    });

    // Every board worked out in JavaScript from the raw tables.
    const reference = async () => {
        const q = async <T>(text: string) =>
            (await pool.query(text)).rows as T[];
        const users = await q<{ id: string; name: string; approved: boolean }>(
            `SELECT id, name, approved FROM "user"`,
        );
        const approved = new Map(
            users.filter((u) => u.approved).map((u) => [u.id, u.name]),
        );
        const scans = new Map<string, number>();
        for (const { userId } of await q<{ userId: string }>(
            `SELECT "userId" FROM scan_completion`,
        ))
            scans.set(userId, (scans.get(userId) ?? 0) + 1);
        const accounts = await q<{
            userId: string;
            balance: number;
            lifetimeEarned: number;
        }>(`SELECT "userId", balance, "lifetimeEarned" FROM token_account`);
        const earned = new Map(
            accounts.map((a) => [a.userId, a.lifetimeEarned]),
        );
        const stores = new Map(
            (
                await q<{ id: string; ownerId: string; name: string }>(
                    `SELECT id, "ownerId", name FROM store`,
                )
            ).map((s) => [s.id, s]),
        );
        const items = await q<{
            id: string;
            name: string;
            storeId: string | null;
        }>(`SELECT id, name, "storeId" FROM item`);
        const placed = new Set(
            (
                await q<{ itemId: string }>(
                    `SELECT "itemId" FROM item_placement`,
                )
            ).map((p) => p.itemId),
        );
        const claims = await q<{
            stallId: string;
            userId: string;
            storeId: string;
        }>(`SELECT "stallId", "userId", "storeId" FROM stall_claim`);
        const saves = new Map<string, number>();
        for (const w of await q<{ userId: string; itemId: string }>(
            `SELECT "userId", "itemId" FROM wishlist_item`,
        ))
            if (approved.has(w.userId))
                saves.set(w.itemId, (saves.get(w.itemId) ?? 0) + 1);

        return (viewer: string) => {
            // Levels: ordered by XP, ranked by level.
            const players = [...approved]
                .map(([id, name]) => {
                    const level = levelFor(
                        scans.get(id) ?? 0,
                        earned.get(id) ?? 0,
                    );
                    return { id, name, level };
                })
                .filter((p) => p.level.xp > 0)
                .sort(
                    (a, b) =>
                        b.level.xp - a.level.xp ||
                        cmp(a.name.toLowerCase(), b.name.toLowerCase()) ||
                        cmp(a.id, b.id),
                );
            const levelRank = (level: number) =>
                1 + players.filter((p) => p.level.level > level).length;
            const top = players.slice(0, 10);
            const me = top.some((p) => p.id === viewer)
                ? undefined
                : players.find((p) => p.id === viewer);
            const levels: Board = {
                rows: top.map((p) => ({
                    rank: levelRank(p.level.level),
                    name: p.name,
                    detail: p.level.title,
                    count: p.level.level,
                    you: p.id === viewer,
                })),
                you: me
                    ? {
                          rank: levelRank(me.level.level),
                          tied:
                              players.filter(
                                  (p) => p.level.level === me.level.level,
                              ).length > 1,
                          count: me.level.level,
                      }
                    : null,
            };
            return {
                levels,
                scanners: slowBoard(
                    [...scans]
                        .filter(([id]) => approved.has(id))
                        .map(([id, count]) => ({
                            id,
                            name: approved.get(id) as string,
                            count,
                            mine: id === viewer,
                        })),
                    false,
                ),
                rollers: slowBoard(
                    accounts
                        .filter((a) => approved.has(a.userId) && a.balance > 0)
                        .map((a) => ({
                            id: a.userId,
                            name: approved.get(a.userId) as string,
                            count: a.balance,
                            mine: a.userId === viewer,
                        })),
                    false,
                ),
                stalls: slowBoard(
                    claims
                        .filter((c) => approved.has(c.userId))
                        .map((c) => ({
                            id: c.stallId,
                            name: stores.get(c.storeId)?.name as string,
                            detail: c.stallId.replace("stall-", "Stall "),
                            count: items.filter(
                                (i) =>
                                    i.storeId === c.storeId && placed.has(i.id),
                            ).length,
                            mine: c.userId === viewer,
                        }))
                        .filter((e) => e.count > 0),
                    true,
                ),
                wishlisted: slowBoard(
                    items.flatMap((i) => {
                        const store = i.storeId
                            ? stores.get(i.storeId)
                            : undefined;
                        const count = saves.get(i.id) ?? 0;
                        if (!store || !approved.has(store.ownerId) || !count)
                            return [];
                        return [
                            {
                                id: i.id,
                                name: i.name,
                                detail: store.name,
                                count,
                                mine: store.ownerId === viewer,
                            },
                        ];
                    }),
                    true,
                ),
            };
        };
    };
    const matchesReference = async (viewers: string[]) => {
        const expected = await reference();
        for (const viewer of viewers)
            assert.deepEqual(await all(viewer), expected(viewer), viewer);
    };

    const empty = { rows: [], you: null };

    await t.test("every board is empty before anyone plays", async () => {
        await addUser("ann", "ann");
        assert.deepEqual(await all("ann"), {
            levels: empty,
            scanners: empty,
            rollers: empty,
            stalls: empty,
            wishlisted: empty,
        });
    });

    await t.test("a board with one row", async () => {
        await addScans("ann", 1);
        assert.deepEqual(await boards.topScanners("ann"), {
            rows: [{ rank: 1, name: "ann", count: 1, you: true }],
            you: null,
        });
        // Someone else sees the same row, not marked as theirs.
        assert.deepEqual(await boards.topScanners("nobody"), {
            rows: [{ rank: 1, name: "ann", count: 1, you: false }],
            you: null,
        });
    });

    // The cast. "Bob" is capitalised to show that names are ordered with
    // case ignored. Zed is not approved; Gone's account is deleted below.
    const names = [
        "Bob",
        "cat",
        "dan",
        "eve",
        "fay",
        "gus",
        "hal",
        "ivy",
        "jo",
        "kim",
        "lee",
        "max",
        "nan",
    ];
    for (const name of names) await addUser(name.toLowerCase(), name);
    await addUser("zed", "zed", false);
    await addUser("gone", "gone");

    // Scans: ann has 1 already, 3 more here and 1 below that she deletes.
    for (const [id, count] of [
        ["ann", 3],
        ["bob", 5],
        ["cat", 4],
        ["dan", 3],
        ["eve", 3],
        ["fay", 3],
        ["gus", 2],
        ["hal", 2],
        ["ivy", 2],
        ["jo", 2],
        ["kim", 2],
        ["lee", 1],
        ["max", 1],
        ["zed", 9],
        ["gone", 7],
    ] as const)
        await addScans(id, count);
    // Tokens: [balance, lifetime earned].
    for (const [id, balance, earned] of [
        ["bob", 7, 7],
        ["cat", 500, 60],
        ["dan", 500, 30],
        ["eve", 40, 40],
        ["gus", 2000, 20],
        ["kim", 3, 3],
        ["max", 7, 10],
        ["nan", 0, 10],
        ["lee", 0, 0],
        ["zed", 99_999, 99_999],
        ["gone", 5000, 50],
    ] as const)
        await addTokens(id, balance, earned);
    // Stalls: [player, stall, store, items shown, items kept back].
    for (const [id, stall, store, shown, kept] of [
        ["cat", "stall-2", "Cat Corner", 3, 1],
        ["dan", "stall-10", "Dan's Den", 3, 0],
        ["eve", "stall-1", "eve's", 1, 2],
        ["fay", "stall-3", "Fay Finds", 0, 2],
        ["gus", "stall-5", "Gus A", 2, 0],
        ["zed", "stall-4", "Zed Zone", 5, 0],
        ["gone", "stall-6", "Gone Shop", 8, 0],
    ] as const)
        await addStall(id, stall, store, shown, kept);
    // A second store of Gus's, not in a stall: its items are not on display.
    await addItem(await addStore("gus", "Gus B"), "Gus B 1");

    // Wishlists. Saves come from the approved players, in this order.
    const savers = ["ann", ...names.map((n) => n.toLowerCase())];
    const attic = await addStore("ivy", "Ivy's Attic");
    for (let k = 1; k <= 10; k++) {
        const item = await addItem(attic, `Item ${String(k).padStart(2, "0")}`);
        // Item 01 has 12 saves, down to Item 10 with 3.
        for (const saver of savers.slice(0, 13 - k)) await save(saver, item);
    }
    const jos = await addStore("jo", "Jo's");
    const lamp = await addItem(jos, "Jo lamp");
    for (const saver of savers.slice(0, 3)) await save(saver, lamp);
    const rug = await addItem(jos, "Jo rug");
    await save("ann", rug);
    // Zed's save is not counted, and nor is anything Zed sells.
    await save("zed", rug);
    const zedThing = await addItem(
        await addStore("zed", "Zed Zone 2"),
        "Zed thing",
    );
    for (const saver of savers) await save(saver, zedThing);
    // An old item with no store has no seller to show.
    const legacy = await addItem(null, "Legacy item");
    for (const saver of savers.slice(0, 5)) await save(saver, legacy);
    // Kim sells something no one has saved.
    await addItem(await addStore("kim", "Kim's"), "Kim hat");
    // Gone sells the most saved item and saves one of Jo's.
    const goneItem = await addItem(
        await addStore("gone", "Gone Shop 2"),
        "Gone item",
    );
    for (const saver of savers) await save(saver, goneItem);
    await save("gone", lamp);

    await t.test("rows count until the account is deleted", async () => {
        const before = await all("ann");
        assert.equal(before.scanners.rows[0].name, "gone");
        assert.equal(before.rollers.rows[0].name, "gone");
        assert.equal(before.stalls.rows[0].name, "Gone Shop");
        assert.equal(before.wishlisted.rows[0].name, "Gone item");
        await pool.query(`DELETE FROM "user" WHERE id = 'gone'`);
        const after = await all("ann");
        for (const board of Object.values(after))
            for (const row of board.rows)
                assert.doesNotMatch(row.name, /gone/i);
    });

    await t.test("a deleted scan still counts", async () => {
        await pool.query(
            `INSERT INTO scan_job (id, name, status, "imagePaths", "ownerId")
             VALUES ('ann-scan', 'Chair', 'Completed', '{}', 'ann')`,
        );
        await pool.query(`DELETE FROM scan_job WHERE id = 'ann-scan'`);
        const { rows } = await boards.topScanners("ann");
        assert.deepEqual(rows[0], {
            rank: 1,
            name: "ann",
            count: 5,
            you: true,
        });
    });

    await t.test("top scanners", async () => {
        const board = await boards.topScanners("ann");
        // Equal counts share a rank and are listed by name, case ignored.
        assert.deepEqual(
            board.rows.map((r) => [r.rank, r.name, r.count]),
            [
                [1, "ann", 5],
                [1, "Bob", 5],
                [3, "cat", 4],
                [4, "dan", 3],
                [4, "eve", 3],
                [4, "fay", 3],
                [7, "gus", 2],
                [7, "hal", 2],
                [7, "ivy", 2],
                [7, "jo", 2],
            ],
        );
        assert.equal(board.you, null);
        assert.deepEqual(
            board.rows.filter((r) => r.you).map((r) => r.name),
            ["ann"],
        );
        // Kim ties 7th but falls past the cut on name; Max ties Lee for 12th.
        assert.deepEqual((await boards.topScanners("kim")).you, {
            rank: 7,
            tied: true,
            count: 2,
        });
        assert.deepEqual((await boards.topScanners("max")).you, {
            rank: 12,
            tied: true,
            count: 1,
        });
        // No scans, not approved, or not a player: nothing to show.
        for (const viewer of ["nan", "zed", "nobody"]) {
            const other = await boards.topScanners(viewer);
            assert.equal(other.you, null);
            assert.ok(other.rows.every((r) => !r.you));
        }
    });

    await t.test("highest levels", async () => {
        // XP = 100 a scan + 2 a token earned; levels start at 100, 225, 375
        // and 550 XP. Listed by XP, ranked by level.
        const board = await boards.topLevels("ann");
        assert.deepEqual(
            board.rows.map((r) => [r.rank, r.name, r.count, r.detail]),
            [
                [1, "cat", 4, "Window Shopper"], // 520 XP
                [1, "Bob", 4, "Window Shopper"], // 514
                [1, "ann", 4, "Window Shopper"], // 500
                [1, "eve", 4, "Window Shopper"], // 380
                [5, "dan", 3, "Window Shopper"], // 360
                [5, "fay", 3, "Window Shopper"], // 300
                [5, "gus", 3, "Window Shopper"], // 240
                [8, "kim", 2, "Window Shopper"], // 206
                [8, "hal", 2, "Window Shopper"], // 200
                [8, "ivy", 2, "Window Shopper"], // 200
            ],
        );
        assert.ok(board.rows[2].you);
        assert.equal(board.you, null);
        // Jo (200 XP) is cut on name but shares 8th; Max and Lee are level 2
        // too; Nan, on 10 tokens earned, is the only level 1.
        for (const [viewer, rank, tied, count] of [
            ["jo", 8, true, 2],
            ["max", 8, true, 2],
            ["lee", 8, true, 2],
            ["nan", 14, false, 1],
        ] as const)
            assert.deepEqual((await boards.topLevels(viewer)).you, {
                rank,
                tied,
                count,
            });
        // Lee's empty token account does not add anyone; Zed is not ranked.
        assert.equal((await boards.topLevels("zed")).you, null);
    });

    await t.test("high rollers", async () => {
        // Balance, not lifetime earnings: Gus spent little and won more.
        const board = await boards.highRollers("dan");
        assert.deepEqual(
            board.rows.map((r) => [r.rank, r.name, r.count, r.you]),
            [
                [1, "gus", 2000, false],
                [2, "cat", 500, false],
                [2, "dan", 500, true],
                [4, "eve", 40, false],
                [5, "Bob", 7, false],
                [5, "max", 7, false],
                [7, "kim", 3, false],
            ],
        );
        assert.equal(board.you, null);
        // Nan and Lee hold nothing now; Ann never had an account.
        for (const viewer of ["nan", "lee", "ann"])
            assert.equal((await boards.highRollers(viewer)).you, null);
    });

    await t.test("busiest stalls", async () => {
        const board = await boards.busiestStalls("dan");
        assert.deepEqual(board, {
            rows: [
                {
                    rank: 1,
                    name: "Cat Corner",
                    detail: "Stall 2",
                    count: 3,
                    you: false,
                },
                {
                    rank: 1,
                    name: "Dan's Den",
                    detail: "Stall 10",
                    count: 3,
                    you: true,
                },
                {
                    rank: 3,
                    name: "Gus A",
                    detail: "Stall 5",
                    count: 2,
                    you: false,
                },
                {
                    rank: 4,
                    name: "eve's",
                    detail: "Stall 1",
                    count: 1,
                    you: false,
                },
            ],
            you: null,
        });
        // Fay's stall shows nothing; Zed's account is not approved.
        assert.deepEqual(await boards.busiestStalls("fay"), {
            ...board,
            rows: board.rows.map((r) => ({ ...r, you: false })),
        });
        // Taking an item off display takes it off the count.
        await pool.query(
            `DELETE FROM item_placement WHERE "itemId" IN (
                SELECT id FROM item WHERE name = 'Cat Corner 1')`,
        );
        const after = await boards.busiestStalls("cat");
        assert.deepEqual(after.rows[0], {
            rank: 1,
            name: "Dan's Den",
            detail: "Stall 10",
            count: 3,
            you: false,
        });
        assert.deepEqual(after.rows[1], {
            rank: 2,
            name: "Cat Corner",
            detail: "Stall 2",
            count: 2,
            you: true,
        });
    });

    await t.test("most wishlisted", async () => {
        const board = await boards.mostWishlisted("ann");
        assert.deepEqual(
            board.rows.map((r) => [r.rank, r.name, r.detail, r.count]),
            [
                [1, "Item 01", "Ivy's Attic", 12],
                [2, "Item 02", "Ivy's Attic", 11],
                [3, "Item 03", "Ivy's Attic", 10],
                [4, "Item 04", "Ivy's Attic", 9],
                [5, "Item 05", "Ivy's Attic", 8],
                [6, "Item 06", "Ivy's Attic", 7],
                [7, "Item 07", "Ivy's Attic", 6],
                [8, "Item 08", "Ivy's Attic", 5],
                [9, "Item 09", "Ivy's Attic", 4],
                [10, "Item 10", "Ivy's Attic", 3],
            ],
        );
        assert.equal(board.you, null);
        // Every one of Ivy's items is marked as hers.
        assert.ok(
            (await boards.mostWishlisted("ivy")).rows.every((r) => r.you),
        );
        // Jo's lamp ties Item 10 on 3 saves but is cut on name; the save from
        // the deleted account went with it. The standing names the item.
        assert.deepEqual((await boards.mostWishlisted("jo")).you, {
            rank: 10,
            tied: true,
            count: 3,
            name: "Jo lamp",
            detail: "Jo's",
        });
        // Kim's hat has no saves; Zed is not approved.
        assert.equal((await boards.mostWishlisted("kim")).you, null);
        assert.equal((await boards.mostWishlisted("zed")).you, null);
    });

    await t.test("approval decides who is counted", async () => {
        await pool.query(`UPDATE "user" SET approved = true WHERE id = 'zed'`);
        const shown = await all("zed");
        assert.deepEqual(shown.scanners.rows[0], {
            rank: 1,
            name: "zed",
            count: 9,
            you: true,
        });
        assert.equal(shown.rollers.rows[0].name, "zed");
        assert.equal(shown.levels.rows[0].name, "zed");
        assert.equal(shown.stalls.rows[0].name, "Zed Zone");
        assert.equal(shown.wishlisted.rows[0].name, "Zed thing");
        await matchesReference(["zed", "jo", "kim"]);
        await pool.query(`UPDATE "user" SET approved = false WHERE id = 'zed'`);
        const hidden = await all("zed");
        for (const board of Object.values(hidden)) {
            assert.equal(board.you, null);
            for (const row of board.rows) {
                assert.equal(row.you, false);
                assert.doesNotMatch(row.name, /zed/i);
            }
        }
    });

    await t.test("only display names, item names and counts", async () => {
        const allowed = new Set(["rank", "name", "detail", "count", "you"]);
        for (const board of Object.values(await all("jo"))) {
            for (const row of board.rows)
                for (const key of Object.keys(row))
                    assert.ok(allowed.has(key), key);
            for (const key of Object.keys(board.you ?? {}))
                assert.ok(
                    ["rank", "tied", "count", "name", "detail"].includes(key),
                    key,
                );
        }
    });

    await t.test("every board matches the slow reference", async () => {
        await matchesReference([...savers, "zed", "nobody"]);
    });

    await t.test("thousands of players", async () => {
        // 3,000 more approved players and 200 unapproved ones, with counts
        // spread so that ties are common at every rank. Some names start with
        // "~", which an English collation sorts before letters and "C" after.
        await pool.query(
            `INSERT INTO "user" (id, name, email, approved)
             SELECT 'p' || g,
                 CASE WHEN g % 3 = 0 THEN '~' ELSE '' END || 'Player ' || (g % 700),
                 'p' || g || '@example.test', g % 16 <> 0
             FROM generate_series(1, 3200) g`,
        );
        await pool.query(
            `INSERT INTO scan_completion ("scanJobId", "userId")
             SELECT 'p' || g || '-' || s, 'p' || g
             FROM generate_series(1, 3200) g, generate_series(1, (g * 7919) % 23) s`,
        );
        await pool.query(
            `INSERT INTO token_account ("userId", balance, "lifetimeEarned")
             SELECT 'p' || g, (g * 104729) % 911, (g * 7) % 400
             FROM generate_series(1, 3200) g WHERE g % 5 <> 0`,
        );
        await pool.query(
            `INSERT INTO store (id, "ownerId", name)
             SELECT 's' || g, 'p' || g, 'Store ' || g FROM generate_series(1, 300) g`,
        );
        await pool.query(
            `INSERT INTO item (id, name, details, "storeId")
             SELECT 'i' || g, 'Thing ' || (g % 90), '', 's' || (1 + g % 300)
             FROM generate_series(1, 1500) g`,
        );
        await pool.query(
            `INSERT INTO wishlist_item (id, "userId", "itemId")
             SELECT 'w' || u || '-' || i, 'p' || u, 'i' || i
             FROM generate_series(1, 3200) u, generate_series(1, 1500) i
             WHERE (u * 31 + i * 17) % 97 = 0`,
        );
        // Viewers from the top, the middle, the bottom and the unapproved.
        await matchesReference([
            "ann",
            "jo",
            "nan",
            "p1",
            "p16",
            "p23",
            "p250",
            "p299",
            "p1234",
            "p3199",
            "p3200",
        ]);
        const board = await boards.topScanners("p3199");
        assert.equal(board.rows.length, 10);
        assert.ok(board.you && board.you.rank > 10);
    });
});

test("boards are reused for a few seconds, failures are not", async () => {
    const { shortCache } = await import("@/lib/short-cache");
    let loads = 0;
    const cache = shortCache<number>(60_000, 2);
    const load = async () => ++loads;
    // Loads at the same moment share one; a later one within the time too.
    const [a, b] = await Promise.all([cache("x", load), cache("x", load)]);
    assert.deepEqual([a, b, await cache("x", load)], [1, 1, 1]);
    // Each key is kept apart, and only the newest `max` keys are kept.
    assert.equal(await cache("y", load), 2);
    assert.equal(await cache("z", load), 3);
    assert.equal(await cache("x", load), 4);
    // A failed load is tried again next time.
    const failing = shortCache<number>(60_000);
    await assert.rejects(failing("x", async () => Promise.reject(new Error())));
    assert.equal(await failing("x", load), 5);
    // Once the time is up, the next request loads again.
    const brief = shortCache<number>(1);
    assert.equal(await brief("x", load), 6);
    await new Promise((r) => setTimeout(r, 5));
    assert.equal(await brief("x", load), 7);
});
