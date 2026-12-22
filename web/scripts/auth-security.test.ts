import { NextRequest } from "next/server";
import { Pool } from "pg";

import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readdir, readFile } from "node:fs/promises";
import test from "node:test";

// Sign-in and account security: server-side name and photo rules, password
// reset signing the account out everywhere, invite code guess limits and
// sign-out needing a POST from this site.
//
// Run ONLY against a disposable Postgres server on a 554xx port: the test
// makes its own database there and drops it. Never the development database.
const origin = "http://localhost:3000";
process.env.BETTER_AUTH_URL = origin;
process.env.BETTER_AUTH_SECRET ||= "auth-security-test-secret-0123456789abcdef";

async function rejects(
    fn: () => Promise<unknown>,
    status: number,
    code?: string,
) {
    await assert.rejects(fn, (e: unknown) => {
        const error = e as { status: number; code: string };
        assert.equal(error.status, status, String(e));
        if (code) assert.equal(error.code, code);
        return true;
    });
}

test("sign-in and account security", async (t) => {
    assert.match(
        process.env.DATABASE_URL || "",
        /:554\d\d\//,
        "Use a disposable test Postgres server on a 554xx port",
    );
    const databaseName = `auth_test_${randomUUID().replaceAll("-", "")}`;
    const admin = new Pool({ connectionString: process.env.DATABASE_URL });
    await admin.query(`CREATE DATABASE "${databaseName}"`);
    const url = new URL(process.env.DATABASE_URL as string);
    url.pathname = `/${databaseName}`;
    process.env.DATABASE_URL = url.href;
    const pool = new Pool({ connectionString: process.env.DATABASE_URL });
    const { db } = await import("@/lib/db");
    const { auth } = await import("@/lib/auth");
    const {
        FREE_WRONG_CODES,
        FREE_WRONG_CODES_PER_NETWORK,
        guessNetwork,
        issueCode,
        listCodes,
        normalizeCode,
        redeemCode,
        waitAfterWrongCode,
    } = await import("@/lib/approval");
    const { getSafeRedirect } = await import("@/lib/auth-redirect");
    const proxy = (await import("@/proxy")).default;
    t.after(async () => {
        await db.$disconnect();
        await pool.end();
        await admin.query(`DROP DATABASE "${databaseName}"`);
        await admin.end();
    });
    for (const name of (await readdir("zenstack/migrations"))
        .filter((n) => /^\d/.test(n))
        .sort()) {
        // Six-digit codes from before the longer ones: one still unused, one
        // used (using a code deletes it).
        if (name.endsWith("_longer_approval_codes")) {
            await pool.query(
                "INSERT INTO approval_code VALUES ('012345'), ('543210')",
            );
            await pool.query("DELETE FROM approval_code WHERE code = '543210'");
        }
        await pool.query(
            await readFile(`zenstack/migrations/${name}/migration.sql`, "utf8"),
        );
    }

    const cookieOf = (r: Response) =>
        r.headers
            .getSetCookie()
            .map((h) => h.split(";")[0])
            .join("; ");
    const signUp = (name: unknown, email: string, extra = {}) =>
        auth.api.signUpEmail({
            body: {
                name: name as string,
                email,
                password: "TestPassword123!",
                ...extra,
            },
            asResponse: true,
        });
    async function member(email: string) {
        const r = await signUp("Member", email);
        assert.equal(r.status, 200, await r.clone().text());
        const cookie = cookieOf(r);
        const s = await auth.api.getSession({
            headers: new Headers({ cookie }),
        });
        assert.ok(s);
        return { cookie, id: s.user.id };
    }
    const sessionOf = (cookie: string) =>
        auth.api.getSession({
            headers: new Headers({ cookie }),
            query: { disableCookieCache: true },
        });

    await t.test("guess limits: the network an address counts under", () => {
        assert.equal(guessNetwork("203.0.113.7"), "203.0.113.7");
        assert.equal(guessNetwork("::ffff:203.0.113.7"), "203.0.113.7");
        assert.equal(guessNetwork("2001:db8:1:2:3:4:5:6"), "2001:db8:1:2::/64");
        assert.equal(guessNetwork("2001:db8:1:2::9"), "2001:db8:1:2::/64");
        assert.equal(guessNetwork("2001:db8::1"), "2001:db8:0:0::/64");
        assert.equal(guessNetwork("::1"), "0:0:0:0::/64");
        assert.equal(guessNetwork("unknown"), "unknown");
        // Free wrong codes, then waits that double up to a day.
        assert.equal(waitAfterWrongCode(FREE_WRONG_CODES), 0);
        assert.equal(waitAfterWrongCode(FREE_WRONG_CODES + 1), 60_000);
        assert.equal(waitAfterWrongCode(FREE_WRONG_CODES + 2), 120_000);
        assert.equal(waitAfterWrongCode(FREE_WRONG_CODES + 40), 86_400_000);
        // A network (many people can share one) gets more free codes.
        const free = FREE_WRONG_CODES_PER_NETWORK;
        assert.ok(free > FREE_WRONG_CODES);
        assert.equal(waitAfterWrongCode(free, free), 0);
        assert.equal(waitAfterWrongCode(free + 1, free), 60_000);
    });

    await t.test("redirects work however the site address is written", () => {
        try {
            for (const base of [
                "https://app.example.com",
                "https://app.example.com/",
                "https://App.Example.COM",
            ]) {
                process.env.BETTER_AUTH_URL = base;
                assert.equal(getSafeRedirect("/play?x=1#a"), "/play?x=1#a");
                for (const bad of [
                    "https://evil.example/play",
                    "//evil.example",
                    "/\\evil.example",
                    "/.//evil.example",
                    "javascript:alert(1)",
                ])
                    assert.equal(getSafeRedirect(bad), "/", bad);
            }
        } finally {
            process.env.BETTER_AUTH_URL = origin;
        }
    });

    await t.test("sign-up refuses a bad display name or photo", async () => {
        for (const [name, extra] of [
            ["", {}],
            ["   ", {}],
            ["x".repeat(121), {}],
            ["Line\nbreak", {}],
            ["Bell\u0007", {}],
            ["evil‮eman", {}],
            ["Fine", { image: "http://tracker.example/pixel.png" }],
            ["Fine", { image: "https://user:pass@example.test/a.png" }],
            ["Fine", { image: `https://example.test/${"a".repeat(2048)}` }],
            ["Fine", { image: "javascript:alert(1)" }],
        ] as const) {
            const r = await signUp(name, `${randomUUID()}@example.test`, extra);
            assert.equal(r.status, 400, `${JSON.stringify(name)} ${r.status}`);
            assert.match((await r.json()).message, /display name|photo link/);
        }
        assert.equal(await db.user.count(), 0);

        const r = await signUp("  Ada  ", "ada@example.test", {
            image: " https://example.test/ada.png ",
        });
        assert.equal(r.status, 200, await r.clone().text());
        const user = await db.user.findUniqueOrThrow({
            where: { email: "ada@example.test" },
        });
        assert.equal(user.name, "Ada");
        assert.equal(user.image, "https://example.test/ada.png");
        // Exactly the longest name is fine.
        const longest = await signUp("y".repeat(120), "long@example.test");
        assert.equal(longest.status, 200, await longest.clone().text());
    });

    await t.test("profile updates follow the same rules", async () => {
        const { cookie, id } = await member("editor@example.test");
        const update = (body: Record<string, unknown>) =>
            auth.api.updateUser({
                body,
                headers: new Headers({ cookie }),
                asResponse: true,
            });
        for (const body of [
            { name: "z".repeat(5 * 1024 * 1024) },
            { name: "  " },
            { name: 42 },
            { name: "Tab\there" },
            { image: "http://tracker.example/x.png" },
            { image: { url: "https://example.test" } },
        ]) {
            const r = await update(body);
            assert.equal(r.status, 400, JSON.stringify(body).slice(0, 80));
        }
        let user = await db.user.findUniqueOrThrow({ where: { id } });
        assert.equal(user.name, "Member");
        assert.equal(user.image, null);

        assert.equal(
            (
                await update({
                    name: " New name ",
                    image: "https://e.test/p.png",
                })
            ).status,
            200,
        );
        user = await db.user.findUniqueOrThrow({ where: { id } });
        assert.equal(user.name, "New name");
        assert.equal(user.image, "https://e.test/p.png");
        // A blank photo link clears the photo; a bio-only edit keeps the name.
        assert.equal((await update({ image: "" })).status, 200);
        assert.equal((await update({ bio: "Hello" })).status, 200);
        user = await db.user.findUniqueOrThrow({ where: { id } });
        assert.equal(user.image, null);
        assert.equal(user.name, "New name");
    });

    await t.test(
        "a password reset signs the account out everywhere",
        async () => {
            const { cookie, id } = await member("victim@example.test");
            const again = await auth.api.signInEmail({
                body: {
                    email: "victim@example.test",
                    password: "TestPassword123!",
                },
                asResponse: true,
            });
            const second = cookieOf(again);
            assert.ok(await sessionOf(cookie));
            assert.ok(await sessionOf(second));

            // What the emailed link carries (better-auth's requestPasswordReset).
            const token = randomUUID().replaceAll("-", "");
            const context = await auth.$context;
            await context.internalAdapter.createVerificationValue({
                identifier: `reset-password:${token}`,
                value: id,
                expiresAt: new Date(Date.now() + 3_600_000),
            });
            const reset = await auth.api.resetPassword({
                body: { newPassword: "AnotherPassword456!", token },
                asResponse: true,
            });
            assert.equal(reset.status, 200, await reset.clone().text());
            assert.equal(await sessionOf(cookie), null);
            assert.equal(await sessionOf(second), null);
            assert.equal(await db.session.count({ where: { userId: id } }), 0);
        },
    );

    await t.test("old and new invite codes each work once", async () => {
        const from = (cookie: string) =>
            new Headers({ cookie, "x-forwarded-for": "198.51.100.30" });
        const boss = await member("boss@example.test");
        await db.user.update({
            where: { id: boss.id },
            data: { approved: true, role: "Admin" },
        });
        // The migration kept the unused six-digit code.
        assert.deepEqual(await listCodes(from(boss.cookie)), ["012345"]);
        const issued = await issueCode(from(boss.cookie));
        assert.match(issued, /^[2-9A-HJKMNP-Z]{10}$/);

        assert.equal(normalizeCode(" abcde\u2013fghjk "), "ABCDEFGHJK");
        for (const bad of [
            "",
            "12345",
            "1234567",
            "ABCDEFGHJ0",
            "ABCDEFGHJ",
            7,
        ])
            assert.equal(normalizeCode(bad), null, String(bad));

        const typed = ` ${issued.slice(0, 5)}-${issued.slice(5)} `;
        const later = await member("later@example.test");
        for (const [n, code, stored] of [
            [0, "012 345", "012345"],
            [1, typed.toLowerCase(), issued],
        ] as const) {
            const user = await member(`invited${n}@example.test`);
            await redeemCode(from(user.cookie), code);
            const row = await db.user.findUniqueOrThrow({
                where: { id: user.id },
            });
            assert.equal(row.approved, true);
            await rejects(
                () => redeemCode(from(later.cookie), stored),
                422,
                "INVALID_CODE",
            );
        }
        // The used-up code from before the migration did not come back.
        await rejects(
            () => redeemCode(from(later.cookie), "543210"),
            422,
            "INVALID_CODE",
        );
        assert.deepEqual(await listCodes(from(boss.cookie)), []);
        // A code that is not well-formed is not counted as a guess.
        const key = `invite-guess:user:${later.id}`;
        const guesses = () =>
            db.marketRate.findUniqueOrThrow({ where: { key } });
        assert.equal((await guesses()).count, 3);
        await rejects(() => redeemCode(from(later.cookie), "ABC"), 422);
        assert.equal((await guesses()).count, 3);
        // The database refuses any other form.
        for (const code of ["ABCDEFGHJ0", "abcdefghjk", "ABCDEFGHJ", "1234567"])
            await assert.rejects(
                () =>
                    pool.query("INSERT INTO approval_code VALUES ($1)", [code]),
                /approval_code_code_check/,
            );
    });

    await t.test("wrong invite codes lead to growing waits", async () => {
        await db.approvalCode.create({ data: { code: "123456" } });
        const a = await member("guesser@example.test");
        const from = (cookie: string, ip: string) =>
            new Headers({ cookie, "x-forwarded-for": ip });
        const ip = "198.51.100.1";
        for (let i = 0; i < 6; i++)
            await rejects(
                () => redeemCode(from(a.cookie, ip), "000000"),
                422,
                "INVALID_CODE",
            );
        // The sixth wrong code started a wait: even the right code is not
        // checked now, so a guess during the wait tells the guesser nothing.
        await rejects(
            () => redeemCode(from(a.cookie, ip), "123456"),
            429,
            "TOO_MANY_GUESSES",
        );
        assert.equal(await db.approvalCode.count(), 1);

        // Another account from the same address is not held up by one
        // account's wrong codes: many people can share an address.
        const b = await member("helper@example.test");
        await rejects(
            () => redeemCode(from(b.cookie, ip), "000001"),
            422,
            "INVALID_CODE",
        );
        // But many accounts guessing from one network (here addresses in
        // one IPv6 /64) all wait once the network's free codes are used.
        for (let n = 0; n * 5 <= FREE_WRONG_CODES_PER_NETWORK; n++) {
            const guesser = await member(`net${n}@example.test`);
            for (let i = 0; i < 5; i++) {
                if (n * 5 + i > FREE_WRONG_CODES_PER_NETWORK) break;
                await rejects(
                    () =>
                        redeemCode(
                            from(guesser.cookie, `2001:db8:5:6::${n}:${i + 1}`),
                            "000002",
                        ),
                    422,
                    "INVALID_CODE",
                );
            }
        }
        const c = await member("six@example.test");
        await rejects(
            () => redeemCode(from(c.cookie, "2001:db8:5:6:ffff::1"), "000003"),
            429,
            "TOO_MANY_GUESSES",
        );
        // The guessing account waits from any address.
        await rejects(
            () => redeemCode(from(a.cookie, "192.0.2.50"), "000004"),
            429,
            "TOO_MANY_GUESSES",
        );
        // A fresh account at a fresh address is not held up.
        const d = await member("fresh@example.test");
        await rejects(
            () => redeemCode(from(d.cookie, "192.0.2.99"), "000005"),
            422,
            "INVALID_CODE",
        );

        // Once the wait is over, one more wrong code means twice the wait.
        const waitKey = `invite-guess:user:${a.id}:wait`;
        const past = new Date(Date.now() - 1000);
        await db.marketRate.updateMany({
            where: { key: { endsWith: ":wait" } },
            data: { expiresAt: past },
        });
        await rejects(
            () => redeemCode(from(a.cookie, "192.0.2.51"), "000006"),
            422,
            "INVALID_CODE",
        );
        const wait = await db.marketRate.findUniqueOrThrow({
            where: { key: waitKey },
        });
        const left = wait.expiresAt.getTime() - Date.now();
        assert.ok(left > 110_000 && left <= 120_000, String(left));

        // The right code, after the wait, approves the account and clears
        // its count.
        await db.marketRate.update({
            where: { key: waitKey },
            data: { expiresAt: past },
        });
        await redeemCode(from(a.cookie, "192.0.2.52"), "123456");
        const approved = await db.user.findUniqueOrThrow({
            where: { id: a.id },
        });
        assert.equal(approved.approved, true);
        assert.equal(
            await db.marketRate.count({
                where: { key: { startsWith: `invite-guess:user:${a.id}` } },
            }),
            0,
        );
    });

    await t.test(
        "people sharing a network are not locked out by each other's typos",
        async () => {
            const venue = "198.51.100.77";
            const from = (cookie: string) =>
                new Headers({ cookie, "x-forwarded-for": venue });
            // A sign-up event on shared Wi-Fi: several people mistype.
            for (let n = 0; n * 4 < FREE_WRONG_CODES_PER_NETWORK; n++) {
                const typist = await member(`typist${n}@example.test`);
                for (let i = 0; i < 4; i++)
                    await rejects(
                        () => redeemCode(from(typist.cookie), "999999"),
                        422,
                        "INVALID_CODE",
                    );
            }
            // A newcomer's right code still works, and clears the network.
            await db.approvalCode.create({ data: { code: "654321" } });
            const newcomer = await member("newcomer@example.test");
            await redeemCode(from(newcomer.cookie), "654321");
            assert.equal(
                (
                    await db.user.findUniqueOrThrow({
                        where: { id: newcomer.id },
                    })
                ).approved,
                true,
            );
            assert.equal(
                await db.marketRate.count({
                    where: { key: { startsWith: `invite-guess:ip:${venue}` } },
                }),
                0,
            );
            // So the next mistype starts from nothing, not a wait.
            const late = await member("late@example.test");
            await rejects(
                () => redeemCode(from(late.cookie), "999998"),
                422,
                "INVALID_CODE",
            );
        },
    );

    await t.test("parallel guesses cannot skip the limit", async () => {
        const e = await member("racer@example.test");
        const headers = new Headers({
            cookie: e.cookie,
            "x-forwarded-for": "203.0.113.200",
        });
        const results = await Promise.allSettled(
            Array.from({ length: 15 }, (_, i) =>
                redeemCode(headers, String(900000 + i)),
            ),
        );
        const codes = results.map((r) =>
            r.status === "rejected"
                ? (r.reason as { code: string }).code
                : "OK",
        );
        // Five free wrong codes plus the one that starts the wait.
        assert.equal(codes.filter((c) => c === "INVALID_CODE").length, 6);
        assert.equal(codes.filter((c) => c === "TOO_MANY_GUESSES").length, 9);
    });

    await t.test("signing out takes a POST from this site", async () => {
        const { cookie } = await member("leaver@example.test");
        const request = (method: string, headers: Record<string, string>) =>
            new NextRequest(`${origin}/sign-out`, {
                method,
                headers: { cookie, ...headers },
            });

        // A link, an image or a redirect from anywhere: a page, not a
        // sign-out.
        const get = await proxy(request("GET", {}));
        assert.equal(get.headers.get("x-middleware-next"), "1");
        assert.ok(await sessionOf(cookie));
        // A form on another site, or a request that says nothing of where it
        // comes from.
        for (const headers of <Record<string, string>[]>[
            { origin: "https://evil.example" },
            { origin: "null" },
            { "sec-fetch-site": "cross-site" },
            {},
        ]) {
            const r = await proxy(request("POST", headers));
            assert.equal(r.status, 403, JSON.stringify(headers));
            assert.ok(await sessionOf(cookie));
        }
        assert.equal((await proxy(request("DELETE", {}))).status, 405);

        const r = await proxy(request("POST", { origin }));
        assert.equal(r.status, 303);
        assert.equal(r.headers.get("location"), `${origin}/sign-in`);
        assert.ok(
            r.headers.getSetCookie().some((c) => /session_token=;/.test(c)),
        );
        assert.equal(await sessionOf(cookie), null);
    });
});
