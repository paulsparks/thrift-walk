import { NextRequest } from "next/server";
import { Client, Pool } from "pg";
import sharp, { type Sharp } from "sharp";

import {
    boundedBody,
    description,
    GAME_PROTOCOL,
    ITEM_LIMIT,
    listingUrl,
    placement,
    STALL_COUNT,
    stallSurfaces,
    text,
    title,
    WORLD_ID,
} from "@/lib/market/validation";
import { multipartLimit } from "@/lib/multipart-limit";

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import {
    mkdir,
    mkdtemp,
    readdir,
    readFile,
    rm,
    symlink,
    utimes,
    writeFile,
} from "node:fs/promises";
import { Agent, createServer, request as httpRequest } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

// Run ONLY against an empty disposable database; never the development database.
const origin = "http://localhost:3000";
const secret = "integration-test-server-secret-32-characters";
process.env.GAME_SERVER_SECRET = secret;
const request = (cookie: string, method = "POST") =>
    new Request(`${origin}/api/market/stores`, {
        method,
        headers: { cookie, origin },
    });
const serverRequest = () =>
    new Request(`${origin}/api/market/server/place`, {
        method: "POST",
        headers: {
            authorization: `Bearer ${secret}`,
            "x-thrift-protocol": String(GAME_PROTOCOL),
        },
    });
async function rejects(fn: () => Promise<unknown>, status: number) {
    await assert.rejects(
        fn,
        (e: unknown) => (e as { status: number }).status === status,
    );
}

test("marketplace authorization, persistence and races", async (t) => {
    assert.match(
        process.env.DATABASE_URL || "",
        /:554\d\d\//,
        "Use a disposable test Postgres server on a 554xx port",
    );
    const databaseName = `market_test_${randomUUID().replaceAll("-", "")}`;
    const admin = new Pool({ connectionString: process.env.DATABASE_URL });
    await admin.query(`CREATE DATABASE "${databaseName}"`);
    // Times are stored as UTC without a zone. A server whose own zone is ahead
    // of UTC would see every fresh ticket as expired unless the app pins its
    // sessions to UTC, so run everything against one.
    await admin.query(
        `ALTER DATABASE "${databaseName}" SET timezone TO 'Asia/Tokyo'`,
    );
    const url = new URL(process.env.DATABASE_URL as string);
    url.pathname = `/${databaseName}`;
    process.env.DATABASE_URL = url.href;
    // Separate driver access is confined to migration fixtures and lock probes.
    const pool = new Pool({ connectionString: process.env.DATABASE_URL });
    // As Next.js sets it for the website, so that everything here runs under the
    // website's time limit for database statements.
    process.env.NEXT_RUNTIME = "nodejs";
    const { db, dbWithAuth } = await import("@/lib/db");
    delete process.env.NEXT_RUNTIME;
    const { auth } = await import("@/lib/auth");
    const { clientOperation, serverOperation, snapshot } = await import(
        "@/lib/market/service"
    );
    t.after(async () => {
        await db.$disconnect();
        await pool.end();
        // pg-pool can resolve end() before socket-close callbacks finish.
        // Normal DROP waits for those disconnects instead of killing them and
        // emitting asynchronous connection errors after the assertions finish.
        await admin.query(`DROP DATABASE "${databaseName}"`);
        await admin.end();
    });
    for (const name of (await readdir("zenstack/migrations"))
        .filter((n) => /^\d/.test(n))
        .sort()) {
        if (name === "20261117000000_storefront") {
            await pool.query(`INSERT INTO "user"(id,name,email,"updatedAt") VALUES('legacy-user','Legacy','legacy@example.test',now());
                INSERT INTO item(id,name,details,"priceCents") VALUES('legacy-item','Legacy find','Original record',1200);
                INSERT INTO wishlist_item(id,"userId","itemId") VALUES('legacy-wishlist','legacy-user','legacy-item');`);
        }
        await pool.query(
            await readFile(`zenstack/migrations/${name}/migration.sql`, "utf8"),
        );
    }
    assert.equal(
        (await pool.query(`SELECT "storeId" FROM item WHERE id='legacy-item'`))
            .rows[0].storeId,
        null,
    );
    assert.equal(
        (
            await pool.query(
                `SELECT id FROM wishlist_item WHERE id='legacy-wishlist'`,
            )
        ).rowCount,
        1,
    );
    const users = [];
    for (const name of ["Alice", "Bob"]) {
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
    const [a, b] = users;
    await t.test(
        "account approval gates pages and APIs and consumes each code once",
        async () => {
            const { issueCode, redeemCode, listCodes, deleteCode } =
                await import("@/lib/approval");
            const { default: gate } = await import("@/proxy");
            const h = (cookie: string) => new Headers({ cookie });
            const visit = (path: string, cookie = "") =>
                gate(new NextRequest(origin + path, { headers: h(cookie) }));
            for (const path of [
                "/api/market/session",
                "/api/media/a.png",
                "/api/scan",
                "/api/model/item/findMany",
                "/api/auth/update-user",
            ]) {
                assert.equal((await visit(path)).status, 401);
                assert.equal((await visit(path, a.cookie)).status, 403);
            }
            for (const path of ["/profile", "/play", "/game/index.html"]) {
                assert.equal(
                    new URL((await visit(path)).headers.get("location") ?? "")
                        .pathname,
                    "/sign-in",
                );
                const target = new URL(
                    (await visit(path, a.cookie)).headers.get("location") ?? "",
                );
                assert.equal(target.pathname, "/approval");
                assert.equal(target.searchParams.get("redirect"), path);
            }
            assert.equal((await visit("/approval", a.cookie)).status, 200);
            await rejects(() => issueCode(h(a.cookie)), 403);
            await db.approvalCode.create({ data: { code: "000007" } });
            const race = await Promise.allSettled(
                [a, b].map((u) => redeemCode(h(u.cookie), "000007")),
            );
            assert.equal(
                race.filter((r) => r.status === "fulfilled").length,
                1,
            );
            const winner = race[0].status === "fulfilled" ? a : b;
            const loser = winner === a ? b : a;
            assert.equal(await db.approvalCode.count(), 0);
            assert.equal((await visit("/api/scan", winner.cookie)).status, 200);
            await rejects(() => redeemCode(h(loser.cookie), "000007"), 422);
            await rejects(() => issueCode(h(winner.cookie)), 403);
            await db.user.update({
                where: { id: winner.id },
                data: { role: "Admin" },
            });
            const revoked = await issueCode(h(winner.cookie));
            assert.deepEqual(await listCodes(h(winner.cookie)), [revoked]);
            await rejects(() => listCodes(h(loser.cookie)), 403);
            await rejects(() => deleteCode(h(loser.cookie), revoked), 403);
            await deleteCode(h(winner.cookie), revoked);
            await rejects(() => redeemCode(h(loser.cookie), revoked), 422);
            assert.deepEqual(await listCodes(h(winner.cookie)), []);
            const codes = await Promise.all([
                issueCode(h(winner.cookie)),
                issueCode(h(winner.cookie)),
            ]);
            assert.ok(codes.every((c) => /^[2-9A-HJKMNP-Z]{10}$/.test(c)));
            assert.notEqual(codes[0], codes[1]);
            await Promise.all(
                codes.map((code) => redeemCode(h(loser.cookie), code)),
            );
            assert.equal(await db.approvalCode.count(), 1);
            assert.equal((await visit("/profile", loser.cookie)).status, 200);
            await db.user.update({
                where: { id: winner.id },
                data: { role: "User" },
            });
        },
    );
    await t.test(
        "procedures require user context and remain private over HTTP",
        async () => {
            await rejects(async () => db.$procs.marketStores(), 401);
            assert.deepEqual(
                await db.$setAuth({ id: a.id }).$procs.marketStores(),
                {
                    accountId: a.id,
                    stores: [],
                },
            );
            const { POST } = await import("@/app/api/model/[...path]/route");
            for (const name of [
                "marketCreateStore",
                "marketRedeemTicket",
                "marketWorld",
            ]) {
                const response = await POST(
                    new NextRequest(`${origin}/api/model/$procs/${name}`, {
                        method: "POST",
                        headers: {
                            cookie: a.cookie,
                            origin,
                            "content-type": "application/json",
                        },
                        body: JSON.stringify({
                            args: { userId: b.id, sessionId: b.sessionId },
                        }),
                    }),
                    { params: Promise.resolve({ path: ["$procs", name] }) },
                );
                assert.equal(response.status, 403);
            }
        },
    );
    const create = () =>
        clientOperation(request(a.cookie), "stores", {
            name: "Alice’s Store",
            requestId: randomUUID(),
        });
    const concurrent = await Promise.allSettled(
        Array.from({ length: 8 }, create),
    );
    assert.equal(concurrent.filter((r) => r.status === "fulfilled").length, 3);
    assert.equal(
        Number(
            (
                await pool.query(
                    'SELECT count(*) FROM store WHERE "ownerId"=$1',
                    [a.id],
                )
            ).rows[0].count,
        ),
        3,
    );
    const bkey = randomUUID();
    const duplicated = (await Promise.all(
        Array.from({ length: 5 }, () =>
            clientOperation(request(b.cookie), "stores", {
                name: "Bob’s Store",
                requestId: bkey,
            }),
        ),
    )) as { id: string }[];
    assert.equal(new Set(duplicated.map((s) => s.id)).size, 1);
    await t.test(
        "existing receipts replay and failed writes roll back",
        async () => {
            const { digest } = await import("@/lib/market/procedures");
            const key = randomUUID(),
                name = "Previously committed store";
            const result = { id: duplicated[0].id, name };
            await pool.query(
                'INSERT INTO market_request("userId",key,fingerprint,result) VALUES($1,$2,$3,$4)',
                [
                    b.id,
                    key,
                    digest(JSON.stringify({ op: "stores", name })),
                    JSON.stringify(result),
                ],
            );
            assert.deepEqual(
                await clientOperation(request(b.cookie), "stores", {
                    name,
                    requestId: key,
                }),
                result,
            );
            const rejectedKey = randomUUID();
            await rejects(
                () =>
                    clientOperation(request(a.cookie), "stores", {
                        name: "Fourth store",
                        requestId: rejectedKey,
                    }),
                409,
            );
            assert.equal(
                await db.marketRequest.count({
                    where: { userId: a.id, key: rejectedKey },
                }),
                0,
            );
        },
    );
    await rejects(
        () =>
            clientOperation(request(b.cookie), "stores", {
                name: "Different",
                requestId: bkey,
            }),
        409,
    );
    const store = (
        await pool.query('SELECT id FROM store WHERE "ownerId"=$1 LIMIT 1', [
            a.id,
        ])
    ).rows[0].id;
    const ownStores = (await clientOperation(
        request(a.cookie, "GET"),
        "stores",
        {},
    )) as { accountId: string };
    const ownInventory = (await clientOperation(
        request(a.cookie, "GET"),
        "inventory",
        { storeId: store },
    )) as { accountId: string };
    assert.equal(ownStores.accountId, a.id);
    assert.equal(ownInventory.accountId, a.id);
    await rejects(
        () =>
            clientOperation(request(b.cookie, "GET"), "inventory", {
                storeId: store,
            }),
        404,
    );
    await rejects(() => clientOperation(request("", "GET"), "stores", {}), 401);
    const image = randomUUID();
    await pool.query(
        "INSERT INTO image_asset VALUES($1,$2,$1,'image/webp',64,64,100,now())",
        [image, a.id],
    );
    const itemBody = {
        storeId: store,
        name: "Lamp",
        details: "A warm light",
        imageAssetId: image,
        externalUrl: "https://example.com/lamp",
        requestId: randomUUID(),
    };
    const item = (await clientOperation(
        request(a.cookie),
        "item",
        itemBody,
    )) as { id: string };
    await rejects(
        () =>
            clientOperation(request(b.cookie), "item", {
                ...itemBody,
                storeId: duplicated[0].id,
                requestId: randomUUID(),
            }),
        422,
    );
    const ticket = (await clientOperation(request(a.cookie), "ticket", {})) as {
        ticket: string;
    };
    const admitted = (await serverOperation(serverRequest(), "redeem", {
        ticket: ticket.ticket,
        worldId: WORLD_ID,
    })) as { sessionId: string };
    assert.equal(admitted.sessionId, a.sessionId);
    await rejects(
        () =>
            serverOperation(serverRequest(), "redeem", {
                ticket: ticket.ticket,
                worldId: WORLD_ID,
            }),
        401,
    );
    await rejects(() => serverOperation(request(a.cookie), "place", {}), 403);
    await t.test("a ticket has only one concurrent redeemer", async () => {
        const issued = await db
            .$setAuth({ id: a.id, sessions: [{ id: a.sessionId }] })
            .$procs.marketIssueTicket();
        const results = await Promise.allSettled(
            Array.from({ length: 6 }, () =>
                serverOperation(serverRequest(), "redeem", {
                    ticket: issued.ticket,
                    worldId: WORLD_ID,
                }),
            ),
        );
        assert.equal(results.filter((r) => r.status === "fulfilled").length, 1);
        for (const result of results)
            if (result.status === "rejected")
                assert.equal(result.reason.status, 401);
    });
    const p = {
        sessionId: a.sessionId,
        itemId: item.id,
        worldId: WORLD_ID,
        surfaceId: "stall-1-wall-back",
        x: 0,
        y: -0.3,
        z: 0.06,
        yaw: 0,
    };
    const claim = (account: { sessionId: string }, stall: string, id: string) =>
        serverOperation(serverRequest(), "claim", {
            sessionId: account.sessionId,
            stallId: stall,
            storeId: id,
            requestId: randomUUID(),
        }) as Promise<{
            stallId: string;
            storeId: string;
            storeName: string;
            restored: number;
        }>;
    const release = (account: { sessionId: string }) =>
        serverOperation(serverRequest(), "release", {
            sessionId: account.sessionId,
            requestId: randomUUID(),
        }) as Promise<{ stallId: string | null }>;
    // Nothing can be placed in a stall nobody has claimed.
    await assert.rejects(
        () =>
            serverOperation(serverRequest(), "place", {
                ...p,
                requestId: randomUUID(),
            }),
        (e: unknown) => (e as { code: string }).code === "NOT_YOUR_STALL",
    );
    await claim(a, "stall-1", store);
    const placements = await Promise.allSettled(
        Array.from({ length: 6 }, () =>
            serverOperation(serverRequest(), "place", {
                ...p,
                requestId: randomUUID(),
            }),
        ),
    );
    assert.equal(placements.filter((r) => r.status === "fulfilled").length, 1);
    const frame = (await snapshot()).placements[0];
    await rejects(
        () =>
            serverOperation(serverRequest(), "remove", {
                sessionId: b.sessionId,
                itemId: item.id,
                placementId: frame.id,
                revision: 1,
                requestId: randomUUID(),
            }),
        404,
    );
    const remove = {
        sessionId: a.sessionId,
        itemId: item.id,
        placementId: frame.id,
        revision: 1,
        requestId: randomUUID(),
    };
    // Input the database cannot take is refused as such, not as an outage:
    // a revision past the 32-bit column, or a NUL character in text.
    await rejects(
        () =>
            serverOperation(serverRequest(), "remove", {
                ...remove,
                revision: 1e12,
                requestId: randomUUID(),
            }),
        422,
    );
    await rejects(
        () =>
            clientOperation(request(a.cookie), "stores", {
                name: "a\u0000b",
                requestId: randomUUID(),
            }),
        422,
    );
    await serverOperation(serverRequest(), "remove", remove);
    const placeKey = randomUUID();
    const same = (await Promise.all(
        Array.from({ length: 5 }, () =>
            serverOperation(serverRequest(), "place", {
                ...p,
                requestId: placeKey,
            }),
        ),
    )) as { id: string }[];
    assert.equal(new Set(same.map((v) => v.id)).size, 1);
    await rejects(
        () =>
            serverOperation(serverRequest(), "remove", {
                ...remove,
                requestId: randomUUID(),
            }),
        409,
    );
    const saved = await Promise.all(
        Array.from({ length: 6 }, () =>
            clientOperation(request(a.cookie), "wishlist", {
                itemId: item.id,
                saved: true,
                requestId: randomUUID(),
            }),
        ),
    );
    assert.equal(saved.length, 6);
    // Answers about the signed-in member say whose they are, so a game tab
    // notices a cookie switched to another account in another tab.
    for (const answer of saved)
        assert.equal((answer as { accountId: string }).accountId, a.id);
    for (const [cookie, id] of [
        [a.cookie, a.id],
        [b.cookie, b.id],
    ]) {
        const asked = (await clientOperation(
            request(cookie, "GET"),
            "wishlist",
            {
                itemId: item.id,
            },
        )) as { saved: boolean; accountId: string };
        assert.equal(asked.accountId, id);
        assert.equal(asked.saved, id === a.id);
        const seen = (await clientOperation(
            request(cookie, "GET"),
            "world",
            {},
        )) as { accountId: string; revision: string };
        assert.equal(seen.accountId, id);
        assert.ok(seen.revision);
    }
    assert.equal(
        Number(
            (
                await pool.query(
                    'SELECT count(*) FROM wishlist_item WHERE "itemId"=$1',
                    [item.id],
                )
            ).rows[0].count,
        ),
        1,
    );
    const aDb = dbWithAuth.$setAuth({ id: a.id }),
        bDb = dbWithAuth.$setAuth({ id: b.id });
    const { getProfileData } = await import("@/lib/profile");
    const aliceProfile = await getProfileData(aDb, a.id);
    assert.equal(aliceProfile.user.name, "Alice");
    assert.equal(aliceProfile.user.image, null);
    assert.equal(aliceProfile.user.bio, "");
    assert.equal(aliceProfile.stores.length, 3);
    assert.equal(aliceProfile.inventory.length, 1);
    assert.equal(aliceProfile.inventory[0].id, item.id);
    assert.equal(aliceProfile.inventory[0].storeId, store);
    assert.equal(aliceProfile.inventory[0].imageAssetId, image);
    assert.equal(aliceProfile.inventory[0].priceCents, null);
    assert.equal(aliceProfile.inventory[0].externalUrl, itemBody.externalUrl);
    assert.ok(aliceProfile.inventory[0].placement);
    assert.equal(aliceProfile.wishlist[0].item.imageAssetId, image);
    assert.equal(
        aliceProfile.wishlist[0].item.externalUrl,
        itemBody.externalUrl,
    );
    const bobProfile = await getProfileData(bDb, b.id);
    assert.equal(bobProfile.user.name, "Bob");
    assert.equal(bobProfile.stores.length, 1);
    assert.deepEqual(bobProfile.inventory, []);
    assert.deepEqual(bobProfile.wishlist, []);
    await assert.rejects(() => getProfileData(bDb, a.id));
    // The 3D scans stat counts only the owner's finished scans.
    assert.equal(aliceProfile.scanCount, 0);
    assert.deepEqual(aliceProfile.scans, []);
    const {
        countCompletedScans,
        listRecentCompletedScans,
        SCAN_HISTORY_LIMIT,
    } = await import("@/lib/completed-scans");
    const statuses = [
        ["Completed", a.id],
        ["Completed", a.id],
        ["Completed", a.id],
        ["Failed", a.id],
        ["Cancelled", a.id],
        ["Pending", a.id],
        ["Processing", a.id],
        ["Completed", b.id],
        ["Failed", b.id],
    ] as const;
    const statScans = await Promise.all(
        statuses.map(([status, ownerId]) =>
            db.scanJob.create({
                data: { name: "Stat scan", status, imagePaths: [], ownerId },
            }),
        ),
    );
    assert.equal((await getProfileData(aDb, a.id)).scanCount, 3);
    assert.equal((await getProfileData(bDb, b.id)).scanCount, 1);
    // Another user's scans can't be read through the scoped client.
    assert.equal(await countCompletedScans(bDb, a.id), 0);
    await db.scanJob.delete({ where: { id: statScans[0].id } });
    assert.equal((await getProfileData(aDb, a.id)).scanCount, 2);
    await db.scanJob.deleteMany({ where: { name: "Stat scan" } });
    // Scan History lists the owner's finished scans only, newest first, and
    // stops at the limit while the stat keeps counting all of them.
    assert.equal(SCAN_HISTORY_LIMIT, 15);
    const historyStorage = await mkdtemp(
        join(tmpdir(), "thrift-history-test-"),
    );
    const oldHistoryStorage = process.env.SCAN_STORAGE_DIR;
    process.env.SCAN_STORAGE_DIR = historyStorage;
    try {
        const newest = Date.UTC(2026, 10, 30, 12);
        const minutes = (n: number) => new Date(newest + n * 60_000);
        // "History 00" finished last. They were uploaded in the opposite
        // order, so sorting by upload time would list them backwards.
        const finished = await Promise.all(
            Array.from({ length: SCAN_HISTORY_LIMIT + 2 }, (_, i) =>
                db.scanJob.create({
                    data: {
                        name: `History ${String(i).padStart(2, "0")}`,
                        status: "Completed",
                        imagePaths: [],
                        ownerId: a.id,
                        createdAt: minutes(i - 500),
                        updatedAt: minutes(-i),
                    },
                }),
            ),
        );
        // Newer than every finished scan, but never listed.
        for (const status of [
            "Failed",
            "Cancelled",
            "Pending",
            "Processing",
        ] as const)
            await db.scanJob.create({
                data: {
                    name: `History ${status}`,
                    status,
                    imagePaths: [],
                    ownerId: a.id,
                    updatedAt: minutes(5),
                },
            });
        const bobScan = await db.scanJob.create({
            data: {
                name: "History Bob",
                status: "Completed",
                imagePaths: [],
                ownerId: b.id,
                updatedAt: minutes(10),
            },
        });
        await mkdir(join(historyStorage, finished[0].id));
        await writeFile(
            join(historyStorage, finished[0].id, "preview.png"),
            "preview",
        );
        const aliceHistory = await getProfileData(aDb, a.id);
        assert.equal(aliceHistory.scanCount, SCAN_HISTORY_LIMIT + 2);
        assert.deepEqual(
            aliceHistory.scans.map((scan) => scan.id),
            finished.slice(0, SCAN_HISTORY_LIMIT).map((scan) => scan.id),
        );
        assert.deepEqual(
            aliceHistory.scans.map((scan) => scan.name),
            Array.from(
                { length: SCAN_HISTORY_LIMIT },
                (_, i) => `History ${String(i).padStart(2, "0")}`,
            ),
        );
        assert.deepEqual(
            aliceHistory.scans.map((scan) => scan.completedAt.getTime()),
            Array.from({ length: SCAN_HISTORY_LIMIT }, (_, i) =>
                minutes(-i).getTime(),
            ),
        );
        // Only a scan with a preview image on disk gets a thumbnail.
        assert.deepEqual(
            aliceHistory.scans.map((scan) => scan.hasPreview),
            Array.from({ length: SCAN_HISTORY_LIMIT }, (_, i) => i === 0),
        );
        // Each user sees their own scans and nobody else's.
        assert.deepEqual(
            (await getProfileData(bDb, b.id)).scans.map((scan) => scan.id),
            [bobScan.id],
        );
        assert.deepEqual(await listRecentCompletedScans(bDb, a.id), []);
        assert.deepEqual(await listRecentCompletedScans(aDb, b.id), []);
        // A deleted scan leaves the list and the next newest takes its place.
        await db.scanJob.delete({ where: { id: finished[0].id } });
        assert.deepEqual(
            (await getProfileData(aDb, a.id)).scans.map((scan) => scan.id),
            finished.slice(1, SCAN_HISTORY_LIMIT + 1).map((scan) => scan.id),
        );
    } finally {
        if (oldHistoryStorage === undefined)
            delete process.env.SCAN_STORAGE_DIR;
        else process.env.SCAN_STORAGE_DIR = oldHistoryStorage;
        await rm(historyStorage, { recursive: true, force: true });
        await db.scanJob.deleteMany({
            where: { name: { startsWith: "History " } },
        });
    }
    assert.deepEqual((await getProfileData(aDb, a.id)).scans, []);
    const updatedProfile = await auth.api.updateUser({
        headers: new Headers({ cookie: a.cookie }),
        body: {
            name: "Alice Updated",
            image: "https://example.com/avatar.png",
            bio: "  Vintage finds.\nEspecially lamps.  ",
        },
        asResponse: true,
    });
    assert.equal(updatedProfile.status, 200);
    assert.deepEqual((await getProfileData(aDb, a.id)).user, {
        name: "Alice Updated",
        image: "https://example.com/avatar.png",
        bio: "Vintage finds.\nEspecially lamps.",
    });
    assert.equal((await getProfileData(bDb, b.id)).user.name, "Bob");
    assert.equal((await getProfileData(bDb, b.id)).user.bio, "");
    const oversizedBio = await auth.api.updateUser({
        headers: new Headers({ cookie: a.cookie }),
        body: { bio: "x".repeat(501) },
        asResponse: true,
    });
    assert.equal(oversizedBio.status, 400);
    assert.equal(
        (await getProfileData(aDb, a.id)).user.bio,
        "Vintage finds.\nEspecially lamps.",
    );
    await auth.api.updateUser({
        headers: new Headers({ cookie: a.cookie }),
        body: { name: "Alice", image: null, bio: "" },
    });
    assert.equal((await getProfileData(aDb, a.id)).user.image, null);
    assert.equal((await getProfileData(aDb, a.id)).user.bio, "");
    assert.equal((await bDb.wishlistItem.findMany()).length, 0);
    assert.equal(
        (await bDb.store.findMany({ where: { id: store } })).length,
        0,
    );
    await assert.rejects(() =>
        aDb.store.create({ data: { name: "Bypass", ownerId: a.id } }),
    );
    assert.equal(
        (await aDb.itemPlacement.deleteMany({ where: { itemId: item.id } }))
            .count,
        0,
    );
    assert.equal((await snapshot()).placements.length, 1);
    await assert.rejects(() =>
        aDb.item.update({
            where: { id: item.id },
            data: { store: { update: { ownerId: b.id } } },
        }),
    );
    const before = (await snapshot()).revision;
    await clientOperation(request(a.cookie), "item", {
        ...itemBody,
        id: item.id,
        name: "Updated lamp",
        requestId: randomUUID(),
    });
    const after = await snapshot();
    assert.ok(BigInt(after.revision) > BigInt(before));
    assert.equal(after.placements[0].name, "Updated lamp");
    const deletion = { id: store, requestId: randomUUID() };
    await rejects(
        () => clientOperation(request(b.cookie, "DELETE"), "stores", deletion),
        404,
    );
    assert.equal((await snapshot()).placements.length, 1);
    const deleted = await clientOperation(
        request(a.cookie, "DELETE"),
        "stores",
        deletion,
    );
    assert.deepEqual(
        await clientOperation(request(a.cookie, "DELETE"), "stores", deletion),
        deleted,
    );
    assert.equal((await snapshot()).placements.length, 0);
    // Deleting the store a stall shows also ends the claim on that stall.
    assert.deepEqual((await snapshot()).stalls, []);
    assert.ok(BigInt((await snapshot()).revision) > BigInt(after.revision));
    assert.equal(
        (await pool.query('SELECT id FROM item WHERE "storeId"=$1', [store]))
            .rowCount,
        0,
    );
    assert.equal((await aDb.wishlistItem.findMany()).length, 0);
    await create(); // Deleting a store frees a slot.
    await t.test(
        "world lock serializes overlapping placements in a stall",
        async () => {
            const aliceStore = await db.store.findFirstOrThrow({
                where: { ownerId: a.id },
            });
            await claim(a, "stall-1", aliceStore.id);
            const items = (await Promise.all(
                ["First", "Second"].map((name) =>
                    clientOperation(request(a.cookie), "item", {
                        storeId: aliceStore.id,
                        name,
                        details: "A concurrent placement",
                        externalUrl: "https://example.com/item",
                        imageAssetId: image,
                        requestId: randomUUID(),
                    }),
                ),
            )) as { id: string }[];
            const results = await Promise.allSettled(
                items.map((entry) =>
                    serverOperation(serverRequest(), "place", {
                        ...p,
                        itemId: entry.id,
                        requestId: randomUUID(),
                    }),
                ),
            );
            assert.equal(
                results.filter((r) => r.status === "fulfilled").length,
                1,
            );
            const failure = results.find((r) => r.status === "rejected");
            assert.equal(failure?.reason.code, "OCCUPIED");
            for (const entry of items)
                await clientOperation(request(a.cookie, "DELETE"), "item", {
                    id: entry.id,
                    storeId: aliceStore.id,
                    requestId: randomUUID(),
                });
            assert.equal((await release(a)).stallId, "stall-1");
        },
    );
    await t.test(
        "deleting an item waits for a stall being given up instead of deadlocking",
        async () => {
            const aliceStore = await db.store.findFirstOrThrow({
                where: { ownerId: a.id },
            });
            const item = (await clientOperation(request(a.cookie), "item", {
                storeId: aliceStore.id,
                name: "Deleted while the stall closes",
                details: "Lock order",
                externalUrl: "https://example.com/item",
                imageAssetId: image,
                requestId: randomUUID(),
            })) as { id: string };
            // Stands in for releaseStall: it holds the world, then saves the
            // stall's layout, which needs the item row.
            const releasing = await pool.connect();
            try {
                await releasing.query("BEGIN");
                await releasing.query(
                    "SELECT id FROM world_revision WHERE id=$1 FOR UPDATE",
                    [WORLD_ID],
                );
                const pid = (await releasing.query("SELECT pg_backend_pid()"))
                    .rows[0].pg_backend_pid;
                const deleting = clientOperation(
                    request(a.cookie, "DELETE"),
                    "item",
                    {
                        id: item.id,
                        storeId: aliceStore.id,
                        requestId: randomUUID(),
                    },
                );
                deleting.catch(() => undefined);
                // Wait until the delete is queued behind the world lock.
                for (let i = 0; ; i++) {
                    const waiting = await pool.query(
                        `SELECT 1 FROM pg_stat_activity
                         WHERE $1 = ANY(pg_blocking_pids(pid))`,
                        [pid],
                    );
                    if (waiting.rowCount) break;
                    assert.ok(i < 200, "The delete never waited for the world");
                    await new Promise((r) => setTimeout(r, 25));
                }
                await releasing.query(
                    `INSERT INTO stall_layout_item("itemId","storeId",surface,x,y,z,yaw)
                     VALUES($1,$2,'wall-back',0,0,0.06,0)`,
                    [item.id, aliceStore.id],
                );
                await releasing.query("COMMIT");
                assert.deepEqual(await deleting, { id: item.id });
            } finally {
                await releasing.query("ROLLBACK").catch(() => undefined);
                releasing.release();
            }
            assert.equal(
                await db.item.findUnique({ where: { id: item.id } }),
                null,
            );
            assert.equal(
                await db.stallLayoutItem.count({ where: { itemId: item.id } }),
                0,
            );
        },
    );
    await t.test(
        "a stall has one holder, a player has one stall, and only its store fits",
        async () => {
            const [aliceStore, otherStore] = await db.store.findMany({
                where: { ownerId: a.id },
                orderBy: { createdAt: "asc" },
            });
            const bobStore = duplicated[0].id;
            const revision = async () => BigInt((await snapshot()).revision);
            const code = (expected: string) => (e: unknown) =>
                (e as { code: string }).code === expected;
            for (const stall of ["stall-0", "stall-11", "stall-1x", "lobby"])
                await rejects(() => claim(a, stall, aliceStore.id), 422);
            // A stall can only show a store the player owns.
            await rejects(() => claim(b, "stall-3", aliceStore.id), 404);
            await rejects(
                () =>
                    serverOperation(serverRequest(), "claim", {
                        sessionId: "missing-session",
                        stallId: "stall-3",
                        storeId: bobStore,
                        requestId: randomUUID(),
                    }),
                401,
            );
            assert.deepEqual((await snapshot()).stalls, []);

            // Two players race for one stall: exactly one gets it.
            const before = await revision();
            const race = await Promise.allSettled([
                claim(a, "stall-3", aliceStore.id),
                claim(b, "stall-3", bobStore),
            ]);
            assert.equal(
                race.filter((r) => r.status === "fulfilled").length,
                1,
            );
            const lost = race.find((r) => r.status === "rejected");
            assert.equal(lost?.reason.status, 409);
            assert.equal(lost?.reason.code, "STALL_TAKEN");
            assert.ok((await revision()) > before);
            const [winner, loser] =
                race[0].status === "fulfilled" ? [a, b] : [b, a];
            const winnerStore = winner === a ? aliceStore.id : bobStore;
            const loserStore = winner === a ? bobStore : aliceStore.id;

            // One player races for several stalls: they end up with one.
            const greedy = await Promise.allSettled(
                ["stall-4", "stall-5", "stall-6", "stall-7"].map((stall) =>
                    claim(loser, stall, loserStore),
                ),
            );
            assert.equal(
                greedy.filter((r) => r.status === "fulfilled").length,
                1,
            );
            for (const result of greedy)
                if (result.status === "rejected")
                    assert.equal(result.reason.code, "ALREADY_CLAIMED");
            assert.equal(await db.stallClaim.count(), 2);
            await assert.rejects(
                () => claim(winner, "stall-8", winnerStore),
                code("ALREADY_CLAIMED"),
            );
            // Asking again for the stall you hold is not an error...
            assert.deepEqual(await claim(winner, "stall-3", winnerStore), {
                stallId: "stall-3",
                storeId: winnerStore,
                storeName: (
                    await db.store.findUniqueOrThrow({
                        where: { id: winnerStore },
                    })
                ).name,
                restored: 0,
            });
            // ...and one request ID always gets the same answer.
            assert.match((await release(loser)).stallId ?? "", /^stall-[4-7]$/);
            const key = randomUUID();
            const repeated = await Promise.all(
                Array.from({ length: 4 }, () =>
                    serverOperation(serverRequest(), "claim", {
                        sessionId: loser.sessionId,
                        stallId: "stall-4",
                        storeId: loserStore,
                        requestId: key,
                    }),
                ),
            );
            // (Compared by value: a replayed answer comes back from a JSON
            // column, which does not keep the order of its keys.)
            for (const answer of repeated)
                assert.deepEqual(answer, repeated[0]);

            // The game server sees who holds each stall; players only see
            // which one is theirs.
            const server = await snapshot();
            assert.deepEqual(
                server.stalls.map((s) => [s.stallId, s.userId, s.storeId]),
                [
                    ["stall-3", winner.id, winnerStore],
                    ["stall-4", loser.id, loserStore],
                ],
            );
            const seen = (await clientOperation(
                request(winner.cookie, "GET"),
                "world",
                {},
            )) as { stalls: Record<string, unknown>[] };
            assert.deepEqual(seen.stalls, [
                {
                    stallId: "stall-3",
                    storeName: server.stalls[0].storeName,
                    mine: true,
                    storeId: winnerStore,
                },
                {
                    stallId: "stall-4",
                    storeName: server.stalls[1].storeName,
                    mine: false,
                    storeId: null,
                },
            ]);

            // Only the holder can fill a stall, and only from the store it shows.
            await release(a);
            await claim(a, "stall-9", aliceStore.id);
            const make = async (storeId: string, name: string) =>
                (await clientOperation(request(a.cookie), "item", {
                    storeId,
                    name,
                    details: "Stall rules",
                    externalUrl: "https://example.com/item",
                    imageAssetId: image,
                    requestId: randomUUID(),
                })) as { id: string };
            const shown = await make(aliceStore.id, "From the stall's store");
            const other = await make(otherStore.id, "From another store");
            const place = (itemId: string, surfaceId: string) =>
                serverOperation(serverRequest(), "place", {
                    ...p,
                    itemId,
                    surfaceId,
                    requestId: randomUUID(),
                });
            const bobStall = (await snapshot()).stalls.find(
                (s) => s.userId === b.id,
            )?.stallId;
            assert.ok(bobStall);
            await assert.rejects(
                () => place(shown.id, `${bobStall}-wall-back`),
                code("NOT_YOUR_STALL"),
            );
            await assert.rejects(
                () => place(shown.id, "stall-10-wall-left"),
                code("NOT_YOUR_STALL"),
            );
            await assert.rejects(
                () => place(other.id, "stall-9-wall-back"),
                code("WRONG_STORE"),
            );
            await rejects(() => place(shown.id, "stall-12-wall-back"), 422);
            await place(shown.id, "stall-9-wall-right");
            assert.deepEqual(stallSurfaces("stall-9").sort(), [
                "stall-9-table-back",
                "stall-9-table-left",
                "stall-9-table-right",
                "stall-9-wall-back",
                "stall-9-wall-left",
                "stall-9-wall-right",
            ]);

            // Giving the stall up returns its items to the inventory and
            // frees it for someone else.
            const filled = await snapshot();
            assert.equal(filled.placements.length, 1);
            assert.deepEqual(await release(a), { stallId: "stall-9" });
            const emptied = await snapshot();
            assert.equal(emptied.placements.length, 0);
            assert.ok(BigInt(emptied.revision) > BigInt(filled.revision));
            assert.deepEqual(await release(a), { stallId: null });
            assert.ok(await db.item.findUnique({ where: { id: shown.id } }));
            await rejects(() => place(shown.id, "stall-9-wall-right"), 403);

            // The game server releases the stall of a player who has left.
            // (Claiming again put the item back where it was: see the layout
            // test below.)
            assert.equal(
                (await claim(a, "stall-9", aliceStore.id)).restored,
                1,
            );
            await assert.rejects(
                () => place(shown.id, "stall-9-wall-right"),
                code("ALREADY_PLACED"),
            );
            await rejects(
                () => serverOperation(request(a.cookie), "release-absent", {}),
                403,
            );
            assert.deepEqual(
                await serverOperation(serverRequest(), "release-absent", {
                    playerId: a.id,
                }),
                { stallId: "stall-9" },
            );
            assert.deepEqual(
                await serverOperation(serverRequest(), "release-absent", {
                    playerId: a.id,
                }),
                { stallId: null },
            );
            assert.equal((await snapshot()).placements.length, 0);
            assert.deepEqual(
                (await snapshot()).stalls.map((s) => s.userId),
                [b.id],
            );

            // The database itself refuses a second holder or a second stall.
            await claim(a, "stall-9", aliceStore.id);
            await assert.rejects(() =>
                pool.query(
                    'INSERT INTO stall_claim("stallId","userId","storeId") VALUES($1,$2,$3)',
                    ["stall-9", b.id, bobStore],
                ),
            );
            await assert.rejects(() =>
                pool.query(
                    'INSERT INTO stall_claim("stallId","userId","storeId") VALUES($1,$2,$3)',
                    ["stall-10", a.id, aliceStore.id],
                ),
            );
            for (const entry of [shown, other])
                await db.item.delete({ where: { id: entry.id } });
            await release(a);
            await release(b);
            assert.equal(await db.stallClaim.count(), 0);
        },
    );
    await t.test(
        "each store's stall layout is saved and put back",
        async () => {
            const [aliceStore, otherStore] = await db.store.findMany({
                where: { ownerId: a.id },
                orderBy: { createdAt: "asc" },
            });
            const scan = await db.scanJob.create({
                data: {
                    name: "Layout model",
                    status: "Completed",
                    glbPath: "layout/model.glb",
                    imagePaths: [],
                    ownerId: a.id,
                },
            });
            const details = {
                details: "Stall layout",
                externalUrl: "https://example.com/item",
            };
            const make = async (storeId: string, name: string, model = false) =>
                (await clientOperation(request(a.cookie), "item", {
                    ...details,
                    storeId,
                    name,
                    ...(model
                        ? { scanJobId: scan.id }
                        : { imageAssetId: image }),
                    requestId: randomUUID(),
                })) as { id: string };
            type Spot = {
                surface: string;
                x: number;
                y: number;
                z: number;
                yaw: number;
            };
            const place = (stall: string, itemId: string, spot: Spot) =>
                serverOperation(serverRequest(), "place", {
                    ...p,
                    ...spot,
                    surface: undefined,
                    surfaceId: `${stall}-${spot.surface}`,
                    itemId,
                    requestId: randomUUID(),
                });
            const shown = async () =>
                (await snapshot()).placements
                    .map((f) => [f.itemId, f.surfaceId, f.x, f.y, f.z, f.yaw])
                    .sort();
            const left = await make(aliceStore.id, "Left picture");
            const back = await make(aliceStore.id, "Back picture");
            const model = await make(aliceStore.id, "Table model", true);
            const spots = new Map<string, Spot>([
                [
                    left.id,
                    { surface: "wall-left", x: 1, y: 0.3, z: 0.06, yaw: 0 },
                ],
                [
                    back.id,
                    { surface: "wall-back", x: -1.2, y: -0.3, z: 0.06, yaw: 0 },
                ],
                [
                    model.id,
                    {
                        surface: "table-right",
                        x: 0.5,
                        y: 0.9,
                        z: 0.2,
                        yaw: Math.PI / 2,
                    },
                ],
            ]);
            const arranged = (stall: string, ids = [...spots.keys()]) =>
                ids
                    .map((id) => {
                        const spot = spots.get(id) as Spot;
                        return [
                            id,
                            `${stall}-${spot.surface}`,
                            spot.x,
                            spot.y,
                            spot.z,
                            spot.yaw,
                        ];
                    })
                    .sort();
            const saved = (storeId: string) =>
                db.stallLayoutItem.count({ where: { storeId } });

            // A store that has never been open has nothing to put back.
            assert.equal(
                (await claim(a, "stall-2", aliceStore.id)).restored,
                0,
            );
            for (const [id, spot] of spots) await place("stall-2", id, spot);
            assert.deepEqual(await shown(), arranged("stall-2"));
            assert.equal(await saved(aliceStore.id), 0);

            // Giving the stall up empties it and remembers the arrangement...
            await release(a);
            assert.deepEqual(await shown(), []);
            assert.equal(await saved(aliceStore.id), 3);

            // ...which comes back in whichever stall the store opens in next.
            // Repeating the request does not put anything back twice.
            const key = randomUUID();
            const answers = await Promise.all(
                Array.from({ length: 3 }, () =>
                    serverOperation(serverRequest(), "claim", {
                        sessionId: a.sessionId,
                        stallId: "stall-7",
                        storeId: aliceStore.id,
                        requestId: key,
                    }),
                ),
            );
            for (const answer of answers)
                assert.deepEqual(answer, {
                    stallId: "stall-7",
                    storeId: aliceStore.id,
                    storeName: aliceStore.name,
                    restored: 3,
                });
            assert.deepEqual(await shown(), arranged("stall-7"));
            const inventory = (await clientOperation(
                request(a.cookie, "GET"),
                "inventory",
                { storeId: aliceStore.id },
            )) as { items: { id: string; placementId: string | null }[] };
            for (const id of spots.keys())
                assert.ok(
                    inventory.items.find((entry) => entry.id === id)
                        ?.placementId,
                );

            // Each store keeps its own layout.
            await release(a);
            assert.equal(
                (await claim(a, "stall-7", otherStore.id)).restored,
                0,
            );
            assert.deepEqual(await shown(), []);
            const extra = await make(otherStore.id, "Other store's picture");
            const extraSpot = {
                surface: "wall-right",
                x: 0,
                y: 0,
                z: 0.06,
                yaw: 0,
            };
            await place("stall-7", extra.id, extraSpot);
            await release(a);
            assert.equal(await saved(aliceStore.id), 3);
            assert.equal(await saved(otherStore.id), 1);
            assert.equal(
                (await claim(a, "stall-5", aliceStore.id)).restored,
                3,
            );
            assert.deepEqual(await shown(), arranged("stall-5"));

            // Taking an item down by hand takes it out of the layout saved next.
            const frame = (await snapshot()).placements.find(
                (f) => f.itemId === back.id,
            );
            assert.ok(frame);
            await serverOperation(serverRequest(), "remove", {
                sessionId: a.sessionId,
                itemId: back.id,
                placementId: frame.id,
                revision: frame.revision,
                requestId: randomUUID(),
            });
            await release(a);
            assert.equal(await saved(aliceStore.id), 2);
            assert.equal(
                (await claim(a, "stall-5", otherStore.id)).restored,
                1,
            );
            assert.deepEqual(await shown(), [
                [extra.id, "stall-5-wall-right", 0, 0, 0.06, 0],
            ]);
            await release(a);
            // On a fast computer this test would use up the minute's claims.
            await db.marketRate.deleteMany({ where: { key: `${a.id}:stall` } });

            // An item that can no longer stand where it was stays in the
            // inventory: one was deleted, the other was saved on a wall and
            // has since become a model.
            await clientOperation(request(a.cookie, "DELETE"), "item", {
                id: model.id,
                storeId: aliceStore.id,
                requestId: randomUUID(),
            });
            await clientOperation(request(a.cookie), "item", {
                ...details,
                id: left.id,
                storeId: aliceStore.id,
                name: "Left picture",
                scanJobId: scan.id,
                requestId: randomUUID(),
            });
            assert.equal(
                (await claim(a, "stall-1", aliceStore.id)).restored,
                0,
            );
            assert.deepEqual(await shown(), []);
            await release(a);
            assert.equal(await saved(aliceStore.id), 0);

            // Saved rows are checked again when they are put back. Of two
            // pictures saved on top of each other only one returns; a spot off
            // the wall and another store's item are left out.
            const near = await make(aliceStore.id, "Overlapping picture");
            const far = await make(aliceStore.id, "Picture off the wall");
            const row = (itemId: string, x: number) =>
                pool.query(
                    'INSERT INTO stall_layout_item("itemId","storeId",surface,x,y,z,yaw) VALUES($1,$2,$3,$4,0,0.06,0) ON CONFLICT ("itemId") DO UPDATE SET "storeId"=EXCLUDED."storeId", surface=EXCLUDED.surface, x=EXCLUDED.x',
                    [itemId, aliceStore.id, "wall-back", x],
                );
            await row(back.id, 0);
            await row(near.id, 0.3);
            await row(far.id, 9);
            await row(extra.id, -2);
            assert.equal(
                (await claim(a, "stall-1", aliceStore.id)).restored,
                1,
            );
            const kept = await shown();
            assert.equal(kept.length, 1);
            assert.ok([back.id, near.id].includes(kept[0][0] as string));
            assert.equal(kept[0][1], "stall-1-wall-back");

            for (const entry of [left, back, near, far, extra])
                await db.item.delete({ where: { id: entry.id } });
            await db.scanJob.delete({ where: { id: scan.id } });
            await release(a);
            assert.equal(await db.stallLayoutItem.count(), 0);
            assert.equal(await db.stallClaim.count(), 0);
        },
    );
    await t.test(
        "a world the caller already has is answered with its revision alone",
        async () => {
            type World = {
                revision: string;
                accountId?: string;
                stalls?: { stallId: string; mine?: boolean }[];
            };
            const serverWorld = (body: Record<string, unknown>) =>
                serverOperation(
                    serverRequest(),
                    "world",
                    body,
                ) as Promise<World>;
            const view = (who: typeof a, body: Record<string, unknown>) =>
                clientOperation(
                    request(who.cookie, "GET"),
                    "world",
                    body,
                ) as Promise<World>;
            // The SQL run by `fn`, on any connection.
            const queries = async (fn: () => Promise<unknown>) => {
                const seen: string[] = [];
                const original = Client.prototype.query;
                Client.prototype.query = function (
                    this: Client,
                    ...args: unknown[]
                ) {
                    const [first] = args as [string | { text: string }];
                    seen.push(typeof first === "string" ? first : first.text);
                    return Reflect.apply(original, this, args);
                } as typeof original;
                try {
                    await fn();
                } finally {
                    Client.prototype.query = original;
                }
                return seen;
            };
            const store = await db.store.create({
                data: { ownerId: a.id, name: "Unchanged" },
            });
            // The tests before this one used up Alice's claims for the minute.
            await db.marketRate.deleteMany({ where: { key: `${a.id}:stall` } });
            const make = async (name: string) =>
                (await clientOperation(request(a.cookie), "item", {
                    storeId: store.id,
                    name,
                    details: "World revision",
                    externalUrl: "https://example.com/item",
                    imageAssetId: image,
                    requestId: randomUUID(),
                })) as { id: string };
            const item = await make("Shown");
            await claim(a, "stall-1", store.id);
            await serverOperation(serverRequest(), "place", {
                ...p,
                itemId: item.id,
                surfaceId: "stall-1-wall-back",
                sessionId: a.sessionId,
                requestId: randomUUID(),
            });

            // The game server.
            const { revision } = await serverWorld({});
            assert.deepEqual(await serverWorld({ revision }), { revision });
            const asked = await queries(() => serverWorld({ revision }));
            assert.equal(asked.length, 1, asked.join("\n"));
            for (const old of [
                String(BigInt(revision) - BigInt(1)),
                String(BigInt(revision) + BigInt(1)),
                "",
                "-1",
                {},
                [revision, revision],
            ])
                assert.equal(
                    (await serverWorld({ revision: old })).stalls?.length,
                    1,
                    JSON.stringify(old),
                );

            // A player: only for the view made for their own account.
            const mine = { revision, viewer: a.id };
            assert.deepEqual(await view(a, mine), {
                revision,
                accountId: a.id,
            });
            const read = await queries(() => view(a, mine));
            assert.ok(
                read.every((sql) => !/item_placement|stall_claim/.test(sql)),
            );
            const others = await view(b, mine);
            assert.equal(others.accountId, b.id);
            assert.equal(others.stalls?.[0].mine, false);
            assert.equal((await view(a, { revision })).stalls?.[0].mine, true);
            await rejects(
                () => clientOperation(request("", "GET"), "world", mine),
                401,
            );
            await db.user.update({
                where: { id: a.id },
                data: { approved: false },
            });
            await rejects(() => view(a, mine), 403);
            await db.user.update({
                where: { id: a.id },
                data: { approved: true },
            });

            // Everything that changes a snapshot raises the revision, so the
            // copy from before it is never called current.
            let before = await view(a, {});
            const changes = async (
                what: string,
                fn: () => Promise<unknown>,
            ) => {
                await fn();
                const after = await view(a, {
                    revision: before.revision,
                    viewer: a.id,
                });
                assert.ok(after.stalls, what);
                assert.notEqual(after.revision, before.revision, what);
                before = after;
            };
            await changes("editing an item", () =>
                db.item.update({
                    where: { id: item.id },
                    data: { name: "Renamed" },
                }),
            );
            await changes("renaming a store", () =>
                db.store.update({
                    where: { id: store.id },
                    data: { name: "Renamed" },
                }),
            );
            await changes("deleting an item", () =>
                db.item.delete({ where: { id: item.id } }),
            );
            await changes("giving up a stall", () => release(a));
            assert.deepEqual(before.stalls, []);
            await changes("claiming one", () => claim(a, "stall-1", store.id));
            await changes("deleting its store", () =>
                db.store.delete({ where: { id: store.id } }),
            );
            assert.deepEqual(before.stalls, []);
            // The holder's account goes, and the claim with it.
            const leaver = await db.user.create({
                data: {
                    id: randomUUID(),
                    name: "Leaver",
                    email: "leaver@example.test",
                },
            });
            const theirs = await db.store.create({
                data: { ownerId: leaver.id, name: "Closing" },
            });
            await changes("another player's claim", () =>
                db.stallClaim.create({
                    data: {
                        stallId: "stall-2",
                        userId: leaver.id,
                        storeId: theirs.id,
                    },
                }),
            );
            await changes("deleting an account", () =>
                db.user.delete({ where: { id: leaver.id } }),
            );
            assert.deepEqual(before.stalls, []);
        },
    );
    await t.test(
        "pictures come at the game's size and are kept until they change",
        async () => {
            const { cleanupMedia, upload } = await import("@/lib/market/media");
            const images = await import("@/app/api/media/[id]/route");
            const previousRoot = process.env.MEDIA_ROOT;
            const mediaRoot = await mkdtemp(join(tmpdir(), "thrift-copies-"));
            process.env.MEDIA_ROOT = mediaRoot;
            const send = async (
                width: number,
                height: number,
                owner = b.id,
            ) => {
                const form = new FormData();
                const picture = await sharp({
                    create: { width, height, channels: 3, background: "teal" },
                })
                    .png()
                    .toBuffer();
                form.set("image", new File([new Uint8Array(picture)], "p.png"));
                return (
                    await upload(
                        new Request(`${origin}/api/market/upload`, {
                            method: "POST",
                            body: form,
                        }),
                        owner,
                    )
                ).id;
            };
            const attach = (imageAssetId: string) =>
                db.item.create({
                    data: { name: "Picture", details: "Copies", imageAssetId },
                });
            const get = (id: string, query = "", known?: string) =>
                images.GET(
                    new Request(`${origin}/api/media/${id}${query}`, {
                        headers: known ? { "if-none-match": known } : {},
                    }),
                    { params: Promise.resolve({ id }) },
                );
            const size = async (response: Response) => {
                assert.equal(response.status, 200);
                const { width, height } = await sharp(
                    Buffer.from(await response.arrayBuffer()),
                ).metadata();
                return [width, height];
            };
            const made: string[] = [];
            try {
                const big = await send(2000, 1500);
                const small = await send(1024, 300);
                made.push(big, small);
                assert.deepEqual(
                    (await readdir(mediaRoot)).sort(),
                    [
                        `${big}.webp`,
                        `${big}.frame.webp`,
                        `${big}.thumb.webp`,
                        `${small}.webp`,
                        `${small}.thumb.webp`,
                    ].sort(),
                );
                // Not on an item yet, so not for anyone to see.
                for (const query of ["", "?frame=1", "?thumb=1"])
                    assert.equal((await get(big, query)).status, 404);
                await attach(big);
                await attach(small);
                assert.deepEqual(await size(await get(big)), [2000, 1500]);
                assert.deepEqual(
                    await size(await get(big, "?frame=1")),
                    [1024, 768],
                );
                assert.deepEqual(
                    await size(await get(big, "?thumb=1")),
                    [256, 192],
                );
                assert.deepEqual(
                    await size(await get(small, "?frame=1")),
                    [1024, 300],
                );

                // The browser keeps a picture, but asks before each use.
                const first = await get(big, "?frame=1");
                const tag = first.headers.get("etag") ?? "";
                assert.match(tag, /^"[^"]+"$/);
                assert.equal(
                    first.headers.get("cache-control"),
                    "private, no-cache",
                );
                for (const known of [tag, `W/${tag}`, `"other", ${tag}`]) {
                    const again = await get(big, "?frame=1", known);
                    assert.equal(again.status, 304, known);
                    assert.equal(again.headers.get("etag"), tag);
                    assert.equal((await again.arrayBuffer()).byteLength, 0);
                }
                assert.equal((await get(big, "?frame=1", '"x"')).status, 200);
                assert.equal((await get(big, "", tag)).status, 200);
                // Taken off its item, it is refused whatever the browser has.
                await db.item.deleteMany({ where: { imageAssetId: big } });
                assert.equal((await get(big, "?frame=1", tag)).status, 404);
                await attach(big);

                // An upload from before there were copies for the game.
                await rm(join(mediaRoot, `${big}.frame.webp`));
                assert.deepEqual(
                    await size(await get(big, "?frame=1")),
                    [2000, 1500],
                );

                // An upload that cannot be recorded leaves no files behind,
                // and the cleanup job takes every copy of an old one.
                const files = await readdir(mediaRoot);
                await assert.rejects(() => send(2000, 1500, "nobody"));
                assert.deepEqual(await readdir(mediaRoot), files);
                const orphan = randomUUID();
                const old = new Date(Date.now() - 25 * 3600000);
                for (const copy of ["", ".frame", ".thumb", ".other"]) {
                    const file = join(mediaRoot, `${orphan}${copy}.webp`);
                    await writeFile(file, "old");
                    await utimes(file, old, old);
                }
                await cleanupMedia();
                assert.deepEqual(
                    (await readdir(mediaRoot)).sort(),
                    [...files, `${orphan}.other.webp`].sort(),
                );
            } finally {
                await db.item.deleteMany({
                    where: { imageAssetId: { in: made } },
                });
                await db.imageAsset.deleteMany({ where: { id: { in: made } } });
                if (previousRoot === undefined) delete process.env.MEDIA_ROOT;
                else process.env.MEDIA_ROOT = previousRoot;
                await rm(mediaRoot, { recursive: true, force: true });
            }
        },
    );
    await t.test(
        "HTTP adapters preserve JSON, errors and image delivery",
        async () => {
            const market = await import("@/app/api/market/[...path]/route");
            const images = await import("@/app/api/media/[id]/route");
            const previousRoot = process.env.MEDIA_ROOT;
            const mediaRoot = await mkdtemp(
                join(tmpdir(), "thrift-procedure-http-"),
            );
            process.env.MEDIA_ROOT = mediaRoot;
            let imageId: string | undefined;
            const call = (
                op: string,
                body: Record<string, unknown>,
                cookie = b.cookie,
                requestOrigin = origin,
            ) =>
                market.POST(
                    new Request(`${origin}/api/market/${op}`, {
                        method: "POST",
                        headers: {
                            cookie,
                            origin: requestOrigin,
                            "content-type": "application/json",
                        },
                        body: JSON.stringify(body),
                    }),
                    { params: Promise.resolve({ path: op.split("/") }) },
                );
            try {
                assert.equal(
                    (
                        await call(
                            "stores",
                            { name: "Invalid origin", requestId: randomUUID() },
                            b.cookie,
                            "https://other.test",
                        )
                    ).status,
                    403,
                );
                assert.equal(
                    (
                        await call(
                            "stores",
                            { name: "No session", requestId: randomUUID() },
                            "",
                        )
                    ).status,
                    401,
                );
                assert.equal((await call("server/world", {})).status, 403);
                // Names every object inherits are not operations.
                for (const op of ["constructor", "toString", "__proto__"]) {
                    const unknown = await call(op, {});
                    assert.equal(unknown.status, 405, op);
                    assert.equal(
                        (await unknown.json()).code,
                        "METHOD_NOT_ALLOWED",
                    );
                }
                const invalid = await call("item", {
                    storeId: duplicated[0].id,
                    requestId: randomUUID(),
                });
                assert.equal(invalid.status, 422);
                assert.equal((await invalid.json()).code, "INVALID_INPUT");
                const form = new FormData();
                form.set(
                    "image",
                    new File(
                        [
                            new Uint8Array(
                                await sharp({
                                    create: {
                                        width: 16,
                                        height: 16,
                                        channels: 3,
                                        background: "red",
                                    },
                                })
                                    .png()
                                    .toBuffer(),
                            ),
                        ],
                        "picture.png",
                        { type: "image/png" },
                    ),
                );
                const upload = await market.POST(
                    new Request(`${origin}/api/market/upload`, {
                        method: "POST",
                        headers: { cookie: b.cookie, origin },
                        body: form,
                    }),
                    { params: Promise.resolve({ path: ["upload"] }) },
                );
                assert.equal(upload.status, 200);
                imageId = (await upload.json()).id as string;
                // An account that has uploaded a day's worth is refused
                // before its upload is read; older uploads do not count.
                const { DAILY_UPLOAD_LIMIT } = await import(
                    "@/lib/market/media"
                );
                const recent = Number(
                    (
                        await pool.query(
                            `SELECT count(*) FROM image_asset WHERE "ownerId"=$1
                             AND "createdAt" > timezone('utc', now()) - interval '24 hours'`,
                            [b.id],
                        )
                    ).rows[0].count,
                );
                const filler = `limit-${randomUUID()}`;
                const fill = (count: number, age: string) =>
                    pool.query(
                        `INSERT INTO image_asset
                         SELECT $1 || n, $2, $1 || n, 'image/webp', 1, 1, 1,
                                timezone('utc', now()) - $4::interval
                         FROM generate_series(1, $3) AS n`,
                        [`${filler}-${age}-`, b.id, count, age],
                    );
                await fill(5, "25 hours");
                await fill(DAILY_UPLOAD_LIMIT - recent - 1, "1 hour");
                const another = () =>
                    market.POST(
                        new Request(`${origin}/api/market/upload`, {
                            method: "POST",
                            headers: { cookie: b.cookie, origin },
                            body: form,
                        }),
                        { params: Promise.resolve({ path: ["upload"] }) },
                    );
                const last = await another();
                assert.equal(last.status, 200);
                const lastId = (await last.json()).id as string;
                const refused = await another();
                assert.equal(refused.status, 429);
                assert.equal((await refused.json()).code, "UPLOAD_LIMIT");
                await db.imageAsset.deleteMany({
                    where: {
                        OR: [{ id: lastId }, { id: { startsWith: filler } }],
                    },
                });
                const body = {
                    storeId: duplicated[0].id,
                    name: "HTTP item",
                    details: "Procedure adapter test",
                    externalUrl: "https://example.com/listing",
                    imageAssetId: imageId,
                    requestId: randomUUID(),
                };
                const saved = await call("item", body);
                assert.equal(saved.status, 200);
                const item = await saved.json();
                assert.deepEqual(await (await call("item", body)).json(), item);
                // An item at every field's limit, in characters that take
                // three bytes in UTF-8, fits, even with every character sent
                // as a \u escape. Other requests stay small.
                const raw = (op: string, text: string) =>
                    market.POST(
                        new Request(`${origin}/api/market/${op}`, {
                            method: "POST",
                            headers: {
                                cookie: b.cookie,
                                origin,
                                "content-type": "application/json",
                            },
                            body: text,
                        }),
                        { params: Promise.resolve({ path: [op] }) },
                    );
                // The reported case: Chinese text at every limit, sent as
                // plain UTF-8, is over 16 KiB.
                const longest = {
                    storeId: duplicated[0].id,
                    name: "店".repeat(120),
                    details: "品".repeat(5000),
                    externalUrl: `https://example.com/${"a".repeat(2028)}`,
                    imageAssetId: imageId,
                    requestId: randomUUID(),
                };
                const plainText = JSON.stringify(longest);
                assert.ok(Buffer.byteLength(plainText) > 16384);
                const plain = await raw("item", plainText);
                assert.equal(plain.status, 200, await plain.clone().text());
                assert.equal(
                    (
                        await pool.query(
                            "SELECT details FROM item WHERE id=$1",
                            [(await plain.json()).id],
                        )
                    ).rows[0].details,
                    longest.details,
                );
                // The worst case: emoji (one character each, two UTF-16
                // units), every one sent as \u escapes.
                const emoji = {
                    ...longest,
                    name: "🛍".repeat(120),
                    details: "🧸".repeat(5000),
                    requestId: randomUUID(),
                };
                const escaped = JSON.stringify(emoji).replace(
                    /[^ -~]/g,
                    (c) =>
                        `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`,
                );
                assert.ok(escaped.length > 60000);
                const fits = await raw("item", escaped);
                assert.equal(fits.status, 200, await fits.clone().text());
                assert.equal(
                    (
                        await pool.query(
                            "SELECT details FROM item WHERE id=$1",
                            [(await fits.json()).id],
                        )
                    ).rows[0].details,
                    emoji.details,
                );
                const huge = await raw(
                    "item",
                    JSON.stringify({ ...longest, pad: "x".repeat(140000) }),
                );
                assert.equal((await huge.json()).code, "REQUEST_TOO_LARGE");
                const bigStore = await raw(
                    "stores",
                    JSON.stringify({
                        name: "Big",
                        pad: "x".repeat(20000),
                        requestId: randomUUID(),
                    }),
                );
                assert.equal((await bigStore.json()).code, "REQUEST_TOO_LARGE");
                const inventory = await market.GET(
                    new Request(
                        `${origin}/api/market/inventory?storeId=${duplicated[0].id}`,
                        { headers: { cookie: b.cookie } },
                    ),
                    { params: Promise.resolve({ path: ["inventory"] }) },
                );
                assert.equal(
                    inventory.headers.get("cache-control"),
                    "no-store",
                );
                const data = await inventory.json();
                assert.equal(data.accountId, b.id);
                assert.equal(
                    data.items.find(
                        (entry: { id: string }) => entry.id === item.id,
                    ).imageAssetId,
                    imageId,
                );
                const image = await images.GET(
                    new Request(`${origin}/api/media/${imageId}?thumb=1`),
                    { params: Promise.resolve({ id: imageId }) },
                );
                assert.equal(image.status, 200);
                assert.equal(image.headers.get("content-type"), "image/webp");
                assert.equal(
                    (
                        await sharp(
                            Buffer.from(await image.arrayBuffer()),
                        ).metadata()
                    ).format,
                    "webp",
                );
            } finally {
                if (imageId) {
                    await db.item.deleteMany({
                        where: { imageAssetId: imageId },
                    });
                    await db.imageAsset.deleteMany({ where: { id: imageId } });
                }
                if (previousRoot === undefined) delete process.env.MEDIA_ROOT;
                else process.env.MEDIA_ROOT = previousRoot;
                await rm(mediaRoot, { recursive: true, force: true });
            }
        },
    );
    await t.test(
        "active scans cancel/delete safely and expire without a dispatcher",
        async () => {
            const scans = await import("@/app/api/scan/[id]/route");
            const transfers = await import(
                "@/app/api/scan-transfer/[id]/[file]/route"
            );
            const { expireScans } = await import("@/lib/scan-lifecycle");
            const { createHmac } = await import("node:crypto");
            const storage = await mkdtemp(
                join(tmpdir(), "thrift-cancel-test-"),
            );
            const oldStorage = process.env.SCAN_STORAGE_DIR;
            const oldSecret = process.env.SCAN_TRANSFER_SECRET;
            process.env.SCAN_STORAGE_DIR = storage;
            process.env.SCAN_TRANSFER_SECRET = "s".repeat(32);
            const make = (
                status: "Pending" | "Processing" | "Completed" = "Processing",
            ) =>
                db.scanJob.create({
                    data: {
                        name: "Cancel test",
                        ownerId: b.id,
                        status,
                        progress: 1,
                        imagePaths: [],
                    },
                });
            const ctx = (id: string) => ({ params: Promise.resolve({ id }) });
            const req = (id: string, method: string, cookie = b.cookie) =>
                new NextRequest(`${origin}/api/scan/${id}`, {
                    method,
                    headers: { cookie, origin },
                });
            try {
                for (const status of ["Pending", "Processing"] as const) {
                    const job = await make(status);
                    assert.equal(
                        (await scans.POST(req(job.id, "POST", ""), ctx(job.id)))
                            .status,
                        401,
                    );
                    assert.equal(
                        (
                            await scans.POST(
                                req(job.id, "POST", a.cookie),
                                ctx(job.id),
                            )
                        ).status,
                        404,
                    );
                    assert.equal(
                        (
                            await scans.DELETE(
                                req(job.id, "DELETE", a.cookie),
                                ctx(job.id),
                            )
                        ).status,
                        404,
                    );
                    assert.equal(
                        (await scans.POST(req(job.id, "POST"), ctx(job.id)))
                            .status,
                        204,
                    );
                    assert.equal(
                        (await scans.POST(req(job.id, "POST"), ctx(job.id)))
                            .status,
                        204,
                    );
                    assert.equal(
                        (
                            await db.scanJob.findUniqueOrThrow({
                                where: { id: job.id },
                            })
                        ).status,
                        "Cancelled",
                    );
                    assert.equal(
                        (await scans.DELETE(req(job.id, "DELETE"), ctx(job.id)))
                            .status,
                        204,
                    );
                }
                const active = await make();
                await db.scanRunpodDispatch.create({
                    data: {
                        jobId: active.id,
                        remoteId: "remote-test",
                        expiresAt: new Date(Date.now() + 3600000),
                    },
                });
                await mkdir(join(storage, active.id));
                await writeFile(join(storage, active.id, "photo.jpg"), "photo");
                assert.equal(
                    (
                        await scans.DELETE(
                            req(active.id, "DELETE"),
                            ctx(active.id),
                        )
                    ).status,
                    204,
                );
                assert.equal(
                    (
                        await db.scanRunpodDispatch.findUniqueOrThrow({
                            where: { jobId: active.id },
                        })
                    ).remoteId,
                    "remote-test",
                );
                await assert.rejects(
                    readFile(join(storage, active.id, "photo.jpg")),
                );

                const finished = await make("Completed");
                assert.equal(
                    (
                        await scans.POST(
                            req(finished.id, "POST"),
                            ctx(finished.id),
                        )
                    ).status,
                    409,
                );

                const stalled = await make();
                await db.scanRunpodDispatch.create({
                    data: {
                        jobId: stalled.id,
                        createdAt: new Date(Date.now() - 240000),
                        expiresAt: new Date(Date.now() + 3600000),
                    },
                });
                await expireScans(a.id);
                assert.equal(
                    (
                        await db.scanJob.findUniqueOrThrow({
                            where: { id: stalled.id },
                        })
                    ).status,
                    "Processing",
                );
                await expireScans(b.id);
                assert.equal(
                    (
                        await db.scanJob.findUniqueOrThrow({
                            where: { id: stalled.id },
                        })
                    ).status,
                    "Failed",
                );

                // Cancel AFTER transfer authorization, while its body is streaming.
                const uploading = await make();
                const expires = String(Math.floor(Date.now() / 1000) + 3600);
                const token = createHmac("sha256", "s".repeat(32))
                    .update(`PUT\n${uploading.id}\nmodel.glb\n${expires}`)
                    .digest("hex");
                const body = new ReadableStream<Uint8Array>(
                    {
                        async pull(controller) {
                            assert.equal(
                                (
                                    await scans.POST(
                                        req(uploading.id, "POST"),
                                        ctx(uploading.id),
                                    )
                                ).status,
                                204,
                            );
                            controller.enqueue(
                                new TextEncoder().encode("glTFtest"),
                            );
                            controller.close();
                        },
                    },
                    { highWaterMark: 0 },
                );
                const response = await transfers.PUT(
                    new Request(
                        `${origin}/api/scan-transfer/${uploading.id}/model.glb?expires=${expires}&token=${token}`,
                        {
                            method: "PUT",
                            body,
                            duplex: "half",
                        } as RequestInit,
                    ),
                    {
                        params: Promise.resolve({
                            id: uploading.id,
                            file: "model.glb",
                        }),
                    },
                );
                assert.equal(response.status, 403);
                await assert.rejects(
                    readFile(join(storage, uploading.id, "model.glb")),
                );
            } finally {
                if (oldStorage === undefined)
                    delete process.env.SCAN_STORAGE_DIR;
                else process.env.SCAN_STORAGE_DIR = oldStorage;
                if (oldSecret === undefined)
                    delete process.env.SCAN_TRANSFER_SECRET;
                else process.env.SCAN_TRANSFER_SECRET = oldSecret;
                await rm(storage, { recursive: true, force: true });
            }
        },
    );
    await t.test(
        "waiting scans expire with a stopped worker, not behind a live one",
        async () => {
            const { expireScans } = await import("@/lib/scan-lifecycle");
            const make = (status: "Pending" | "Processing" | "Completed") =>
                db.scanJob.create({
                    data: {
                        name: "Expiry test",
                        ownerId: b.id,
                        status,
                        progress: 1,
                        imagePaths: ["expiry/0.jpg"],
                    },
                });
            const status = async (id: string) =>
                (await db.scanJob.findUniqueOrThrow({ where: { id } })).status;
            // Last touched this long ago, in the UTC the app stores.
            const touch = (hours: number, ids?: string[]) =>
                pool.query(
                    `UPDATE scan_job SET "updatedAt" = timezone('utc', now()) - make_interval(hours => $2)
                     WHERE $1::text[] IS NULL OR id = ANY($1)`,
                    [ids ?? null, hours],
                );
            // Nothing from the earlier tests may pass for a live worker.
            await touch(2);
            const running = await make("Processing");
            const waiting = await make("Pending");
            await touch(2, [running.id, waiting.id]);
            await expireScans(a.id);
            assert.equal(await status(running.id), "Failed");
            assert.equal(await status(waiting.id), "Failed");
            // The ORM leaves updatedAt alone on a bulk update today. Should it
            // start stamping them, a job failed from the web must still not
            // pass for the worker's own doing.
            await touch(0, [running.id]);
            const later = await make("Pending");
            await touch(2, [later.id]);
            await expireScans(a.id);
            assert.equal(await status(later.id), "Failed");
            // A worker that finished something recently is alive: keep waiting.
            await make("Completed");
            const queued = await make("Pending");
            await touch(2, [queued.id]);
            await expireScans(a.id);
            assert.equal(await status(queued.id), "Pending");

            // An upload whose photos never arrived is removed once it is
            // older than any upload can take (Node ends a request after 5
            // minutes), with its folder, whether or not a worker is busy, so
            // it does not hold the member's scan places for long.
            const storage = await mkdtemp(join(tmpdir(), "thrift-abandoned-"));
            const oldStorage = process.env.SCAN_STORAGE_DIR;
            process.env.SCAN_STORAGE_DIR = storage;
            try {
                const empty = () =>
                    db.scanJob.create({
                        data: { name: "Expiry test", ownerId: b.id },
                    });
                const abandoned = await empty();
                const uploading = await empty();
                const created = (minutes: number, ids: string[]) =>
                    pool.query(
                        `UPDATE scan_job SET "createdAt" = timezone('utc', now()) - make_interval(mins => $2)
                         WHERE id = ANY($1)`,
                        [ids, minutes],
                    );
                await created(15, [abandoned.id, queued.id]);
                await created(4, [uploading.id]);
                await mkdir(join(storage, abandoned.id));
                await writeFile(join(storage, abandoned.id, "01.jpg"), "photo");
                await expireScans(a.id);
                assert.equal(
                    await db.scanJob.findUnique({
                        where: { id: abandoned.id },
                    }),
                    null,
                );
                await assert.rejects(readdir(join(storage, abandoned.id)));
                assert.equal(await status(uploading.id), "Pending");
                assert.equal(await status(queued.id), "Pending");
            } finally {
                if (oldStorage === undefined)
                    delete process.env.SCAN_STORAGE_DIR;
                else process.env.SCAN_STORAGE_DIR = oldStorage;
                await rm(storage, { recursive: true, force: true });
            }
            await db.scanJob.deleteMany({ where: { name: "Expiry test" } });
        },
    );
    await t.test(
        "a scan upload needs an approved account and is bounded in size",
        async () => {
            const scans = await import("@/app/api/scan/route");
            const { SCAN_MAX_UPLOAD_BYTES } = await import("@/lib/scan-config");
            const storage = await mkdtemp(join(tmpdir(), "thrift-upload-"));
            const saved = {
                storage: process.env.SCAN_STORAGE_DIR,
                backend: process.env.SCAN_BACKEND,
            };
            process.env.SCAN_STORAGE_DIR = storage;
            // Rows only: nothing is pushed to a Redis queue.
            process.env.SCAN_BACKEND = "runpod";
            const jobs = () => db.scanJob.count({ where: { ownerId: b.id } });
            const post = (init: RequestInit) =>
                scans.POST(
                    new NextRequest(`${origin}/api/scan`, {
                        method: "POST",
                        ...init,
                        headers: { cookie: b.cookie, origin, ...init.headers },
                    } as ConstructorParameters<typeof NextRequest>[1]),
                );
            const photos = (name = "Upload test") => {
                const form = new FormData();
                form.set("name", name);
                for (let i = 0; i < 3; i++)
                    form.append(
                        "photos",
                        new File([new Uint8Array([i])], `${i}.jpg`, {
                            type: "image/jpeg",
                        }),
                    );
                return form;
            };
            try {
                const before = await jobs();
                await pool.query(
                    `UPDATE "user" SET approved = false WHERE id = $1`,
                    [b.id],
                );
                try {
                    assert.equal((await post({ body: photos() })).status, 403);
                } finally {
                    await pool.query(
                        `UPDATE "user" SET approved = true WHERE id = $1`,
                        [b.id],
                    );
                }
                // Said to be too big: refused before the body is read.
                const declared = await post({
                    body: "x",
                    headers: {
                        "content-type": "multipart/form-data; boundary=x",
                        "content-length": String(SCAN_MAX_UPLOAD_BYTES + 1),
                    },
                });
                assert.equal(declared.status, 413);
                // Sent without a length and too big: cut off.
                let sent = 0;
                const chunk = new Uint8Array(1024 * 1024);
                const streamed = await post({
                    body: new ReadableStream<Uint8Array>({
                        pull(controller) {
                            if (sent > SCAN_MAX_UPLOAD_BYTES + chunk.length)
                                controller.close();
                            else {
                                sent += chunk.length;
                                controller.enqueue(chunk);
                            }
                        },
                    }),
                    duplex: "half",
                    headers: {
                        "content-type": "multipart/form-data; boundary=x",
                    },
                } as RequestInit);
                assert.equal(streamed.status, 413);
                assert.ok(sent <= SCAN_MAX_UPLOAD_BYTES + 2 * chunk.length);
                assert.equal(await jobs(), before);
                // An ordinary upload still goes through. Its name is cut to
                // 80 characters without splitting an emoji.
                const longName = `${"a".repeat(79)}😀b`;
                const accepted = await post({ body: photos(longName) });
                assert.equal(
                    accepted.status,
                    201,
                    await accepted.clone().text(),
                );
                const { id } = await accepted.json();
                const saved = await db.scanJob.findUniqueOrThrow({
                    where: { id },
                });
                assert.equal(saved.imagePaths.length, 3);
                assert.equal(saved.name, `${"a".repeat(79)}😀`);
                assert.equal((await readdir(join(storage, id))).length, 3);
                await db.scanJob.delete({ where: { id } });

                // Many uploads at the same moment: only as many bodies are
                // read as the member may have scans in progress. The rest are
                // refused before a byte of theirs is taken in.
                const { SCAN_MAX_ACTIVE_PER_USER } = await import(
                    "@/lib/scan-config"
                );
                const encoded = new Response(photos());
                const type = encoded.headers.get("content-type") as string;
                const bytes = new Uint8Array(await encoded.arrayBuffer());
                let reading = 0;
                let release = () => {};
                const gate = new Promise<void>((resolve) => {
                    release = resolve;
                });
                const slow = () => {
                    let done = false;
                    return new ReadableStream<Uint8Array>(
                        {
                            async pull(controller) {
                                if (done) return controller.close();
                                done = true;
                                reading++;
                                await gate;
                                controller.enqueue(bytes);
                            },
                        },
                        { highWaterMark: 0 },
                    );
                };
                const sending = Array.from({ length: 5 }, () =>
                    post({
                        body: slow(),
                        duplex: "half",
                        headers: {
                            "content-type": type,
                            "content-length": String(bytes.length),
                        },
                    } as RequestInit),
                );
                const refusedEarly = await Promise.race([
                    Promise.all(sending),
                    new Promise((r) => setTimeout(r, 1500, "waiting")),
                ]);
                assert.equal(refusedEarly, "waiting");
                assert.equal(reading, SCAN_MAX_ACTIVE_PER_USER);
                release();
                const answers = (await Promise.all(sending)).map(
                    (r) => r.status,
                );
                assert.deepEqual(
                    answers.filter((code) => code === 201).length,
                    SCAN_MAX_ACTIVE_PER_USER,
                );
                assert.deepEqual(
                    answers.filter((code) => code === 429).length,
                    5 - SCAN_MAX_ACTIVE_PER_USER,
                );
                assert.equal(await jobs(), before + SCAN_MAX_ACTIVE_PER_USER);
                await db.scanJob.deleteMany({
                    where: { ownerId: b.id, name: "Upload test" },
                });

                // The whole server takes in only so many bytes at once, and
                // one member's uploads at most half of them.
                await db.marketRate.deleteMany({
                    where: { key: `${b.id}:scan-upload` },
                });
                const { uploadBytesAtOnce, uploadRoom, UPLOAD_BYTES_AT_ONCE } =
                    await import("@/lib/scan-request");
                const GB = 1024 ** 3;
                const largest = (ceiling: number) =>
                    Math.floor(
                        uploadBytesAtOnce(ceiling, 16 * GB) /
                            SCAN_MAX_UPLOAD_BYTES,
                    );
                assert.deepEqual(
                    [0.5, 1, 2, 4].map((size) => largest(size * GB)),
                    [1, 1, 2, 5],
                );
                // No ceiling: Node answers 0 or a number beyond any computer.
                assert.deepEqual([0, 2 ** 64].map(largest), [2, 2]);
                const fill = (who: string) => {
                    const room = uploadRoom(who, SCAN_MAX_UPLOAD_BYTES);
                    assert.ok(typeof room === "object", String(room));
                    return room;
                };
                const small = (length = bytes.length) =>
                    post({
                        body: bytes,
                        headers: {
                            "content-type": type,
                            "content-length": String(length),
                        },
                    });
                const own = fill(b.id);
                assert.equal((await small()).status, 429);
                own.release();
                // How many fit depends on the memory this test may use.
                let left = UPLOAD_BYTES_AT_ONCE;
                const others: { release(): void }[] = [];
                while (left > 0) {
                    const size = Math.min(left, SCAN_MAX_UPLOAD_BYTES);
                    const room = uploadRoom(`other-${left}`, size);
                    assert.ok(typeof room === "object", String(room));
                    others.push(room);
                    left -= size;
                }
                assert.equal(uploadRoom("another", 1), "all");
                assert.equal((await small()).status, 503);
                assert.equal(await jobs(), before);
                others.shift()?.release();
                // More than it said: cut off, and its room is given back.
                assert.equal((await small(bytes.length - 1)).status, 413);
                assert.equal(await jobs(), before);
                assert.equal((await small()).status, 201);
                fill(b.id).release();
                for (const other of others) other.release();
                await db.scanJob.deleteMany({
                    where: { ownerId: b.id, name: "Upload test" },
                });
            } finally {
                for (const [key, value] of [
                    ["SCAN_STORAGE_DIR", saved.storage],
                    ["SCAN_BACKEND", saved.backend],
                ] as const)
                    if (value === undefined) delete process.env[key];
                    else process.env[key] = value;
                await rm(storage, { recursive: true, force: true });
            }
        },
    );
    await t.test(
        "scan items enforce ownership, survive placement, and protect their models",
        async () => {
            const models = await import("@/app/api/media/models/[id]/route");
            const scans = await import("@/app/api/scan/[id]/route");
            const storage = await mkdtemp(join(tmpdir(), "thrift-model-test-"));
            const oldStorage = process.env.SCAN_STORAGE_DIR;
            process.env.SCAN_STORAGE_DIR = storage;
            const scan = await db.scanJob.create({
                data: {
                    name: "Scanned chair",
                    ownerId: b.id,
                    status: "Completed",
                    imagePaths: [],
                    glbPath: "chair.glb",
                },
            });
            const unfinished = await db.scanJob.create({
                data: {
                    name: "Pending chair",
                    ownerId: b.id,
                    status: "Pending",
                    imagePaths: [],
                },
            });
            const foreign = await db.scanJob.create({
                data: {
                    name: "Alice scan",
                    ownerId: a.id,
                    status: "Completed",
                    imagePaths: [],
                    glbPath: "chair.glb",
                },
            });
            const bytes = Buffer.from("test model bytes");
            await writeFile(join(storage, "chair.glb"), bytes);
            const context = { params: Promise.resolve({ id: scan.id }) };
            const modelRequest = new Request(
                `${origin}/api/media/models/${scan.id}`,
            );
            const deleteRequest = new NextRequest(
                `${origin}/api/scan/${scan.id}`,
                { method: "DELETE", headers: { cookie: b.cookie, origin } },
            );
            const body = {
                storeId: duplicated[0].id,
                name: "Model item",
                details: "A 3D chair",
                externalUrl: "https://example.com/chair",
                scanJobId: scan.id,
                imageAssetId: null,
                requestId: randomUUID(),
            };
            let modelItem: { id: string } | undefined;
            try {
                assert.equal(
                    (await models.GET(modelRequest, context)).status,
                    404,
                );
                for (const invalid of [
                    { scanJobId: foreign.id },
                    { scanJobId: unfinished.id },
                    { scanJobId: "missing" },
                    { imageAssetId: image },
                    { scanJobId: null },
                ])
                    await rejects(
                        () =>
                            clientOperation(request(b.cookie), "item", {
                                ...body,
                                ...invalid,
                                requestId: randomUUID(),
                            }),
                        422,
                    );
                modelItem = (await clientOperation(
                    request(b.cookie),
                    "item",
                    body,
                )) as { id: string };
                assert.deepEqual(
                    await clientOperation(request(b.cookie), "item", body),
                    modelItem,
                );
                const inventory = (await clientOperation(
                    request(b.cookie, "GET"),
                    "inventory",
                    { storeId: body.storeId },
                )) as {
                    items: {
                        id: string;
                        scanJobId: string;
                        imageAssetId: string | null;
                    }[];
                };
                const entry = inventory.items.find(
                    (i) => i.id === modelItem?.id,
                );
                assert.equal(entry?.scanJobId, scan.id);
                assert.equal(entry?.imageAssetId, null);
                const served = await models.GET(modelRequest, context);
                const preview = await sharp({
                    create: {
                        width: 800,
                        height: 800,
                        channels: 4,
                        background: { r: 0, g: 0, b: 0, alpha: 0 },
                    },
                })
                    .png()
                    .toBuffer();
                await mkdir(join(storage, scan.id));
                await writeFile(join(storage, scan.id, "preview.png"), preview);
                const previewResponse = await models.GET(
                    new Request(`${modelRequest.url}?preview=1`),
                    context,
                );
                assert.equal(
                    previewResponse.headers.get("content-type"),
                    "image/png",
                );
                assert.deepEqual(
                    Buffer.from(await previewResponse.arrayBuffer()),
                    preview,
                );
                assert.equal(served.status, 200);
                assert.equal(
                    served.headers.get("content-type"),
                    "model/gltf-binary",
                );
                assert.deepEqual(
                    Buffer.from(await served.arrayBuffer()),
                    bytes,
                );
                // The browser may keep a model, but asks before each use, here
                // and at the owner's own address. A new model is sent.
                const own = await import("@/app/api/scan/[id]/model/route");
                const known = served.headers.get("etag") ?? "";
                assert.equal(
                    served.headers.get("cache-control"),
                    "private, no-cache",
                );
                const again = (cookie = "") =>
                    new NextRequest(modelRequest.url, {
                        headers: { cookie, "if-none-match": known },
                    });
                assert.equal((await models.GET(again(), context)).status, 304);
                assert.equal(
                    (await own.GET(again(b.cookie), context)).status,
                    304,
                );
                assert.equal(
                    (await own.GET(again(a.cookie), context)).status,
                    404,
                );
                assert.equal((await own.GET(again(), context)).status, 401);
                const rebuilt = Buffer.from("a rebuilt model");
                await writeFile(join(storage, "chair.glb"), rebuilt);
                for (const response of [
                    await models.GET(again(), context),
                    await own.GET(again(b.cookie), context),
                ]) {
                    assert.equal(response.status, 200);
                    assert.deepEqual(
                        Buffer.from(await response.arrayBuffer()),
                        rebuilt,
                    );
                }
                assert.equal(
                    (await scans.DELETE(deleteRequest, context)).status,
                    409,
                );
                await assert.rejects(() =>
                    db.scanJob.delete({ where: { id: scan.id } }),
                );
                await claim(b, "stall-2", body.storeId);
                await rejects(
                    () =>
                        serverOperation(serverRequest(), "place", {
                            ...p,
                            surfaceId: "stall-2-wall-back",
                            itemId: modelItem?.id,
                            sessionId: b.sessionId,
                            requestId: randomUUID(),
                        }),
                    422,
                );
                await serverOperation(serverRequest(), "place", {
                    ...p,
                    surfaceId: "stall-2-table-back",
                    x: 0,
                    y: 0.9,
                    z: 0,
                    yaw: Math.PI / 4,
                    itemId: modelItem?.id,
                    sessionId: b.sessionId,
                    requestId: randomUUID(),
                });
                const world = await snapshot();
                assert.equal(
                    world.placements.find((f) => f.itemId === modelItem?.id)
                        ?.yaw,
                    Math.PI / 4,
                );
                assert.equal(
                    world.placements.find((f) => f.itemId === modelItem?.id)
                        ?.scanJobId,
                    scan.id,
                );
                const bobImage = await db.imageAsset.create({
                    data: {
                        id: randomUUID(),
                        ownerId: b.id,
                        storageKey: randomUUID(),
                        mediaType: "image/webp",
                        width: 16,
                        height: 16,
                        size: 10,
                    },
                });
                await clientOperation(request(b.cookie), "item", {
                    ...body,
                    id: modelItem.id,
                    imageAssetId: bobImage.id,
                    scanJobId: null,
                    requestId: randomUUID(),
                });
                const changed = await snapshot();
                assert.ok(BigInt(changed.revision) > BigInt(world.revision));
                assert.equal(
                    changed.placements.find((f) => f.itemId === modelItem?.id),
                    undefined,
                );
                assert.equal(
                    (await models.GET(modelRequest, context)).status,
                    404,
                );
                // Not even "you have it already" once it is off the market.
                assert.equal((await models.GET(again(), context)).status, 404);
                // Images cannot be placed on tables; changing media clears placement.
                await rejects(
                    () =>
                        serverOperation(serverRequest(), "place", {
                            ...p,
                            surfaceId: "stall-2-table-back",
                            x: 0,
                            y: 0.9,
                            z: 0,
                            itemId: modelItem?.id,
                            sessionId: b.sessionId,
                            requestId: randomUUID(),
                        }),
                    422,
                );
                await serverOperation(serverRequest(), "place", {
                    ...p,
                    surfaceId: "stall-2-wall-back",
                    itemId: modelItem?.id,
                    sessionId: b.sessionId,
                    requestId: randomUUID(),
                });
                // Switching back to a model also removes its wall placement.
                await clientOperation(request(b.cookie), "item", {
                    ...body,
                    id: modelItem.id,
                    requestId: randomUUID(),
                });
                assert.equal(
                    (await snapshot()).placements.find(
                        (f) => f.itemId === modelItem?.id,
                    ),
                    undefined,
                );
                await db.imageAsset.delete({ where: { id: bobImage.id } });
                await clientOperation(request(b.cookie, "DELETE"), "item", {
                    id: modelItem.id,
                    storeId: body.storeId,
                    requestId: randomUUID(),
                });
                assert.equal(
                    (await models.GET(modelRequest, context)).status,
                    404,
                );
                assert.equal(
                    (await scans.DELETE(deleteRequest, context)).status,
                    204,
                );
            } finally {
                await db.stallClaim.deleteMany({ where: { userId: b.id } });
                if (modelItem)
                    await db.item.deleteMany({ where: { id: modelItem.id } });
                await db.scanJob.deleteMany({
                    where: { id: { in: [scan.id, unfinished.id, foreign.id] } },
                });
                if (oldStorage === undefined)
                    delete process.env.SCAN_STORAGE_DIR;
                else process.env.SCAN_STORAGE_DIR = oldStorage;
                await rm(storage, { recursive: true, force: true });
            }
        },
    );
    await t.test(
        "the model API only takes an item off the member's own wishlist",
        async () => {
            const model = await import("@/app/api/model/[...path]/route");
            const ask = (
                path: string,
                query?: unknown,
                init: { method?: string; origin?: string; who?: typeof a } = {},
            ) => {
                const method = init.method ?? "GET";
                const url = new URL(`${origin}/api/model/${path}`);
                const inBody = method === "POST";
                if (query !== undefined && !inBody)
                    url.searchParams.set("q", JSON.stringify(query));
                return model.GET(
                    new Request(url, {
                        method,
                        headers: {
                            cookie: (init.who ?? a).cookie,
                            origin: init.origin ?? origin,
                            "content-type": "application/json",
                        },
                        body: inBody ? JSON.stringify(query) : undefined,
                    }),
                    { params: Promise.resolve({ path: path.split("/") }) },
                );
            };
            const store = await db.store.create({
                data: { ownerId: b.id, name: "Private store" },
            });
            const [item, other] = await Promise.all(
                ["Wanted", "Also wanted"].map((name) =>
                    db.item.create({
                        data: { name, details: "Secret", storeId: store.id },
                    }),
                ),
            );
            const save = (who: typeof a, itemId: string) =>
                db.wishlistItem.create({ data: { userId: who.id, itemId } });
            await save(a, item.id);
            await save(a, other.id);
            await save(b, item.id);
            const saved = async () =>
                (
                    await db.wishlistItem.findMany({
                        where: { itemId: { in: [item.id, other.id] } },
                        orderBy: [{ userId: "asc" }, { itemId: "asc" }],
                        select: { userId: true, itemId: true },
                    })
                ).map((row) => `${row.userId} ${row.itemId}`);
            const everything = await saved();
            assert.equal(everything.length, 3);
            try {
                // Reads nest without end (each level multiplies the rows by
                // the size of the store), so there are none, for any model.
                const nested = {
                    where: { id: item.id },
                    select: {
                        store: {
                            select: {
                                items: {
                                    select: {
                                        store: { select: { items: true } },
                                    },
                                },
                            },
                        },
                    },
                };
                for (const name of ["item", "wishlistItem", "user", "store"])
                    for (const operation of [
                        "findMany",
                        "findUnique",
                        "findFirst",
                        "count",
                        "aggregate",
                        "groupBy",
                        "exists",
                    ]) {
                        const refused = await ask(
                            `${name}/${operation}`,
                            nested,
                        );
                        assert.equal(refused.status, 403, operation);
                        assert.doesNotMatch(await refused.text(), /Secret/);
                    }
                // Nor does it write, but for the one thing the site needs.
                for (const [path, method] of [
                    ["wishlistItem/create", "POST"],
                    ["wishlistItem/delete", "DELETE"],
                    ["wishlistItem/deleteMany", "POST"],
                    ["item/deleteMany", "DELETE"],
                    ["$transaction/sequential", "POST"],
                    ["item/wishlistItem/deleteMany", "DELETE"],
                ])
                    assert.equal(
                        (
                            await ask(
                                path,
                                method === "POST"
                                    ? { data: { itemId: item.id, id: "mine" } }
                                    : { where: { itemId: item.id } },
                                { method },
                            )
                        ).status,
                        403,
                        path,
                    );
                const remove = (query?: unknown, init = {}) =>
                    ask("wishlistItem/deleteMany", query, {
                        method: "DELETE",
                        ...init,
                    });
                const one = { where: { itemId: item.id } };
                // A filter may reach into other tables, at any depth.
                for (const query of [
                    undefined,
                    null,
                    [],
                    {},
                    { where: {} },
                    { where: { itemId: { not: "" } } },
                    { where: { itemId: item.id, item: { store: {} } } },
                    { where: { OR: [{ itemId: item.id }] } },
                    { ...one, limit: 1 },
                    { ...one, include: { item: true } },
                ])
                    assert.equal(
                        (await remove(query)).status,
                        422,
                        JSON.stringify(query),
                    );
                assert.equal(
                    (await remove(one, { origin: "https://other.test" }))
                        .status,
                    403,
                );
                assert.equal(
                    (await remove(one, { who: { ...a, cookie: "" } })).status,
                    401,
                );
                assert.deepEqual(await saved(), everything);

                // What the button on the profile page sends.
                const removed = await remove(one);
                assert.equal(removed.status, 200);
                assert.deepEqual(await removed.json(), { data: { count: 1 } });
                assert.equal(removed.headers.get("cache-control"), "no-store");
                // Only that item, and only from this member's list.
                assert.deepEqual(
                    await saved(),
                    everything.filter((row) => row !== `${a.id} ${item.id}`),
                );
                assert.deepEqual(await (await remove(one)).json(), {
                    data: { count: 0 },
                });
            } finally {
                await db.store.delete({ where: { id: store.id } });
            }
        },
    );
    await t.test(
        "the website's database statements have a time limit",
        async () => {
            const [{ limit }] = await db.$queryRaw<
                { limit: string }[]
            >`SELECT current_setting('statement_timeout') AS limit`;
            assert.equal(limit, "15s");
            // A connection the database closes while nobody uses it (it was
            // restarted, say) is replaced, not taken for a crash.
            const lost = t.mock.method(console, "error", () => {});
            const [{ pid }] = await db.$queryRaw<
                { pid: number }[]
            >`SELECT pg_backend_pid() AS pid`;
            await pool.query("SELECT pg_terminate_backend($1)", [pid]);
            for (let i = 0; i < 200 && !lost.mock.callCount(); i++)
                await new Promise((r) => setTimeout(r, 10));
            assert.equal(lost.mock.callCount(), 1);
            lost.mock.restore();
            assert.ok(await db.user.count());
            // The maintenance scripts use the same client without one: a cleanup
            // of a long backlog may take longer.
            const script = spawnSync(
                "node_modules/.bin/tsx",
                [
                    "-e",
                    `import("@/lib/db").then(async ({ db }) => {
                    console.log(await db.$queryRaw\`SHOW statement_timeout\`);
                    await db.$disconnect();
                });`,
                ],
                { encoding: "utf8", env: process.env },
            );
            assert.match(
                script.stdout,
                /statement_timeout: '0'/,
                script.stderr,
            );
        },
    );
    await t.test("a store holds a limited number of items", async () => {
        await db.marketRate.deleteMany({});
        const store = await db.store.create({
            data: { ownerId: a.id, name: "Full store" },
        });
        const body = {
            storeId: store.id,
            name: "One more",
            details: "Item limit",
            externalUrl: "https://example.com/item",
            imageAssetId: image,
        };
        const save = (more = {}) =>
            clientOperation(request(a.cookie), "item", {
                ...body,
                requestId: randomUUID(),
                ...more,
            }) as Promise<{ id: string }>;
        const count = () => db.item.count({ where: { storeId: store.id } });
        try {
            await pool.query(
                `INSERT INTO item(id,name,details,"storeId")
                 SELECT gen_random_uuid(),'Filler','Filler',$1
                 FROM generate_series(1,$2::int)`,
                [store.id, ITEM_LIMIT - 1],
            );
            // One place left, and ten items for it at the same moment.
            const results = await Promise.allSettled(
                Array.from({ length: 10 }, () => save()),
            );
            const made = results.filter((r) => r.status === "fulfilled");
            assert.equal(made.length, 1);
            for (const result of results)
                if (result.status === "rejected") {
                    assert.equal(result.reason.status, 409);
                    assert.equal(result.reason.code, "ITEM_LIMIT");
                }
            assert.equal(await count(), ITEM_LIMIT);
            // A store from before the limit may hold more. Its items can
            // still be changed and deleted, and make room once below it.
            await db.item.create({
                data: { name: "Extra", details: "Extra", storeId: store.id },
            });
            const { id } = made[0].value;
            await save({ id, name: "Renamed" });
            assert.equal(
                (await db.item.findUniqueOrThrow({ where: { id } })).name,
                "Renamed",
            );
            const drop = async () => {
                const { id } = await db.item.findFirstOrThrow({
                    where: { storeId: store.id },
                });
                await clientOperation(request(a.cookie, "DELETE"), "item", {
                    id,
                    storeId: store.id,
                    requestId: randomUUID(),
                });
            };
            await drop();
            await rejects(() => save(), 409);
            await drop();
            await save();
            assert.equal(await count(), ITEM_LIMIT);
        } finally {
            await db.store.delete({ where: { id: store.id } });
        }
    });
    await t.test(
        "reading a whole list or the world has a rate limit",
        async () => {
            await db.marketRate.deleteMany({});
            const store = await db.store.findFirstOrThrow({
                where: { ownerId: a.id },
            });
            const { revision } = await snapshot();
            for (const [op, query, limit] of [
                ["inventory", { storeId: store.id }, 120],
                ["world", {}, 300],
            ] as const) {
                const ask = (body: Record<string, unknown> = query) =>
                    clientOperation(request(a.cookie, "GET"), op, body);
                await ask();
                await db.marketRate.update({
                    where: { key: `${a.id}:${op}` },
                    data: { count: limit - 1 },
                });
                await ask();
                await rejects(() => ask(), 429);
            }
            // The game's regular question, whether anything changed, is not
            // counted, and neither is what the game server reads.
            await clientOperation(request(a.cookie, "GET"), "world", {
                revision,
                viewer: a.id,
            });
            await serverOperation(serverRequest(), "world", {});
            await db.marketRate.deleteMany({});
        },
    );
    await t.test(
        "one member's reads of the world take turns, and hold up nobody else",
        async () => {
            const read = (who: typeof a) =>
                clientOperation(request(who.cookie, "GET"), "world", {});
            // Makes every read of the world wait halfway.
            const lock = await pool.connect();
            try {
                await lock.query("BEGIN");
                await lock.query(
                    "LOCK TABLE stall_claim IN ACCESS EXCLUSIVE MODE",
                );
                const reads = [read(a), read(a), read(a), read(b)];
                const halfway = async () =>
                    (
                        await lock.query(
                            `SELECT 1 FROM pg_stat_activity
                             WHERE pg_backend_pid() = ANY(pg_blocking_pids(pid))`,
                        )
                    ).rowCount;
                for (let i = 0; i < 200 && (await halfway()) !== 2; i++)
                    await new Promise((r) => setTimeout(r, 10));
                await new Promise((r) => setTimeout(r, 200));
                assert.equal(await halfway(), 2);
                await lock.query("COMMIT");
                assert.equal((await Promise.all(reads)).length, 4);
            } finally {
                await lock.query("ROLLBACK");
                lock.release();
            }
            // One that fails does not hold up the next.
            const inventory = (storeId: string) =>
                clientOperation(request(a.cookie, "GET"), "inventory", {
                    storeId,
                });
            const own = await db.store.findFirstOrThrow({
                where: { ownerId: a.id },
            });
            const [missing, found] = await Promise.allSettled([
                inventory("missing"),
                inventory(own.id),
            ]);
            assert.equal(missing.status, "rejected");
            assert.equal(found.status, "fulfilled");
        },
    );
    await t.test(
        "names and descriptions cannot hide, reverse or freeze text",
        async () => {
            await db.marketRate.deleteMany({});
            const store = await db.store.create({
                data: { ownerId: a.id, name: "Texts" },
            });
            const refused = [
                "\u202Eerots s'boB",
                "\u200b\u200b",
                "a\u0001b",
                "a\0b",
                `a${"\u0301".repeat(200)}`,
            ];
            const item = async (fields: Record<string, unknown>) => {
                const { id } = (await clientOperation(
                    request(a.cookie),
                    "item",
                    {
                        storeId: store.id,
                        name: "Lamp",
                        details: "Works",
                        externalUrl: "https://example.com/item",
                        imageAssetId: image,
                        requestId: randomUUID(),
                        ...fields,
                    },
                )) as { id: string };
                return db.item.findUniqueOrThrow({ where: { id } });
            };
            try {
                for (const bad of refused) {
                    await rejects(
                        () =>
                            clientOperation(request(b.cookie), "stores", {
                                name: bad,
                                requestId: randomUUID(),
                            }),
                        422,
                    );
                    await rejects(() => item({ name: bad }), 422);
                    await rejects(() => item({ details: bad }), 422);
                    // The procedures check for themselves, too.
                    await rejects(
                        async () =>
                            db.$setAuth({ id: b.id }).$procs.marketCreateStore({
                                args: {
                                    name: bad,
                                    receipt: {
                                        key: randomUUID(),
                                        fingerprint: "f",
                                    },
                                },
                            }),
                        422,
                    );
                }
                // A name pasted with a tab or line breaks becomes one line. A
                // description keeps its lines, and emoji made of several
                // characters are left whole.
                const kept = await item({
                    name: " Brass\tlamp\r\n1970s ",
                    details: "Works.\n\n\tSmall dent 👩‍👩‍👧\u2028Pick up only",
                });
                assert.equal(kept.name, "Brass lamp 1970s");
                assert.equal(
                    kept.details,
                    "Works.\n\n\tSmall dent 👩‍👩‍👧\nPick up only",
                );
            } finally {
                await db.store.delete({ where: { id: store.id } });
            }
        },
    );
    await t.test(
        "the game server's world stays small when every stall is full of long texts",
        async () => {
            const PER_STALL = 102;
            const owners = `full-${randomUUID()}-`;
            await pool.query(
                `INSERT INTO "user"(id,name,email,"updatedAt")
                 SELECT $1||n,'Full',$1||n||'@example.test',now()
                 FROM generate_series(1,$2::int) n`,
                [owners, STALL_COUNT],
            );
            try {
                await pool.query(
                    `INSERT INTO store(id,"ownerId",name)
                     SELECT $1||n,$1||n,repeat('🏪',120)
                     FROM generate_series(1,$2::int) n`,
                    [owners, STALL_COUNT],
                );
                await pool.query(
                    `INSERT INTO stall_claim("stallId","userId","storeId")
                     SELECT 'stall-'||n,$1||n,$1||n
                     FROM generate_series(1,$2::int) n`,
                    [owners, STALL_COUNT],
                );
                await pool.query(
                    `INSERT INTO item(id,name,details,"externalUrl","storeId")
                     SELECT $1||n||'-'||i,repeat('🧸',120),repeat('🧸',5000),
                            'https://example.com/'||repeat('a',2028),$1||n
                     FROM generate_series(1,$2::int) n, generate_series(1,$3::int) i`,
                    [owners, STALL_COUNT, PER_STALL],
                );
                await pool.query(
                    `INSERT INTO item_placement(id,"itemId","worldId","surfaceId",x,y,z,yaw)
                     SELECT gen_random_uuid(),$1||n||'-'||i,$4,
                            'stall-'||n||'-wall-back',0,0,0.06,0
                     FROM generate_series(1,$2::int) n, generate_series(1,$3::int) i`,
                    [owners, STALL_COUNT, PER_STALL, WORLD_ID],
                );
                const world = await snapshot();
                assert.equal(world.placements.length, STALL_COUNT * PER_STALL);
                assert.equal(world.stalls.length, STALL_COUNT);
                assert.ok(world.placements[0].name);
                assert.ok(world.placements[0].storeName);
                for (const entry of world.placements) {
                    assert.ok(!("details" in entry));
                    assert.ok(!("externalUrl" in entry));
                }
                // The most the game's HTTP client takes (api.gd).
                const size = Buffer.byteLength(JSON.stringify(world));
                assert.ok(size < 2 * 1024 * 1024, `${size} bytes`);
                // Players are still sent both.
                const seen = (await clientOperation(
                    request(a.cookie, "GET"),
                    "world",
                    {},
                )) as {
                    placements: { details: string; externalUrl: string }[];
                };
                assert.equal([...seen.placements[0].details].length, 5000);
                assert.equal(seen.placements[0].externalUrl.length, 2048);
            } finally {
                await pool.query(`DELETE FROM "user" WHERE id LIKE $1`, [
                    `${owners}%`,
                ]);
            }
        },
    );
    await t.test(
        "uploads are few at a time, and the daily limit holds in a rush",
        async () => {
            const {
                cleanupMedia,
                DAILY_UPLOAD_LIMIT,
                upload,
                UPLOADS_AT_ONCE,
            } = await import("@/lib/market/media");
            const previousRoot = process.env.MEDIA_ROOT;
            const mediaRoot = await mkdtemp(join(tmpdir(), "thrift-rush-"));
            process.env.MEDIA_ROOT = mediaRoot;
            const picture = async (width: number, height: number) =>
                new File(
                    [
                        new Uint8Array(
                            await sharp({
                                create: {
                                    width,
                                    height,
                                    channels: 3,
                                    background: "teal",
                                },
                            })
                                .png()
                                .toBuffer(),
                        ),
                    ],
                    "p.png",
                );
            const formWith = (file: File) => {
                const form = new FormData();
                form.set("image", file);
                return form;
            };
            const small = formWith(await picture(1500, 1200));
            const send = (owner: string, body: FormData = small) =>
                upload(
                    new Request(`${origin}/api/market/upload`, {
                        method: "POST",
                        body,
                    }),
                    owner,
                );
            const members = await Promise.all(
                Array.from({ length: 5 }, (_, i) =>
                    db.user.create({
                        data: {
                            name: "Rush",
                            email: `rush-${i}-${randomUUID()}@example.test`,
                        },
                    }),
                ),
            );
            const ids = members.map(({ id }) => id);
            const codes = (results: PromiseSettledResult<unknown>[]) =>
                results
                    .map((r) =>
                        r.status === "fulfilled" ? "ok" : r.reason.code,
                    )
                    .sort();
            const toBuffer = sharp.prototype.toBuffer;
            try {
                // Bodies that have not arrived yet: one member's third upload
                // is refused before a byte of it is read.
                let arrive = () => {};
                const arrived = new Promise<void>((go) => {
                    arrive = go;
                });
                const encoded = new Response(small);
                const type = encoded.headers.get("content-type") as string;
                const bytes = new Uint8Array(await encoded.arrayBuffer());
                let started = 0;
                const slowly = (owner: string) =>
                    upload(
                        new Request(`${origin}/api/market/upload`, {
                            method: "POST",
                            headers: { "content-type": type },
                            body: new ReadableStream<Uint8Array>(
                                {
                                    async pull(controller) {
                                        started++;
                                        await arrived;
                                        controller.enqueue(bytes);
                                        controller.close();
                                    },
                                },
                                { highWaterMark: 0 },
                            ),
                            duplex: "half",
                        } as RequestInit),
                        owner,
                    );
                // And no more than two pictures are worked on at once,
                // whoever sent them.
                let working = 0;
                let most = 0;
                sharp.prototype.toBuffer = async function (
                    this: Sharp,
                    ...args: unknown[]
                ) {
                    most = Math.max(most, ++working);
                    try {
                        return await Reflect.apply(toBuffer, this, args);
                    } finally {
                        working--;
                    }
                } as typeof toBuffer;
                const rush = Promise.allSettled(
                    ids.flatMap((id) => [slowly(id), slowly(id), slowly(id)]),
                );
                while (started < ids.length * UPLOADS_AT_ONCE)
                    await new Promise((r) => setTimeout(r, 10));
                arrive();
                assert.deepEqual(
                    codes(await rush),
                    [
                        ...ids.map(() => "UPLOADS_BUSY"),
                        ...ids.flatMap(() => ["ok", "ok"]),
                    ].sort(),
                );
                assert.equal(started, ids.length * UPLOADS_AT_ONCE);
                assert.equal(most, 2);
                sharp.prototype.toBuffer = toBuffer;
                // Places are given back, after a refused upload as well.
                const broken = formWith(new File(["not a picture"], "p.png"));
                for (let i = 0; i < 3; i++)
                    await rejects(() => send(ids[0], broken), 422);
                await send(ids[0]);

                // One picture left for today, and two on their way.
                await pool.query(
                    `INSERT INTO image_asset
                     SELECT gen_random_uuid(),$1,gen_random_uuid(),'image/webp',1,1,1,
                            timezone('utc',now())
                     FROM generate_series(1,$2::int)`,
                    [
                        ids[1],
                        DAILY_UPLOAD_LIMIT -
                            1 -
                            (await db.imageAsset.count({
                                where: { ownerId: ids[1] },
                            })),
                    ],
                );
                const files = (await readdir(mediaRoot)).length;
                assert.deepEqual(
                    codes(
                        await Promise.allSettled([send(ids[1]), send(ids[1])]),
                    ),
                    ["UPLOAD_LIMIT", "ok"],
                );
                assert.equal(
                    await db.imageAsset.count({ where: { ownerId: ids[1] } }),
                    DAILY_UPLOAD_LIMIT,
                );
                // The refused one leaves no files behind.
                assert.equal((await readdir(mediaRoot)).length, files + 3);

                // The game cannot shrink a picture that is 1 pixel wide.
                for (const [width, height] of [
                    [4096, 1],
                    [1, 4096],
                    [250, 1],
                    [4096, 90],
                ]) {
                    const { id } = await send(
                        ids[2],
                        formWith(await picture(width, height)),
                    );
                    for (const copy of [".frame", ".thumb"]) {
                        const file = join(mediaRoot, `${id}${copy}.webp`);
                        if (copy === ".frame" && Math.max(width, height) < 1024)
                            continue;
                        const made = await sharp(
                            await readFile(file),
                        ).metadata();
                        assert.ok(
                            Math.min(made.width, made.height) >= 2,
                            `${width}x${height}${copy}`,
                        );
                        assert.equal(
                            Math.max(made.width, made.height),
                            copy === ".frame"
                                ? 1024
                                : Math.min(256, Math.max(width, height)),
                        );
                    }
                    await db.imageAsset.delete({ where: { id } });
                }

                // A form with too much in it is refused unparsed.
                const crowded = new FormData();
                for (let i = 0; i < 1000; i++)
                    crowded.append("image", new File([], "p.png"));
                const parse = t.mock.method(Response.prototype, "formData");
                await rejects(() => send(ids[3], crowded), 422);
                await rejects(
                    () =>
                        upload(
                            new Request(`${origin}/api/market/upload`, {
                                method: "POST",
                                body: new URLSearchParams("a&".repeat(1000)),
                            }),
                            ids[3],
                        ),
                    422,
                );
                assert.equal(parse.mock.callCount(), 0);
                parse.mock.restore();

                // A long backlog: more pictures than one statement can name.
                await pool.query(
                    `INSERT INTO image_asset
                     SELECT gen_random_uuid(),$1,gen_random_uuid(),'image/webp',1,1,1,
                            timezone('utc',now())-interval '2 days'
                     FROM generate_series(1,70000)`,
                    [ids[4]],
                );
                await cleanupMedia();
                assert.equal(
                    await db.imageAsset.count({
                        where: {
                            ownerId: ids[4],
                            createdAt: { lt: new Date(Date.now() - 86400000) },
                        },
                    }),
                    0,
                );
            } finally {
                sharp.prototype.toBuffer = toBuffer;
                await db.user.deleteMany({ where: { id: { in: ids } } });
                if (previousRoot === undefined) delete process.env.MEDIA_ROOT;
                else process.env.MEDIA_ROOT = previousRoot;
                await rm(mediaRoot, { recursive: true, force: true });
            }
        },
    );
    await t.test("query-builder rate increments remain atomic", async () => {
        const { rate } = await import("@/lib/market/service");
        const key = `test:${randomUUID()}`;
        const results = await Promise.allSettled(
            Array.from({ length: 12 }, () => rate(key, 5)),
        );
        assert.equal(results.filter((r) => r.status === "fulfilled").length, 5);
        for (const result of results)
            if (result.status === "rejected")
                assert.equal(result.reason.status, 429);
        assert.equal(
            (await db.marketRate.findUniqueOrThrow({ where: { key } })).count,
            12,
        );
        await db.marketRate.update({
            where: { key },
            data: { expiresAt: new Date(0) },
        });
        await rate(key, 5);
        assert.equal(
            (await db.marketRate.findUniqueOrThrow({ where: { key } })).count,
            1,
        );
    });
    await t.test("cleanup preserves an image being attached", async () => {
        const { cleanupMedia } = await import("@/lib/market/media");
        const previousRoot = process.env.MEDIA_ROOT;
        const mediaRoot = await mkdtemp(join(tmpdir(), "thrift-media-test-"));
        process.env.MEDIA_ROOT = mediaRoot;
        const attaching = await pool.connect();
        try {
            const attached = randomUUID(),
                abandoned = randomUUID();
            for (const id of [attached, abandoned])
                await pool.query(
                    `INSERT INTO image_asset VALUES($1,$2,$1,'image/webp',64,64,100,timezone('utc',now())-interval '25 hours')`,
                    [id, a.id],
                );
            // Request receipts: a day-old one goes, a recent one stays.
            const oldReceipt = randomUUID(),
                newReceipt = randomUUID();
            for (const [key, age] of [
                [oldReceipt, "25 hours"],
                [newReceipt, "23 hours"],
            ])
                await pool.query(
                    `INSERT INTO market_request("userId",key,fingerprint,result,"createdAt")
                     VALUES($1,$2,'f','{}',timezone('utc',now())-$3::interval)`,
                    [a.id, key, age],
                );
            await attaching.query("BEGIN");
            await attaching.query(
                "SELECT id FROM image_asset WHERE id=$1 FOR SHARE",
                [attached],
            );
            const savedItem = randomUUID();
            await attaching.query(
                `INSERT INTO item(id,name,details,"imageAssetId") VALUES($1,'Cleanup race','Test',$2)`,
                [savedItem, attached],
            );
            // Cleanup must finish while the attachment holds its SHARE lock.
            // A bounded timeout makes the old blocking DELETE fail this test.
            let timer: ReturnType<typeof setTimeout> | undefined;
            const running = cleanupMedia();
            try {
                await Promise.race([
                    running,
                    new Promise<never>((_, reject) => {
                        timer = setTimeout(
                            () =>
                                reject(
                                    new Error("Cleanup blocked on attachment"),
                                ),
                            5000,
                        );
                    }),
                ]);
            } finally {
                clearTimeout(timer);
                await attaching.query("COMMIT");
                await running;
            }
            await cleanupMedia();
            assert.deepEqual(
                (
                    await pool.query(
                        `SELECT key FROM market_request WHERE key = ANY($1)`,
                        [[oldReceipt, newReceipt]],
                    )
                ).rows,
                [{ key: newReceipt }],
            );
            assert.equal(
                (
                    await pool.query(
                        'SELECT "imageAssetId" FROM item WHERE id=$1',
                        [savedItem],
                    )
                ).rows[0].imageAssetId,
                attached,
            );
            assert.equal(
                (
                    await pool.query("SELECT id FROM image_asset WHERE id=$1", [
                        abandoned,
                    ])
                ).rowCount,
                0,
            );
            assert.equal(
                (
                    await pool.query("SELECT id FROM image_asset WHERE id=$1", [
                        attached,
                    ])
                ).rowCount,
                1,
            );
        } finally {
            await attaching.query("ROLLBACK");
            attaching.release();
            if (previousRoot === undefined) delete process.env.MEDIA_ROOT;
            else process.env.MEDIA_ROOT = previousRoot;
            await rm(mediaRoot, { recursive: true, force: true });
        }
    });
    await t.test(
        "only a missing picture or model is a 404, and cleanup survives a bad file",
        async () => {
            const { cleanupMedia } = await import("@/lib/market/media");
            const images = await import("@/app/api/media/[id]/route");
            const models = await import("@/app/api/media/models/[id]/route");
            const oldMedia = process.env.MEDIA_ROOT;
            const oldScans = process.env.SCAN_STORAGE_DIR;
            const folder = await mkdtemp(join(tmpdir(), "thrift-errors-"));
            process.env.MEDIA_ROOT = folder;
            process.env.SCAN_STORAGE_DIR = folder;
            const imageId = randomUUID();
            const logged = t.mock.method(console, "error", () => {});
            const status = async (route: typeof images, id: string) =>
                (
                    await route.GET(new Request(`${origin}/api/media/${id}`), {
                        params: Promise.resolve({ id }),
                    })
                ).status;
            const store = await db.store.create({
                data: { name: "Errors", ownerId: a.id },
            });
            const scan = await db.scanJob.create({
                data: {
                    name: "Errors",
                    status: "Completed",
                    imagePaths: [],
                    glbPath: "errors.glb",
                    ownerId: a.id,
                },
            });
            try {
                await pool.query(
                    `INSERT INTO image_asset VALUES($1,$2,$1,'image/webp',64,64,100,timezone('utc',now()))`,
                    [imageId, a.id],
                );
                for (const media of [
                    { imageAssetId: imageId },
                    { scanJobId: scan.id },
                ])
                    await db.item.create({
                        data: {
                            name: "Errors",
                            details: "Errors",
                            storeId: store.id,
                            ...media,
                        },
                    });
                assert.equal(await status(images, imageId), 404);
                assert.equal(await status(models, scan.id), 404);
                // Nor can anything have an ID the database would refuse.
                for (const id of ["\0", `${scan.id}\0`, "a/b", "x".repeat(99)])
                    for (const route of [images, models])
                        assert.equal(await status(route, id), 404);
                assert.equal(logged.mock.callCount(), 0);
                // A folder opens, but cannot be read as a file.
                await mkdir(join(folder, `${imageId}.webp`));
                await mkdir(join(folder, "errors.glb"));
                assert.equal(await status(images, imageId), 503);
                assert.equal(await status(models, scan.id), 503);
                assert.equal(logged.mock.callCount(), 2);
                await pool.query("ALTER TABLE item RENAME TO item_away");
                try {
                    assert.equal(await status(images, imageId), 503);
                } finally {
                    await pool.query("ALTER TABLE item_away RENAME TO item");
                }

                // The cleanup job cannot delete a folder, and a link to
                // nothing is a file that has gone since the folder was listed.
                const old = new Date(Date.now() - 25 * 3600000);
                const stuck = join(folder, `${randomUUID()}.webp`);
                await mkdir(stuck);
                await utimes(stuck, old, old);
                await symlink(
                    join(folder, "nothing"),
                    join(folder, `${randomUUID()}.webp`),
                );
                const receipt = randomUUID();
                const fill = async () => {
                    await pool.query(
                        `INSERT INTO market_request("userId",key,fingerprint,result,"createdAt")
                         VALUES($1,$2,'f','{}',timezone('utc',now())-interval '25 hours')`,
                        [a.id, receipt],
                    );
                    for (const [id, age] of [
                        ["expired", "-1 minute"],
                        ["current", "1 minute"],
                    ])
                        await pool.query(
                            `INSERT INTO session(id,token,"userId","updatedAt","expiresAt")
                             VALUES($1,$1,$2,now(),timezone('utc',now())+$3::interval)
                             ON CONFLICT DO NOTHING`,
                            [id, a.id, age],
                        );
                };
                const pruned = async () => {
                    assert.equal(
                        await db.marketRequest.count({
                            where: { key: receipt },
                        }),
                        0,
                    );
                    assert.deepEqual(
                        await db.session.findMany({
                            where: { id: { in: ["expired", "current"] } },
                            select: { id: true },
                        }),
                        [{ id: "current" }],
                    );
                };
                await fill();
                await assert.rejects(
                    cleanupMedia,
                    (e: unknown) =>
                        e instanceof AggregateError && e.errors.length === 1,
                );
                await pruned();
                await fill();
                const run = spawnSync(
                    "node_modules/.bin/tsx",
                    ["scripts/cleanup-media.ts"],
                    { encoding: "utf8", env: process.env },
                );
                assert.equal(run.status, 1);
                assert.ok(run.stderr.includes(stuck), run.stderr);
                await pruned();
            } finally {
                logged.mock.restore();
                await db.item.deleteMany({ where: { storeId: store.id } });
                await db.store.delete({ where: { id: store.id } });
                await db.scanJob.delete({ where: { id: scan.id } });
                await db.imageAsset.deleteMany({ where: { id: imageId } });
                await db.session.deleteMany({ where: { id: "current" } });
                if (oldMedia === undefined) delete process.env.MEDIA_ROOT;
                else process.env.MEDIA_ROOT = oldMedia;
                if (oldScans === undefined) delete process.env.SCAN_STORAGE_DIR;
                else process.env.SCAN_STORAGE_DIR = oldScans;
                await rm(folder, { recursive: true, force: true });
            }
        },
    );
    await pool.query("DELETE FROM session WHERE id=$1", [a.sessionId]);
    await rejects(
        () =>
            serverOperation(serverRequest(), "validate", {
                sessionId: a.sessionId,
            }),
        401,
    );
    await rejects(
        () => clientOperation(request(a.cookie, "GET"), "stores", {}),
        401,
    );
});

test("text limits count characters as the game and database do", () => {
    // 70 characters, 55 of them emoji: 125 UTF-16 units. The game's store
    // name field (max_length 120) and the database's length() both say 70.
    const name = `${"🛍".repeat(55)} Second Chance!`;
    assert.equal([...name].length, 70);
    assert.ok(name.length > 120);
    assert.equal(text(name, "Store name"), name);
    assert.equal(text(` ${"🛍".repeat(120)} `, "Store name"), "🛍".repeat(120));
    for (const bad of ["🛍".repeat(121), "a".repeat(121), "  ", "", 7, null])
        assert.throws(
            () => text(bad, "Store name"),
            (e: unknown) => (e as { status: number }).status === 422,
        );
    assert.throws(() => text("a\0b", "Store name"));
});

test("names are one visible line, and descriptions keep their lines", () => {
    assert.equal(
        title("Brass\t lamp\r\n\u2028 1970s", "Title"),
        "Brass  lamp  1970s",
    );
    assert.equal(description("a\nb\r\nc\td\u2029e\vf"), "a\nb\r\nc\td\ne\nf");
    // Emoji of several characters, and scripts written with marks or joiners.
    for (const good of ["👩‍👩‍👧", "❤️", "می‌خواهم", "क्ष्म", "שָׁלוֹם", "ẵ"]) {
        assert.equal(title(good, "Title"), good);
        assert.equal(description(good), good);
    }
    for (const bad of [
        "\t\n",
        "\u200b",
        "\u3164",
        "a\u0007",
        "a\u202eb",
        "a\u2066b",
        `Z${"\u0301".repeat(9)}`,
        "a\0b",
        "x".repeat(5001),
        7,
        null,
    ])
        for (const check of [() => title(bad, "Title"), () => description(bad)])
            assert.throws(
                check,
                (e: unknown) =>
                    (e as { code: string }).code === "INVALID_INPUT",
                JSON.stringify(bad)?.slice(0, 40),
            );
});

test("a listing link is limited in the form it is stored in", () => {
    // "é" is stored as "%C3%A9".
    const base = `https://example.com/${"é".repeat(300)}`;
    const longest = base + "a".repeat(2048 - new URL(base).href.length);
    const stored = listingUrl(longest);
    assert.equal(stored.length, 2048);
    // What is stored can be saved again when the item is edited.
    assert.equal(listingUrl(stored), stored);
    assert.ok(`${longest}a`.length < 2048);
    assert.throws(
        () => listingUrl(`${longest}a`),
        (e: unknown) => (e as { code: string }).code === "INVALID_URL",
    );
});

test("the parts of a form are counted as it arrives", async () => {
    const encode = async (form: FormData) => {
        const response = new Response(form);
        return {
            type: response.headers.get("content-type") as string,
            bytes: new Uint8Array(await response.arrayBuffer()),
        };
    };
    const form = (parts: number, data = "\r\n\r\n--x\r\n--") => {
        const form = new FormData();
        for (let i = 0; i < parts; i++)
            form.append("image", new File([data], `${"é".repeat(120)}.jpg`));
        return form;
    };
    const fits = (
        { type, bytes }: { type: string; bytes: Uint8Array },
        limit: number,
        step = bytes.length,
    ) => {
        const check = multipartLimit(type, limit);
        assert.ok(check, type);
        let answer = true;
        for (let at = 0; at < bytes.length; at += step)
            answer = check(bytes.subarray(at, at + step));
        return answer;
    };
    // However the body is cut up on its way.
    const three = await encode(form(3));
    for (const step of [1, 2, 7, 31, 64, 1000, three.bytes.length]) {
        assert.equal(fits(three, 3, step), true, `${step}`);
        assert.equal(fits(three, 2, step), false, `${step}`);
    }
    // Header lines cost the parser as much as parts do.
    const type = "multipart/form-data; boundary=b";
    const headers = (lines: number) => ({
        type,
        bytes: Buffer.from(
            `--b\r\nContent-Disposition: form-data; name="image"\r\n${"a:\r\n".repeat(lines)}\r\nx\r\n--b--\r\n`,
        ),
    });
    for (const step of [1, 500, 1e6]) {
        assert.equal(fits(headers(100), 1, step), true);
        assert.equal(fits(headers(5000), 1, step), false);
    }
    // Only a header that leaves no doubt about the boundary will do.
    for (const plain of [
        "multipart/form-data; boundary=----WebKitFormBoundaryAbC123",
        'multipart/form-data; boundary="b"',
        "Multipart/Form-Data;boundary=b",
    ])
        assert.ok(multipartLimit(plain, 1), plain);
    for (const other of [
        null,
        "",
        "multipart/form-data",
        "multipart/form-data; boundary=",
        "multipart/form-data; boundary=a; boundary=b",
        "multipart/form-data; boundary=a,b",
        "multipart/form-data; charset=utf-8; boundary=b",
        'multipart/form-data; boundary="b',
        "application/x-www-form-urlencoded",
        "text/plain",
    ])
        assert.equal(multipartLimit(other, 1), undefined, `${other}`);
});

test("a refused body leaves the connection fit for the next request", async () => {
    const limit = 1024 * 1024;
    const server = createServer(async (req, res) => {
        const status = await boundedBody(
            new Request("http://localhost/", {
                method: "POST",
                headers: req.headers as Record<string, string>,
                // Read only when asked, as Next.js hands it on.
                body: req,
                duplex: "half",
            } as unknown as RequestInit),
            limit,
        ).then(
            () => 200,
            (e: { status: number }) => e.status,
        );
        res.writeHead(status).end();
    });
    await new Promise<void>((ready) =>
        server.listen(0, "127.0.0.1", () => ready()),
    );
    const agent = new Agent({ keepAlive: true, maxSockets: 1 });
    const { port } = server.address() as AddressInfo;
    const post = (size: number, chunked: boolean) =>
        new Promise<{ status?: number; reused: boolean; ms: number }>(
            (done, failed) => {
                const from = Date.now();
                const req = httpRequest(
                    {
                        agent,
                        port,
                        host: "127.0.0.1",
                        method: "POST",
                        timeout: 5000,
                        headers: chunked
                            ? { "transfer-encoding": "chunked" }
                            : { "content-length": size },
                    },
                    (res) => {
                        res.resume();
                        res.on("end", () =>
                            done({
                                status: res.statusCode,
                                reused: req.reusedSocket,
                                ms: Date.now() - from,
                            }),
                        );
                    },
                );
                req.on("timeout", () => req.destroy(new Error("Stuck")));
                req.on("error", failed);
                for (let left = size; left > 0; left -= 65536)
                    req.write(Buffer.alloc(Math.min(left, 65536), 97));
                req.end();
            },
        );
    try {
        assert.equal((await post(10, false)).status, 200);
        for (const chunked of [true, false]) {
            assert.equal((await post(limit * 3, chunked)).status, 422);
            const next = await post(10, false);
            assert.equal(next.status, 200);
            assert.ok(next.reused, "The connection was closed");
            assert.ok(next.ms < 1000, `${next.ms} ms`);
        }
    } finally {
        agent.destroy();
        server.close();
    }
});

test("reject unsafe links and forged geometry", () => {
    for (const url of [
        "javascript:alert(1)",
        "file:///tmp/a",
        "http://example.com",
        "https://user:pass@example.com",
    ])
        assert.throws(() => listingUrl(url));
    assert.equal(listingUrl("https://example.com/a"), "https://example.com/a");
    for (const bad of [
        { x: NaN },
        { x: Infinity },
        { x: 2.8 },
        { y: -1.2 },
        { x: 0.15 },
        { yaw: 1 },
        { surfaceId: "anywhere" },
        { surfaceId: "demo-board" },
        { surfaceId: "stall-11-wall-back" },
        { surfaceId: "stall-1-wall-front" },
        { worldId: "demo_store" },
    ])
        assert.throws(() =>
            placement({
                worldId: WORLD_ID,
                surfaceId: "stall-1-wall-back",
                x: 0,
                y: -0.3,
                z: 0.06,
                yaw: 0,
                ...bad,
            }),
        );
});

test("table geometry rejects edge overhang and forged heights", () => {
    const valid = {
        worldId: WORLD_ID,
        surfaceId: "stall-10-table-left",
        x: 0,
        y: 0.9,
        z: 0,
        yaw: 0,
    };
    assert.deepEqual(placement(valid), { x: 0, y: 0.9, z: 0, yaw: 0 });
    for (const invalid of [
        { x: 1.6 },
        { z: -0.5 },
        { z: 0.5 },
        { y: 1 },
        { z: 0.05 },
        { yaw: 7 },
        { yaw: NaN },
        { x: 1.5, yaw: Math.PI / 4 },
        { z: 0.4, yaw: Math.PI / 4 },
    ])
        assert.throws(() => placement({ ...valid, ...invalid }));
});
