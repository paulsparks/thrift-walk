import { NextRequest } from "next/server";
import { Pool } from "pg";

import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readdir, readFile } from "node:fs/promises";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import test from "node:test";

// Sign-in and account security: server-side name and photo rules, password
// resets, invite code and password guess limits, sessions being renewed,
// sign-out needing a POST from this site, and what the proxy answers while
// the database is away.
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
    const { bioSchema } = await import("@/lib/profile-bio");
    const { getSafeRedirect } = await import("@/lib/auth-redirect");
    const { afterResponsesSettled } = await import("@/lib/after-response");
    const { WRONG_PASSWORDS } = await import("@/lib/sign-in-limit");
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
    /** A request to the auth API as it arrives over HTTP, limits and all. */
    const post = (path: string, ip: string, body: object, cookie = "") =>
        auth.handler(
            new Request(`${origin}/api/auth${path}`, {
                method: "POST",
                headers: {
                    origin,
                    cookie,
                    "content-type": "application/json",
                    "x-forwarded-for": ip,
                },
                body: JSON.stringify(body),
            }),
        );
    const resetToken = async (userId: string) => {
        const token = randomUUID().replaceAll("-", "");
        await (await auth.$context).internalAdapter.createVerificationValue({
            identifier: `reset-password:${token}`,
            value: userId,
            expiresAt: new Date(Date.now() + 3_600_000),
        });
        return token;
    };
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
                // Pages for signing in and out, and API addresses, lead
                // nowhere once someone is signed in.
                for (const useless of [
                    "/sign-in",
                    "/sign-in?redirect=/play",
                    "/sign-up/",
                    "/%73ign-in",
                    "/sign-out",
                    "/forgot-password",
                    "/reset-password?token=x",
                    "/api/scan/x/model",
                    "/play/../api",
                ])
                    assert.equal(getSafeRedirect(useless), "/", useless);
                for (const fine of ["/sign-in-help", "/approval", "/apis"])
                    assert.equal(getSafeRedirect(fine), fine);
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
            // Nothing to see: zero-width characters and blank fillers.
            ["\u200B\u200B", {}],
            ["\u3164", {}],
            ["\u2800", {}],
            ["\u00AD", {}],
            ["\u{E0041}", {}],
            [`e${"\u0301".repeat(40)}`, {}],
            ["Fine", { image: "https://example.test/a\nb.png" }],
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
        // So are joined emoji and scripts that need invisible joiners.
        for (const name of [
            "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}",
            "\u0646\u0645\u06CC\u200C\u062E\u0648\u0627\u0647\u0645",
        ]) {
            const r = await signUp(name, `${randomUUID()}@example.test`);
            assert.equal(r.status, 200, await r.clone().text());
        }
    });

    await t.test("sign-up refuses an endless email address", async () => {
        const domain = `@${"b.".repeat(60)}test`;
        const address = (length: number) =>
            "a".repeat(length - domain.length) + domain;
        await assert.rejects(
            () => signUp("Long", address(255)),
            /254 characters or fewer/,
        );
        const longest = await signUp("Long", address(254));
        assert.equal(longest.status, 200, await longest.clone().text());
    });

    await t.test("names from an identity provider are tidied", async () => {
        const create = auth.options.databaseHooks.user.create.before;
        const nameFor = async (name: string, email = "ada@example.test") =>
            (
                await create(
                    { name, email } as never,
                    { path: "/callback/:id" } as never,
                )
            ).data.name;
        assert.equal(await nameFor("Ada\nLovelace"), "Ada Lovelace");
        assert.equal(await nameFor("\u202EAda"), "Ada");
        assert.equal(
            await nameFor(`Ae${"\u0301".repeat(40)}`),
            `Ae${"\u0301".repeat(8)}`,
        );
        assert.equal(await nameFor("z".repeat(300)), "z".repeat(120));
        assert.equal(await nameFor("\u3164"), "ada");
        assert.equal(await nameFor("\u200B", "\u3164@example.test"), "Member");
    });

    await t.test("a NUL character is refused, not a server error", async () => {
        const { cookie } = await member("nul@example.test");
        const ip = "192.0.2.10";
        const bio = { bio: "one\ntwo" };
        assert.equal((await post("/update-user", ip, bio, cookie)).status, 200);
        assert.ok(bioSchema["~standard"].validate("x\0").issues);
        const newPassword = "AnotherPassword456!";
        for (const [path, body] of [
            ["/reset-password", { token: "a\0b", newPassword }],
            ["/reset-password?token=a%00b", { newPassword }],
            ["/update-user", { bio: "x\0" }],
            ["/update-user", { image: "https://e.test/\0" }],
            ["/revoke-session", { token: "a\0b" }],
        ] as const) {
            const r = await post(path, ip, body, cookie);
            assert.equal(r.status, 400, `${path} ${await r.clone().text()}`);
        }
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
            const token = await resetToken(id);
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

    await t.test("a reset ends the account's other reset links", async () => {
        const a = await member("two-links@example.test");
        const b = await member("one-link@example.test");
        const [older, newer] = [await resetToken(a.id), await resetToken(a.id)];
        const others = await resetToken(b.id);
        const use = async (token: string) => {
            const r = await auth.api.resetPassword({
                body: { newPassword: "AnotherPassword456!", token },
                asResponse: true,
            });
            return [r.status, (await r.json()).code];
        };
        assert.deepEqual(await use(newer), [200, undefined]);
        assert.deepEqual(await use(older), [400, "INVALID_TOKEN"]);
        assert.deepEqual(await use(others), [200, undefined]);
    });

    await t.test(
        "a reset email is answered at once and leads to the form",
        async (t) => {
            const got: { to: string; resetUrl: string }[] = [];
            // A slow mail service.
            const mail = createServer(async (request, response) => {
                let body = "";
                for await (const chunk of request) body += chunk;
                setTimeout(() => {
                    got.push(JSON.parse(body));
                    response.end();
                }, 1500);
            });
            await new Promise<void>((done) =>
                mail.listen(0, "127.0.0.1", done),
            );
            process.env.RESET_EMAIL_WEBHOOK_URL = `http://127.0.0.1:${(mail.address() as AddressInfo).port}`;
            t.after(() => {
                delete process.env.RESET_EMAIL_WEBHOOK_URL;
                mail.close();
            });
            await member("forgetful@example.test");
            const ask = async (email: string, redirectTo?: string) => {
                const started = performance.now();
                const r = await auth.api.requestPasswordReset({
                    body: { email, redirectTo },
                    asResponse: true,
                });
                assert.equal(r.status, 200);
                return performance.now() - started;
            };
            // Whoever asks can't tell from the time whether there is an
            // account, and can't choose the page the link leads to.
            const known = [
                await ask("forgetful@example.test", "/terms"),
                await ask("forgetful@example.test"),
            ];
            const unknown = await ask("nobody@example.test", "/terms");
            for (const ms of [...known, unknown])
                assert.ok(ms < 1000, `${ms} ms`);
            // The emails still go out.
            await afterResponsesSettled();
            assert.equal(got.length, 2);
            for (const { to, resetUrl } of got) {
                assert.equal(to, "forgetful@example.test");
                const url = new URL(resetUrl);
                assert.equal(
                    url.searchParams.get("callbackURL"),
                    "/reset-password",
                );
                const landing = await auth.handler(new Request(url));
                assert.equal(landing.status, 302);
                assert.match(
                    landing.headers.get("location") ?? "",
                    /^http:\/\/localhost:3000\/reset-password\?token=\w+$/,
                );
            }
        },
    );

    await t.test("people sharing a network can sign in together", async () => {
        const emails = Array.from(
            { length: 5 },
            (_, i) => `w${i}@example.test`,
        );
        const password = "TestPassword123!";
        const ip = "198.51.100.60";
        for (const email of emails)
            assert.equal(
                (
                    await post("/sign-up/email", ip, {
                        name: "W",
                        email,
                        password,
                    })
                ).status,
                200,
            );
        for (const email of emails)
            assert.equal(
                (await post("/sign-in/email", ip, { email, password })).status,
                200,
            );
        // There is still a limit.
        const more = await Promise.all(
            Array.from({ length: 10 }, () =>
                post("/sign-in/email", ip, { email: emails[0], password: "x" }),
            ),
        );
        assert.equal(more.filter((r) => r.status === 429).length, 5);
    });

    await t.test("wrong passwords for one member are slowed", async () => {
        const email = "target@example.test";
        const { id } = await member(email);
        await member("neighbour@example.test");
        const ip = "198.51.100.61";
        // Past the limit on sign-ins as a whole, which is not tested here.
        const signIn = (who: string, password: string, from: string) =>
            auth.api
                .signInEmail({
                    body: { email: who, password },
                    headers: new Headers({ "x-forwarded-for": from }),
                })
                .then(
                    () => 200,
                    (e: { statusCode: number }) => e.statusCode,
                );
        const right = "TestPassword123!";
        const wrong = async (times: number, who = email) => {
            for (let i = 0; i < times; i++)
                assert.equal(await signIn(who, `wrong${i}`, ip), 401);
        };
        // A right password in between starts the count again.
        await wrong(WRONG_PASSWORDS - 1);
        assert.equal(await signIn(email, right, ip), 200);
        await wrong(WRONG_PASSWORDS);
        assert.equal(await signIn(email, "wrong", ip), 429);
        assert.equal(await signIn(email.toUpperCase(), right, ip), 429);
        // Only for that member from that network: a stranger can't keep
        // the member out, nor anyone else on the network.
        assert.equal(await signIn(email, right, "198.51.100.62"), 200);
        assert.equal(await signIn("neighbour@example.test", right, ip), 200);
        // An address without an account is answered the same way.
        await wrong(WRONG_PASSWORDS, "nobody@example.test");
        assert.equal(await signIn("nobody@example.test", "x", ip), 429);
        // The wait ends by itself.
        await db.marketRate.updateMany({
            where: { key: { startsWith: `sign-in:${ip}:` } },
            data: { expiresAt: new Date(Date.now() - 1000) },
        });
        await wrong(WRONG_PASSWORDS);
        assert.equal(await signIn(email, right, ip), 429);
        await wrong(WRONG_PASSWORDS, "neighbour@example.test");
        // A password reset ends it too, wherever the link was opened.
        const newPassword = "AnotherPassword456!";
        const token = await resetToken(id);
        const phone = "203.0.113.61";
        assert.equal(
            (await post("/reset-password", phone, { token, newPassword }))
                .status,
            200,
        );
        assert.equal(await signIn(email, newPassword, ip), 200);
        // Only the member's own count is gone.
        assert.equal(await signIn("neighbour@example.test", "x", ip), 429);
    });

    await t.test(
        "an open session can't be used to guess the password",
        async () => {
            const { cookie } = await member("open@example.test");
            for (const [path, body] of [
                ["/verify-password", { password: "TestPassword123!" }],
                [
                    "/change-password",
                    {
                        currentPassword: "TestPassword123!",
                        newPassword: "AnotherPassword456!",
                    },
                ],
            ] as const)
                assert.equal(
                    (await post(path, "198.51.100.63", body, cookie)).status,
                    404,
                );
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

    await t.test(
        "a network's wait does not hold up codes that can't be guessed",
        async () => {
            const venue = "198.51.100.78";
            const from = (cookie: string) =>
                new Headers({ cookie, "x-forwarded-for": venue });
            const key = `invite-guess:ip:${venue}`;
            const count = () => db.marketRate.count({ where: { key } });
            // Wrong long codes count for the account only.
            const typist = await member("long-typist@example.test");
            for (let i = 0; i < 6; i++)
                await rejects(
                    () => redeemCode(from(typist.cookie), "ZZZZZZZZZZ"),
                    422,
                    "INVALID_CODE",
                );
            assert.equal(await count(), 0);
            await db.approvalCode.createMany({
                data: [{ code: "WXYZABCD23" }, { code: "246813" }],
            });
            await rejects(
                () => redeemCode(from(typist.cookie), "WXYZABCD23"),
                429,
                "TOO_MANY_GUESSES",
            );
            // Someone else's guesses at six-digit codes made the network wait.
            const later = new Date(Date.now() + 3_600_000);
            await db.marketRate.createMany({
                data: [
                    { key, count: 21, expiresAt: later },
                    { key: `${key}:wait`, count: 0, expiresAt: later },
                ],
            });
            const invited = await member("invited-late@example.test");
            await rejects(
                () => redeemCode(from(invited.cookie), "246813"),
                429,
                "TOO_MANY_GUESSES",
            );
            await redeemCode(from(invited.cookie), "WXYZABCD23");
            const { approved } = await db.user.findUniqueOrThrow({
                where: { id: invited.id },
            });
            assert.equal(approved, true);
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

    await t.test("visiting renews the session and its cookie", async (t) => {
        t.mock.timers.enable({ apis: ["setTimeout"] });
        const { cookie, id } = await member("regular@example.test");
        await db.user.update({ where: { id }, data: { approved: true } });
        const DAY = 86_400_000;
        const daysLeft = async () => {
            const [s] = await db.session.findMany({ where: { userId: id } });
            return Math.round((s.expiresAt.getTime() - Date.now()) / DAY);
        };
        const age = (days: number) =>
            db.session.updateMany({
                where: { userId: id },
                data: { expiresAt: new Date(Date.now() + (7 - days) * DAY) },
            });
        const visit = (path: string) =>
            proxy(new NextRequest(`${origin}${path}`, { headers: { cookie } }));

        for (const path of ["/", "/api/market/world"]) {
            await age(2);
            const r = await visit(path);
            assert.equal(r.headers.get("x-middleware-next"), "1");
            const [renewed, ...rest] = r.headers.getSetCookie();
            assert.deepEqual(rest, []);
            assert.ok(renewed.startsWith(`${cookie};`), renewed);
            assert.match(renewed, /Max-Age=604800/);
            assert.equal(await daysLeft(), 7);
            // In case that answer got lost, the next ones bring it too.
            assert.deepEqual((await visit(path)).headers.getSetCookie(), [
                renewed,
            ]);
            assert.deepEqual(
                (await visit("/game/index.js")).headers.getSetCookie(),
                [],
            );
            // After a minute, once a day is enough.
            t.mock.timers.tick(60_000);
            assert.deepEqual((await visit(path)).headers.getSetCookie(), []);
        }
        // A check that can't pass the cookie on leaves the renewal to one
        // that can, and so does a file, which may be cached.
        await age(2);
        assert.ok(await sessionOf(cookie));
        for (const path of [
            "/game/index.js",
            "/game/index.html",
            "/_next/image?url=%2Fhelp.png&w=640&q=75",
        ]) {
            const r = await visit(path);
            assert.equal(r.headers.get("x-middleware-next"), "1");
            assert.deepEqual(r.headers.getSetCookie(), []);
        }
        assert.equal(await daysLeft(), 5);
        // A sign-out that comes between reading the session and renewing it
        // (here: the renewal finds no row) is a sign-out, not an outage.
        await pool.query(`
            CREATE FUNCTION gone() RETURNS trigger LANGUAGE plpgsql
                AS 'BEGIN RETURN NULL; END';
            CREATE TRIGGER gone BEFORE UPDATE ON session
                FOR EACH ROW EXECUTE FUNCTION gone()`);
        const gone = await visit("/play");
        assert.equal(gone.status, 307);
        assert.match(gone.headers.get("location") ?? "", /\/sign-in\?/);
        await pool.query("DROP FUNCTION gone() CASCADE");
        // Someone still waiting for approval is renewed as well.
        await db.user.update({ where: { id }, data: { approved: false } });
        const waiting = await visit("/play");
        assert.match(waiting.headers.get("location") ?? "", /\/approval\?/);
        assert.equal(waiting.headers.getSetCookie().length, 1);
        // A session that has run out is not.
        await age(8);
        const out = await visit("/play");
        assert.match(out.headers.get("location") ?? "", /\/sign-in\?/);
        assert.deepEqual(out.headers.getSetCookie(), []);
    });

    await t.test("without the database nobody gets in, politely", async () => {
        const { cookie, id } = await member("unlucky@example.test");
        await db.user.update({ where: { id }, data: { approved: true } });
        const visit = (path: string) =>
            proxy(new NextRequest(`${origin}${path}`, { headers: { cookie } }));
        await pool.query("ALTER TABLE session RENAME TO session_away");
        try {
            const page = await visit("/profile?tab=stores");
            const api = await visit("/api/market/session");
            const file = await visit("/game/index.wasm");
            for (const r of [page, api, file]) {
                assert.equal(r.status, 503);
                assert.equal(r.headers.get("retry-after"), "30");
                assert.equal(r.headers.get("cache-control"), "no-store");
                assert.equal(r.headers.get("x-middleware-next"), null);
            }
            assert.match(page.headers.get("content-type") ?? "", /text\/html/);
            assert.match(await page.text(), /Try again/);
            const body = await api.json();
            assert.equal(body.code, "UNAVAILABLE");
            assert.equal(body.error, body.message);
            assert.equal(await file.text(), "");
        } finally {
            await pool.query("ALTER TABLE session_away RENAME TO session");
        }
        const back = await visit("/profile");
        assert.equal(back.headers.get("x-middleware-next"), "1");
    });
});
