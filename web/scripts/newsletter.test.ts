import { Pool } from "pg";

import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";

// The footer's mailing list: validation, signing up twice, unsubscribing,
// rate limits, who can see the list, and the welcome email.
// Run ONLY against a disposable Postgres server (see README): the test makes
// its own database there and drops it. Never the development database.
const origin = "http://localhost:3000";

test("newsletter: signup, unsubscribe, limits and access", async (t) => {
    assert.match(
        process.env.DATABASE_URL || "",
        /:554\d\d\//,
        "Use a disposable test Postgres server on a 554xx port",
    );
    // Email starts switched off; the welcome email tests turn routes on.
    for (const name of [
        "SMTP_HOST",
        "SMTP_PORT",
        "SMTP_USER",
        "SMTP_PASS",
        "SMTP_SECURE",
        "EMAIL_FROM",
        "EMAIL_OUTBOX_DIR",
        "RESET_EMAIL_WEBHOOK_URL",
    ])
        delete process.env[name];
    const databaseName = `newsletter_test_${randomUUID().replaceAll("-", "")}`;
    const admin = new Pool({ connectionString: process.env.DATABASE_URL });
    await admin.query(`CREATE DATABASE "${databaseName}"`);
    const url = new URL(process.env.DATABASE_URL as string);
    url.pathname = `/${databaseName}`;
    process.env.DATABASE_URL = url.href;
    const pool = new Pool({ connectionString: process.env.DATABASE_URL });
    const { db, dbWithAuth } = await import("@/lib/db");
    const { auth } = await import("@/lib/auth");
    const { afterResponsesSettled } = await import("@/lib/after-response");
    const newsletter = await import("@/lib/newsletter");
    const welcome = await import("@/lib/newsletter-welcome");
    const { MarketError } = await import("@/lib/market/validation");
    const signupRoute = await import("@/app/api/newsletter/route");
    const unsubscribeRoute = await import(
        "@/app/api/newsletter/unsubscribe/route"
    );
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

    const users: { cookie: string; id: string }[] = [];
    for (const name of ["Alice", "Bob", "Cy", "Dee", "Eve", "Fay"]) {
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
        users.push({ cookie, id: s.user.id });
    }
    const [alice, bob, cy, ...others] = users;
    // Cy stays unapproved; Alice is an administrator.
    await db.user.updateMany({
        where: { id: { not: cy.id } },
        data: { approved: true },
    });
    await db.user.update({ where: { id: alice.id }, data: { role: "Admin" } });

    const resetLimits = () => pool.query("DELETE FROM market_rate");
    const rows = async () =>
        (
            await pool.query(
                `SELECT email, "userId", "unsubscribeToken" AS token, "unsubscribedAt" AS "unsubscribedAt", "createdAt"
                 FROM newsletter_subscriber ORDER BY email`,
            )
        ).rows;
    let ipCounter = 0;
    const freshIp = () => `203.0.113.${++ipCounter}`;
    const post = (
        body: string,
        {
            cookie = bob.cookie,
            type = "application/json",
            from = origin,
            ip = freshIp(),
            headers = {},
        }: {
            cookie?: string;
            type?: string;
            from?: string | null;
            ip?: string;
            headers?: Record<string, string>;
        } = {},
    ) =>
        signupRoute.POST(
            new Request(`${origin}/api/newsletter`, {
                method: "POST",
                headers: {
                    cookie,
                    "content-type": type,
                    "x-forwarded-for": ip,
                    ...(from ? { origin: from } : {}),
                    ...headers,
                },
                body,
            }),
        );
    const join = (email: unknown, options = {}) =>
        post(JSON.stringify({ email }), options);

    await t.test("addresses are trimmed, lower-cased and checked", () => {
        const ok = [
            [" Alice.Smith+tw@Example.COM ", "alice.smith+tw@example.com"],
            ["a@b.co", "a@b.co"],
            ["first_last@mail.example.org", "first_last@mail.example.org"],
            ["x-1@sub-domain.example.io", "x-1@sub-domain.example.io"],
        ];
        for (const [input, expected] of ok)
            assert.equal(newsletter.normalizeEmail(input), expected);
        // The longest address allowed: 64 + 1 + 189 = 254 characters.
        const longest = `${"a".repeat(64)}@${`${"b".repeat(61)}.`.repeat(3)}com`;
        assert.equal(longest.length, 254);
        assert.equal(newsletter.normalizeEmail(longest), longest);
        const bad: unknown[] = [
            undefined,
            null,
            42,
            ["a@b.co"],
            "",
            "   ",
            "plain",
            "a@b",
            "a@@b.co",
            "a@b..co",
            "a..b@c.co",
            ".a@b.co",
            "a.@b.co",
            "a@-b.co",
            "a@b-.co",
            "a@b.c0m",
            "a@b.c",
            "a b@c.co",
            "a@b c.co",
            "<script>@b.co",
            "=cmd@b.co",
            '"quoted"@b.co',
            "a@b.co\nBcc: x@y.co",
            `${"a".repeat(65)}@b.co`,
            `${"a".repeat(64)}@${`${"b".repeat(61)}.`.repeat(3)}comx`,
        ];
        for (const value of bad)
            assert.throws(
                () => newsletter.normalizeEmail(value),
                (e: unknown) =>
                    e instanceof MarketError &&
                    e.status === 422 &&
                    e.code === "INVALID_EMAIL",
                `accepted ${JSON.stringify(value)}`,
            );
    });

    await t.test("the signup route turns away bad requests", async () => {
        await resetLimits();
        const status = async (r: Response) => [
            r.status,
            ((await r.json()) as { error?: string }).error,
        ];
        // From another site, or with no Origin at all.
        assert.equal(
            (await join("bob@example.test", { from: "https://evil.test" }))
                .status,
            403,
        );
        assert.equal(
            (await join("bob@example.test", { from: null })).status,
            403,
        );
        // Not JSON: a cross-site form can't send it, and the form never does.
        for (const type of [
            "text/plain",
            "application/x-www-form-urlencoded",
            "multipart/form-data; boundary=x",
            "",
        ])
            assert.equal(
                (await post(JSON.stringify({ email: "b@b.co" }), { type }))
                    .status,
                415,
            );
        assert.equal(
            (
                await post(JSON.stringify({ email: "b@b.co" }), {
                    type: "application/json; charset=utf-8",
                })
            ).status,
            200,
        );
        // Signed out, and signed in but not approved.
        assert.deepEqual(await status(await join("b@b.co", { cookie: "" })), [
            401,
            "Sign in to join the list.",
        ]);
        assert.equal((await join("b@b.co", { cookie: cy.cookie })).status, 403);
        // Too big, said up front or not.
        const big = JSON.stringify({ email: "b@b.co", pad: "x".repeat(4000) });
        assert.equal((await post(big)).status, 413);
        assert.equal(
            (
                await post(JSON.stringify({ email: "b@b.co" }), {
                    headers: { "content-length": "999999" },
                })
            ).status,
            413,
        );
        const chunked = signupRoute.POST(
            new Request(`${origin}/api/newsletter`, {
                method: "POST",
                headers: {
                    cookie: bob.cookie,
                    origin,
                    "content-type": "application/json",
                },
                body: new ReadableStream({
                    start(c) {
                        c.enqueue(new TextEncoder().encode(big));
                        c.close();
                    },
                }),
                duplex: "half",
            } as RequestInit),
        );
        assert.equal((await chunked).status, 413);
        // Not an object, not JSON, not an address.
        for (const body of ["[]", "null", '"b@b.co"', "{", ""])
            assert.equal((await post(body)).status, 422, body);
        assert.deepEqual(await status(await join("not an address")), [
            422,
            "That doesn’t look like an email address. Check it and try again.",
        ]);
        assert.equal((await join(undefined)).status, 422);
        await resetLimits();
    });

    await t.test(
        "signing up twice is one row and the same answer",
        async () => {
            await resetLimits();
            await pool.query("DELETE FROM newsletter_subscriber");
            const first = await join("  Bob.Jones@Example.TEST ");
            assert.equal(first.status, 200);
            const answer = await first.json();
            assert.deepEqual(answer, {
                ok: true,
                message: newsletter.SUBSCRIBED_MESSAGE,
            });
            const [row] = await rows();
            assert.equal(row.email, "bob.jones@example.test");
            assert.equal(row.userId, bob.id);
            assert.match(row.token, /^[A-Za-z0-9_-]{43}$/);
            assert.equal(row.unsubscribedAt, null);

            // Again, typed differently, and by someone else: nothing changes and
            // the answer doesn't say the address was already there.
            const again = await join("BOB.JONES@example.test", {
                cookie: others[0].cookie,
            });
            assert.equal(again.status, 200);
            assert.deepEqual(await again.json(), answer);
            assert.deepEqual(await rows(), [row]);

            // Unsubscribed, then signed up again by a member whose address
            // it isn't (even the one who first added it): it stays off the
            // list, and the answer is the same.
            assert.equal(await newsletter.unsubscribe(row.token), true);
            const [left] = await rows();
            assert.notEqual(left.unsubscribedAt, null);
            for (const cookie of [bob.cookie, others[0].cookie]) {
                const again = await join("bob.jones@example.test", { cookie });
                assert.equal(again.status, 200);
                assert.deepEqual(await again.json(), answer);
            }
            assert.deepEqual(await rows(), [left]);

            // A member's own address that unsubscribed: signing it up again
            // doesn't undo that (it takes the emailed link, tested below),
            // and the answer is the one their own address always gets.
            const ownAnswer = {
                ok: true,
                message: newsletter.OWN_ADDRESS_NO_EMAIL_MESSAGE,
            };
            const joined = await join("bob@example.test");
            assert.deepEqual(await joined.json(), ownAnswer);
            const own = (await rows()).find(
                (r) => r.email === "bob@example.test",
            );
            assert.equal(await newsletter.unsubscribe(own.token), true);
            const back = await join(" Bob@Example.test ");
            assert.deepEqual(await back.json(), ownAnswer);
            // Someone else signing it up cannot undo Bob's opt-out either.
            await join("bob@example.test", { cookie: others[0].cookie });
            assert.notEqual(
                (await rows()).find((r) => r.email === "bob@example.test")
                    .unsubscribedAt,
                null,
            );

            // Many at once still leave one row.
            await Promise.all(
                Array.from({ length: 5 }, (_, i) =>
                    newsletter.subscribe(
                        "race@example.test",
                        others[1].id,
                        `198.51.100.${i}`,
                    ),
                ),
            );
            assert.equal(
                (await rows()).filter((r) => r.email === "race@example.test")
                    .length,
                1,
            );
            await resetLimits();
        },
    );

    await t.test("unsubscribe links", async () => {
        await resetLimits();
        await pool.query("DELETE FROM newsletter_subscriber");
        await newsletter.subscribe("dee@example.test", bob.id, freshIp());
        await newsletter.subscribe("keep@example.test", bob.id, freshIp());
        const deeIsBack = () =>
            pool.query(
                `UPDATE newsletter_subscriber SET "unsubscribedAt" = NULL
                 WHERE email = 'dee@example.test'`,
            );
        const { token } = (await rows()).find(
            (r) => r.email === "dee@example.test",
        );
        const link = newsletter.unsubscribeUrl(token, origin);
        assert.equal(
            link,
            `${origin}/api/newsletter/unsubscribe?token=${token}`,
        );
        const active = async () =>
            (await rows())
                .filter((r) => r.unsubscribedAt === null)
                .map((r) => r.email);

        // Opening the link (or a mail scanner fetching it) changes nothing.
        for (let i = 0; i < 3; i++) {
            const page = await unsubscribeRoute.GET(new Request(link));
            assert.equal(page.status, 200);
            const html = await page.text();
            assert.match(html, /Leave the mailing list\?/);
            assert.match(html, /<form method="post"/);
            assert.ok(html.includes(`value="${token}"`));
            assert.match(
                page.headers.get("content-security-policy") || "",
                /frame-ancestors 'none'/,
            );
            assert.equal(page.headers.get("referrer-policy"), "no-referrer");
        }
        assert.deepEqual(await active(), [
            "dee@example.test",
            "keep@example.test",
        ]);
        for (const bad of [
            "",
            "short",
            `${token}x`,
            `${token.slice(0, 42)}=`,
            "<b>",
        ]) {
            const r = await unsubscribeRoute.GET(
                new Request(
                    `${origin}/api/newsletter/unsubscribe?token=${encodeURIComponent(bad)}`,
                ),
            );
            assert.equal(r.status, 400);
            assert.ok(!(await r.text()).includes("<b>"));
        }
        assert.equal(
            (
                await unsubscribeRoute.GET(
                    new Request(`${origin}/api/newsletter/unsubscribe`),
                )
            ).status,
            400,
        );

        // The page's button.
        const press = () =>
            unsubscribeRoute.POST(
                new Request(`${origin}/api/newsletter/unsubscribe`, {
                    method: "POST",
                    headers: {
                        "content-type": "application/x-www-form-urlencoded",
                        "x-forwarded-for": freshIp(),
                    },
                    body: new URLSearchParams({ token }).toString(),
                }),
            );
        const done = await press();
        assert.equal(done.status, 200);
        assert.match(await done.text(), /You’re unsubscribed/);
        assert.deepEqual(await active(), ["keep@example.test"]);
        const when = (await rows())[0].unsubscribedAt;
        assert.ok(when);
        // Pressing it again is fine and keeps the first time.
        const twice = await press();
        assert.equal(twice.status, 200);
        assert.deepEqual((await rows())[0].unsubscribedAt, when);

        // A well-formed token that isn't on the list.
        const unknown = randomBytes(32).toString("base64url");
        assert.equal(await newsletter.unsubscribe(unknown), false);
        assert.equal(await newsletter.unsubscribe("nope"), false);
        assert.equal(await newsletter.unsubscribe(undefined), false);
        const missing = await unsubscribeRoute.POST(
            new Request(`${origin}/api/newsletter/unsubscribe`, {
                method: "POST",
                headers: {
                    "content-type": "application/x-www-form-urlencoded",
                },
                body: `token=${unknown}`,
            }),
        );
        assert.equal(missing.status, 404);
        assert.match(await missing.text(), /This link doesn’t work/);

        // One-click unsubscribe from a mail client (RFC 8058): the token in
        // the URL, the body form-encoded or multipart.
        await deeIsBack();
        const oneClick = await unsubscribeRoute.POST(
            new Request(link, {
                method: "POST",
                headers: {
                    "content-type": "application/x-www-form-urlencoded",
                },
                body: "List-Unsubscribe=One-Click",
            }),
        );
        assert.equal(oneClick.status, 200);
        assert.equal(await oneClick.text(), "Unsubscribed.");
        assert.deepEqual(await active(), ["keep@example.test"]);

        await deeIsBack();
        const form = new FormData();
        form.set("List-Unsubscribe", "One-Click");
        const multipart = await unsubscribeRoute.POST(
            new Request(link, { method: "POST", body: form }),
        );
        assert.equal(multipart.status, 200);
        assert.deepEqual(await active(), ["keep@example.test"]);

        // An oversized body is refused before anything is looked up.
        await deeIsBack();
        const huge = await unsubscribeRoute.POST(
            new Request(link, {
                method: "POST",
                headers: {
                    "content-type": "application/x-www-form-urlencoded",
                },
                body: `List-Unsubscribe=One-Click&pad=${"x".repeat(5000)}`,
            }),
        );
        assert.equal(huge.status, 413);
        assert.deepEqual(await active(), [
            "dee@example.test",
            "keep@example.test",
        ]);
        await resetLimits();
    });

    await t.test("rejoining takes a link sent to the address", async (t) => {
        await resetLimits();
        await pool.query("DELETE FROM newsletter_subscriber");
        const outbox = await mkdtemp(path.join(tmpdir(), "tw-outbox-"));
        t.after(async () => {
            delete process.env.EMAIL_OUTBOX_DIR;
            delete process.env.EMAIL_DAILY_LIMIT;
            await rm(outbox, { recursive: true, force: true });
        });
        process.env.EMAIL_OUTBOX_DIR = outbox;
        const address = "bob@example.test";
        const row = async () => (await rows()).find((r) => r.email === address);
        const allowMore = () =>
            pool.query(
                "DELETE FROM market_rate WHERE key NOT LIKE 'newsletter:rejoin:%'",
            );
        const rejoinMails = async () => {
            await afterResponsesSettled();
            const found = [];
            // File names start with the time, so this is oldest first.
            for (const name of (await readdir(outbox)).sort()) {
                const mail = parseEml(
                    await readFile(path.join(outbox, name), "utf8"),
                );
                if (mail.text.includes("?rejoin=")) found.push(mail);
            }
            return found;
        };
        const linkIn = (mail: ParsedEmail) => {
            const link = mail.text.match(/^\S+\?rejoin=\S+$/m)?.[0];
            assert.ok(link, mail.text);
            return link;
        };
        const confirm = (token: string, ip = freshIp()) =>
            unsubscribeRoute.POST(
                new Request(`${origin}/api/newsletter/unsubscribe`, {
                    method: "POST",
                    headers: {
                        "content-type": "application/x-www-form-urlencoded",
                        "x-forwarded-for": ip,
                    },
                    body: new URLSearchParams({ rejoin: token }).toString(),
                }),
            );
        const tokenIn = (link: string) =>
            new URL(link).searchParams.get("rejoin") as string;

        // Joining for the first time, and again while on the list: on the
        // list at once, no link, and the same answer both times.
        const fresh = await (await join(address)).json();
        assert.deepEqual(fresh, {
            ok: true,
            message: newsletter.OWN_ADDRESS_MESSAGE,
        });
        const start = await row();
        assert.equal(start.unsubscribedAt, null);
        assert.deepEqual(await (await join(address)).json(), fresh);
        assert.equal((await rejoinMails()).length, 0);

        // After unsubscribing: the same answer, still off the list, and one
        // email with a link.
        await newsletter.unsubscribe(start.token);
        const left = await row();
        assert.deepEqual(await (await join(address)).json(), fresh);
        assert.deepEqual(await row(), left);
        const [mail, ...extra] = await rejoinMails();
        assert.deepEqual(extra, []);
        assert.equal(mail.headers.to, address);
        assert.equal(mail.headers["list-unsubscribe"], undefined);
        const link = linkIn(mail);
        assert.ok(link.startsWith(`${newsletter.siteOrigin()}/api/`));
        assert.ok(mail.html.includes(`href="${link}"`));
        // Someone else typing the address causes no email.
        await join(address, { cookie: others[0].cookie });
        assert.equal((await rejoinMails()).length, 1);

        // Opening the link changes nothing.
        const token = tokenIn(link);
        const opened = await unsubscribeRoute.GET(new Request(link));
        assert.equal(opened.status, 200);
        const html = await opened.text();
        assert.ok(html.includes(`name="rejoin" value="${token}"`));
        assert.match(
            opened.headers.get("content-security-policy") || "",
            /frame-ancestors 'none'/,
        );
        assert.equal(opened.headers.get("referrer-policy"), "no-referrer");
        assert.deepEqual(await row(), left);
        const odd = await unsubscribeRoute.GET(
            new Request(`${origin}/api/newsletter/unsubscribe?rejoin=%3Cb%3E`),
        );
        assert.equal(odd.status, 400);
        assert.ok(!(await odd.text()).includes("<b>"));

        // Changed tokens, and a mail client's one-click POST, do nothing.
        const [id, expires, signature] = token.split(".");
        for (const bad of [
            `${id}.${Number(expires) + 1}.${signature}`,
            `${id}.${expires}.${"0".repeat(64)}`,
            `${randomUUID()}.${expires}.${signature}`,
        ])
            assert.equal((await confirm(bad)).status, 404);
        for (const bad of ["", "<b>", start.token])
            assert.equal((await confirm(bad)).status, 400);
        const oneClick = await unsubscribeRoute.POST(
            new Request(link, {
                method: "POST",
                headers: {
                    "content-type": "application/x-www-form-urlencoded",
                },
                body: "List-Unsubscribe=One-Click",
            }),
        );
        assert.equal(oneClick.status, 400);
        assert.deepEqual(await row(), left);

        // An expired link. Its signature is right: only the clock moved.
        const realNow = Date.now;
        Date.now = () =>
            realNow() + (newsletter.REJOIN_LINK_SECONDS + 1) * 1000;
        try {
            assert.equal(await newsletter.confirmRejoin(token), false);
        } finally {
            Date.now = realNow;
        }
        assert.deepEqual(await row(), left);

        // The button puts the address back, as it was, once.
        const done = await confirm(token);
        assert.equal(done.status, 200);
        assert.match(await done.text(), /You’re back on the list/);
        assert.deepEqual(await row(), start);
        assert.equal((await confirm(token)).status, 404);

        // Unsubscribed again: the old link stays dead, a new one works.
        await newsletter.unsubscribe(start.token);
        assert.equal((await confirm(token)).status, 404);
        assert.ok((await row()).unsubscribedAt);
        await allowMore();
        await join(address);
        const second = linkIn((await rejoinMails())[1]);
        assert.equal((await confirm(tokenIn(second))).status, 200);
        assert.equal((await row()).unsubscribedAt, null);
        await newsletter.unsubscribe(start.token);

        // A failed email, or a used-up day, doesn't count against the
        // address; after that it gets one more this week, and no fourth.
        const blocked = path.join(outbox, "not-a-folder");
        await writeFile(blocked, "");
        process.env.EMAIL_OUTBOX_DIR = blocked;
        await allowMore();
        await join(address);
        await afterResponsesSettled();
        await rm(blocked);
        process.env.EMAIL_OUTBOX_DIR = outbox;
        process.env.EMAIL_DAILY_LIMIT = "2";
        await allowMore();
        await pool.query(
            `INSERT INTO market_rate (key, count, "expiresAt")
             VALUES ('email:day:list', 1, now() + interval '1 day')`,
        );
        await join(address);
        assert.equal((await rejoinMails()).length, 2);
        delete process.env.EMAIL_DAILY_LIMIT;
        for (let i = 0; i < 3; i++) {
            await allowMore();
            assert.deepEqual(await (await join(address)).json(), fresh);
        }
        assert.equal(
            (await rejoinMails()).length,
            newsletter.REJOIN_EMAILS_PER_WEEK,
        );

        // Confirming shares the unsubscribe limit per IP address.
        await resetLimits();
        for (let i = 0; i < newsletter.UNSUBSCRIBE_LIMIT_PER_IP; i++)
            assert.equal((await confirm(token, "192.0.2.98")).status, 404);
        assert.equal((await confirm(token, "192.0.2.98")).status, 429);
        await resetLimits();
    });

    await t.test(
        "signups are rate limited per account and per IP",
        async () => {
            await resetLimits();
            await resetLimits();
            const ip = "192.0.2.10";
            // Five a minute for one account, whatever the address.
            for (let i = 0; i < newsletter.SUBSCRIBE_LIMIT_PER_USER; i++)
                assert.equal(
                    (await join(`limit${i}@example.test`, { ip: freshIp() }))
                        .status,
                    200,
                );
            const limited = await join("limit-more@example.test", {
                ip: freshIp(),
            });
            assert.equal(limited.status, 429);
            assert.deepEqual(await limited.json(), {
                error: "Too many requests. Try again shortly.",
                code: "RATE_LIMITED",
            });
            // Invalid attempts count too, so guessing costs the same.
            await resetLimits();
            for (let i = 0; i < newsletter.SUBSCRIBE_LIMIT_PER_USER; i++)
                assert.equal(
                    (await join("bad", { ip: freshIp() })).status,
                    422,
                );
            assert.equal(
                (await join("fine@example.test", { ip: freshIp() })).status,
                429,
            );

            // Twenty a minute from one IP address, across accounts.
            await resetLimits();
            const accounts = [bob, ...others, alice];
            let sent = 0;
            for (const account of accounts)
                for (
                    let i = 0;
                    i < newsletter.SUBSCRIBE_LIMIT_PER_USER;
                    i++, sent++
                )
                    assert.equal(
                        (
                            await join(`ip${sent}@example.test`, {
                                cookie: account.cookie,
                                ip,
                            })
                        ).status,
                        sent < newsletter.SUBSCRIBE_LIMIT_PER_IP ? 200 : 429,
                        `request ${sent + 1}`,
                    );
            assert.ok(sent > newsletter.SUBSCRIBE_LIMIT_PER_IP);
            // Another address is unaffected (once the accounts' own limits
            // have run out too).
            await pool.query(
                "DELETE FROM market_rate WHERE key LIKE 'newsletter:user:%'",
            );
            assert.equal(
                (await join("other-ip@example.test", { cookie: alice.cookie }))
                    .status,
                200,
            );

            // Unsubscribe requests from one IP address.
            await resetLimits();
            const unsub = () =>
                unsubscribeRoute.POST(
                    new Request(`${origin}/api/newsletter/unsubscribe`, {
                        method: "POST",
                        headers: {
                            "content-type": "application/x-www-form-urlencoded",
                            "x-forwarded-for": "192.0.2.99",
                        },
                        body: `token=${randomBytes(32).toString("base64url")}`,
                    }),
                );
            for (let i = 0; i < newsletter.UNSUBSCRIBE_LIMIT_PER_IP; i++)
                assert.equal((await unsub()).status, 404);
            assert.equal((await unsub()).status, 429);
            await resetLimits();
        },
    );

    await t.test("only administrators can see the list", async () => {
        await resetLimits();
        await pool.query("DELETE FROM newsletter_subscriber");
        await newsletter.subscribe("one@example.test", bob.id, freshIp());
        await newsletter.subscribe("two@example.test", bob.id, freshIp());
        await newsletter.subscribe("gone@example.test", bob.id, freshIp());
        const gone = (await rows()).find(
            (r) => r.email === "gone@example.test",
        );
        await newsletter.unsubscribe(gone.token);

        const list = await newsletter.listSubscribers(
            new Headers({ cookie: alice.cookie }),
        );
        assert.deepEqual(
            list.map((s) => s.email),
            ["one@example.test", "two@example.test"],
        );
        for (const s of list) {
            const token = (await rows()).find((r) => r.email === s.email).token;
            assert.equal(s.unsubscribeUrl, newsletter.unsubscribeUrl(token));
            assert.ok(s.createdAt instanceof Date);
        }
        for (const cookie of [bob.cookie, cy.cookie, ""])
            await assert.rejects(
                newsletter.listSubscribers(new Headers({ cookie })),
                (e: unknown) => e instanceof MarketError && e.status === 403,
            );

        // Nothing through the generic model API: no policy lets anyone in.
        const asAlice = dbWithAuth.$setAuth({ id: alice.id, role: "Admin" });
        assert.deepEqual(await asAlice.newsletterSubscriber.findMany(), []);
        await assert.rejects(
            asAlice.newsletterSubscriber.create({
                data: {
                    email: "sneaky@example.test",
                    unsubscribeToken: randomBytes(32).toString("base64url"),
                },
            }),
        );
        await asAlice.newsletterSubscriber.updateMany({
            data: { unsubscribedAt: new Date() },
        });
        assert.equal(
            (await rows()).filter((r) => r.unsubscribedAt === null).length,
            2,
        );
        await resetLimits();
    });

    await t.test("the welcome email's content", () => {
        const origin = "https://mall.example";
        const token = randomBytes(32).toString("base64url");
        const link = newsletter.unsubscribeUrl(token, origin);
        const mail = welcome.welcomeEmail({
            origin,
            unsubscribeUrl: link,
            contact: {
                discordUrl: 'https://discord.gg/x?a=1&b="<i>',
                contactEmail: "a<b>@x.co",
            },
        });
        assert.equal(mail.subject, "Welcome to the ThriftWalk list");
        assert.deepEqual(mail.headers, {
            "List-Unsubscribe": `<${link}>`,
            "List-Unsubscribe-Post": "List-Unsubscribe=One-Click",
        });
        // Everything put into the HTML is escaped.
        assert.ok(!mail.html.includes("<i>"));
        assert.ok(!mail.html.includes("a<b>"));
        assert.ok(mail.html.includes("b=&quot;&lt;i&gt;"));
        assert.ok(mail.html.includes("mailto:a&lt;b&gt;@x.co"));
        // Every link is absolute: the three pages, the contacts, the
        // unsubscribe link and the site.
        const hrefs = [...mail.html.matchAll(/href="([^"]*)"/g)].map(
            (m) => m[1],
        );
        for (const href of hrefs)
            assert.match(href, /^(https:\/\/|mailto:)/, href);
        for (const page of ["/play", "/my-store", "/my-store/upload"]) {
            assert.ok(hrefs.includes(`${origin}${page}`), page);
            assert.ok(mail.text.includes(`${origin}${page}`), page);
        }
        assert.ok(hrefs.includes(link));
        // No pictures, scripts or anything else fetched from a server.
        assert.doesNotMatch(mail.html, /<img|<script|src=|url\(|@import/i);
        assert.match(mail.html, /width="600"/);
        // The plain text has the same essentials.
        assert.ok(mail.text.includes(`Unsubscribe: ${link}`));
        assert.ok(mail.text.includes("Discord: https://discord.gg/x"));
        assert.ok(mail.text.includes("Email: a<b>@x.co"));
        assert.doesNotMatch(mail.text, /<(p|a|td|h\d|table)\b/);

        // With no contact details set, the Questions part is left out.
        const bare = welcome.welcomeEmail({
            origin,
            unsubscribeUrl: link,
            contact: { discordUrl: null, contactEmail: null },
        });
        assert.ok(!bare.html.includes("Questions"));
        assert.ok(!bare.text.includes("QUESTIONS"));
        assert.ok(!bare.html.includes("mailto:"));
        // A test copy says so.
        const copy = welcome.welcomeEmail({
            origin,
            unsubscribeUrl: link,
            contact: { discordUrl: null, contactEmail: null },
            test: true,
        });
        assert.equal(copy.subject, "[Test] Welcome to the ThriftWalk list");
        assert.match(copy.html, /Test copy/);
        assert.match(copy.text, /TEST COPY/);
    });

    await t.test("the welcome email goes out once per address", async (t) => {
        await resetLimits();
        await pool.query("DELETE FROM newsletter_subscriber");
        const outbox = await mkdtemp(path.join(tmpdir(), "tw-outbox-"));
        t.after(async () => {
            delete process.env.EMAIL_OUTBOX_DIR;
            delete process.env.SMTP_HOST;
            delete process.env.SMTP_PORT;
            await rm(outbox, { recursive: true, force: true });
        });
        process.env.EMAIL_OUTBOX_DIR = outbox;
        const sentTo = async (email: string) => {
            await afterResponsesSettled();
            const found = [];
            for (const name of await readdir(outbox)) {
                const mail = parseEml(
                    await readFile(path.join(outbox, name), "utf8"),
                );
                if (mail.headers.to === email) found.push(mail);
            }
            return found;
        };
        const welcomedAt = async (email: string) =>
            (
                await pool.query(
                    `SELECT "welcomeSentAt" FROM newsletter_subscriber WHERE email = $1`,
                    [email],
                )
            ).rows[0]?.welcomeSentAt;

        // A new address gets the welcome, with the unsubscribe headers.
        const first = await join("welcome@example.test");
        assert.equal(first.status, 200);
        const answer = await first.json();
        const [mail, ...extra] = await sentTo("welcome@example.test");
        assert.ok(mail);
        assert.deepEqual(extra, []);
        assert.equal(mail.headers.subject, "Welcome to the ThriftWalk list");
        const { token } = (await rows()).find(
            (r) => r.email === "welcome@example.test",
        );
        const link = newsletter.unsubscribeUrl(token);
        assert.equal(mail.headers["list-unsubscribe"], `<${link}>`);
        assert.equal(
            mail.headers["list-unsubscribe-post"],
            "List-Unsubscribe=One-Click",
        );
        assert.match(mail.headers["content-type"], /^multipart\/alternative/);
        assert.ok(mail.text.includes(`Unsubscribe: ${link}`));
        assert.ok(mail.html.includes(`href="${link}"`));
        for (const page of ["/play", "/my-store", "/my-store/upload"])
            assert.ok(
                mail.html.includes(`href="${newsletter.siteOrigin()}${page}"`),
            );
        const when = await welcomedAt("welcome@example.test");
        assert.ok(when instanceof Date);

        // Again, by someone else: the same answer and no second email.
        const again = await join("Welcome@Example.test", {
            cookie: others[0].cookie,
        });
        assert.deepEqual(await again.json(), answer);
        assert.equal((await sentTo("welcome@example.test")).length, 1);

        // Unsubscribed and back: still no second email.
        assert.equal(await newsletter.unsubscribe(token), true);
        await join("welcome@example.test");
        assert.equal((await sentTo("welcome@example.test")).length, 1);
        assert.deepEqual(await welcomedAt("welcome@example.test"), when);

        // The email's one-click header works on its own.
        const oneClick = await unsubscribeRoute.POST(
            new Request(link, {
                method: "POST",
                headers: {
                    "content-type": "application/x-www-form-urlencoded",
                },
                body: "List-Unsubscribe=One-Click",
            }),
        );
        assert.equal(oneClick.status, 200);
        assert.notEqual(
            (await rows()).find((r) => r.email === "welcome@example.test")
                .unsubscribedAt,
            null,
        );

        // Many signups at once: one email.
        await resetLimits();
        await Promise.all(
            Array.from({ length: 5 }, (_, i) =>
                newsletter.subscribe(
                    "burst@example.test",
                    others[1].id,
                    `198.51.100.${50 + i}`,
                ),
            ),
        );
        assert.equal((await sentTo("burst@example.test")).length, 1);

        // An address that isn't on the list gets nothing.
        assert.equal(await newsletter.sendWelcome("nobody@example.test"), null);
        assert.equal((await sentTo("nobody@example.test")).length, 0);

        // SMTP wins over the outbox. A server that refuses the connection:
        // the signup still succeeds, the claim is released, and nothing is
        // written to the outbox.
        await resetLimits();
        const closed = createServer();
        await new Promise<void>((done) => closed.listen(0, "127.0.0.1", done));
        const { port } = closed.address() as { port: number };
        await new Promise((done) => closed.close(done));
        process.env.SMTP_HOST = "127.0.0.1";
        process.env.SMTP_PORT = String(port);
        process.env.EMAIL_FROM = "ThriftWalk <list@example.test>";
        const failed = await join("retry@example.test");
        assert.deepEqual(await failed.json(), answer);
        assert.equal((await sentTo("retry@example.test")).length, 0);
        assert.equal(await welcomedAt("retry@example.test"), null);
        // A later signup, with email working again, sends it.
        delete process.env.SMTP_HOST;
        delete process.env.SMTP_PORT;
        delete process.env.EMAIL_FROM;
        await join("retry@example.test");
        assert.equal((await sentTo("retry@example.test")).length, 1);
        assert.ok((await welcomedAt("retry@example.test")) instanceof Date);

        // The outbox can't be written: released too.
        const blocked = path.join(outbox, "not-a-folder");
        await writeFile(blocked, "");
        process.env.EMAIL_OUTBOX_DIR = blocked;
        await join("blocked@example.test");
        await afterResponsesSettled();
        assert.equal(await welcomedAt("blocked@example.test"), null);
        process.env.EMAIL_OUTBOX_DIR = outbox;

        // With no email set up at all, signing up still works and the
        // address stays unclaimed for later.
        delete process.env.EMAIL_OUTBOX_DIR;
        const none = await join("later@example.test");
        assert.deepEqual(await none.json(), answer);
        await afterResponsesSettled();
        assert.ok((await rows()).some((r) => r.email === "later@example.test"));
        assert.equal(await welcomedAt("later@example.test"), null);
        assert.deepEqual(await newsletter.sendWelcome("later@example.test"), {
            ok: false,
            reason: "not-configured",
        });
        process.env.EMAIL_OUTBOX_DIR = outbox;

        // The admin list says who was welcomed.
        const list = await newsletter.listSubscribers(
            new Headers({ cookie: alice.cookie }),
        );
        const byEmail = new Map(list.map((s) => [s.email, s]));
        assert.ok(byEmail.get("retry@example.test")?.welcomeSentAt);
        assert.equal(byEmail.get("later@example.test")?.welcomeSentAt, null);
        await resetLimits();
    });

    await t.test(
        "an administrator can send a test to themselves",
        async (t) => {
            await resetLimits();
            await pool.query("DELETE FROM newsletter_subscriber");
            const outbox = await mkdtemp(path.join(tmpdir(), "tw-outbox-"));
            t.after(async () => {
                delete process.env.EMAIL_OUTBOX_DIR;
                await rm(outbox, { recursive: true, force: true });
            });
            const asAlice = new Headers({ cookie: alice.cookie });
            // Not configured: says so.
            await assert.rejects(
                newsletter.sendTestWelcome(asAlice),
                (e: unknown) => e instanceof MarketError && e.status === 503,
            );
            await resetLimits();
            process.env.EMAIL_OUTBOX_DIR = outbox;
            assert.match(
                await newsletter.sendTestWelcome(asAlice),
                /alice@example\.test/,
            );
            const files = await readdir(outbox);
            assert.equal(files.length, 1);
            const mail = parseEml(
                await readFile(path.join(outbox, files[0]), "utf8"),
            );
            assert.equal(mail.headers.to, "alice@example.test");
            assert.equal(
                mail.headers.subject,
                "[Test] Welcome to the ThriftWalk list",
            );
            assert.match(mail.headers["list-unsubscribe"], /^<http/);
            // The list is untouched.
            assert.deepEqual(await rows(), []);
            // Two a minute.
            await newsletter.sendTestWelcome(asAlice);
            await assert.rejects(
                newsletter.sendTestWelcome(asAlice),
                (e: unknown) => e instanceof MarketError && e.status === 429,
            );
            // Administrators only.
            for (const cookie of [bob.cookie, cy.cookie, ""])
                await assert.rejects(
                    newsletter.sendTestWelcome(new Headers({ cookie })),
                    (e: unknown) =>
                        e instanceof MarketError && e.status === 403,
                );
            assert.equal((await readdir(outbox)).length, 2);
            await resetLimits();
        },
    );

    await t.test("password reset emails use the site's email", async (t) => {
        const outbox = await mkdtemp(path.join(tmpdir(), "tw-outbox-"));
        t.after(async () => {
            delete process.env.EMAIL_OUTBOX_DIR;
            await rm(outbox, { recursive: true, force: true });
        });
        process.env.EMAIL_OUTBOX_DIR = outbox;
        const r = await auth.api.requestPasswordReset({
            body: { email: "dee@example.test", redirectTo: "/reset-password" },
            asResponse: true,
        });
        assert.equal(r.status, 200, await r.clone().text());
        await afterResponsesSettled();
        const files = await readdir(outbox);
        assert.equal(files.length, 1);
        const mail = parseEml(
            await readFile(path.join(outbox, files[0]), "utf8"),
        );
        assert.equal(mail.headers.to, "dee@example.test");
        assert.equal(mail.headers.subject, "Reset your ThriftWalk password");
        const link = mail.text.match(/^(\S*\/reset-password\/\S+)$/m)?.[1];
        assert.ok(link, mail.text);
        assert.ok(
            mail.html.includes(`href="${link.replaceAll("&", "&amp;")}"`),
        );
    });

    await t.test("email stays within the day's allowance", async (t) => {
        await resetLimits();
        await pool.query("DELETE FROM newsletter_subscriber");
        const outbox = await mkdtemp(path.join(tmpdir(), "tw-outbox-"));
        t.after(async () => {
            delete process.env.EMAIL_OUTBOX_DIR;
            delete process.env.EMAIL_DAILY_LIMIT;
            await rm(outbox, { recursive: true, force: true });
            await resetLimits();
        });
        process.env.EMAIL_OUTBOX_DIR = outbox;
        // 10 a day: at most 5 for the mailing list and 1 for password resets
        // of accounts not yet approved.
        process.env.EMAIL_DAILY_LIMIT = "10";
        const sent = async () => (await readdir(outbox)).length;
        // The answer is the same whether or not an email went out; what
        // reached the outbox tells.
        const reset = async (email: string) => {
            const r = await auth.api.requestPasswordReset({
                body: { email, redirectTo: "/reset-password" },
                asResponse: true,
            });
            assert.equal(r.status, 200);
            await afterResponsesSettled();
        };
        const [, eve, fay] = others;

        // One account gets 3 reset emails an hour; more are quietly dropped.
        for (let i = 0; i < 5; i++) await reset("dee@example.test");
        assert.equal(await sent(), 3);

        // Accounts not yet approved share a small part of the day.
        await reset("cy@example.test");
        assert.equal(await sent(), 4);
        await reset("cy@example.test");
        assert.equal(await sent(), 4);

        // Welcome emails: the mailing list's half. The sixth waits, unclaimed,
        // for a later signup.
        for (const [i, who] of [eve, eve, eve, fay, fay, fay].entries())
            await newsletter.subscribe(`w${i}@example.test`, who.id, freshIp());
        await afterResponsesSettled();
        assert.equal(await sent(), 9);
        const waiting = (
            await pool.query(
                `SELECT count(*)::int AS n FROM newsletter_subscriber
                 WHERE "welcomeSentAt" IS NULL`,
            )
        ).rows[0].n;
        assert.equal(waiting, 1);
        await assert.rejects(
            newsletter.sendTestWelcome(new Headers({ cookie: alice.cookie })),
            (e: unknown) =>
                e instanceof MarketError &&
                e.status === 429 &&
                e.code === "EMAIL_LIMIT",
        );

        // What is left goes to approved members' password resets, until the
        // day's allowance is used up.
        await reset("eve@example.test");
        assert.equal(await sent(), 10);
        await reset("fay@example.test");
        assert.equal(await sent(), 10);

        // A member may sign up 20 addresses a day, however slowly.
        delete process.env.EMAIL_OUTBOX_DIR;
        await resetLimits();
        for (let i = 0; i < 20; i++) {
            await pool.query(
                "DELETE FROM market_rate WHERE key = $1 OR key LIKE 'newsletter:ip:%'",
                [`newsletter:user:${eve.id}`],
            );
            await newsletter.subscribe(`d${i}@example.test`, eve.id, freshIp());
        }
        await pool.query("DELETE FROM market_rate WHERE key = $1", [
            `newsletter:user:${eve.id}`,
        ]);
        await assert.rejects(
            newsletter.subscribe("d20@example.test", eve.id, freshIp()),
            (e: unknown) => e instanceof MarketError && e.status === 429,
        );
    });

    await t.test(
        "reset emails are limited per network, and failed sends cost nothing",
        async (t) => {
            await resetLimits();
            const outbox = await mkdtemp(path.join(tmpdir(), "tw-outbox-"));
            t.after(async () => {
                delete process.env.EMAIL_OUTBOX_DIR;
                await rm(outbox, { recursive: true, force: true });
                await resetLimits();
            });
            const { resetsPerNetworkPerDay } = await import(
                "@/lib/email-quota"
            );
            const sendReset = auth.options.emailAndPassword?.sendResetPassword;
            assert.ok(sendReset);
            // What better-auth passes for /api/auth/request-password-reset.
            const reset = async (email: string, ip: string) =>
                sendReset(
                    {
                        user: await db.user.findUniqueOrThrow({
                            where: { email },
                        }),
                        url: `${origin}/reset-password/x`,
                        token: "x",
                    },
                    new Request(`${origin}/api/auth/request-password-reset`, {
                        method: "POST",
                        headers: { "x-forwarded-for": ip },
                    }),
                );
            const sent = async () =>
                (await readdir(outbox)).filter((n) => n.endsWith(".eml"))
                    .length;
            const count = async (key: string) =>
                (
                    await pool.query(
                        "SELECT coalesce(sum(count), 0)::int AS n FROM market_rate WHERE key = $1",
                        [key],
                    )
                ).rows[0].n;

            // One network asking for resets for several approved members'
            // addresses gets only its own few a day, not the members' share.
            process.env.EMAIL_OUTBOX_DIR = outbox;
            const members = [
                "bob@example.test",
                "dee@example.test",
                "eve@example.test",
                "fay@example.test",
            ];
            for (let round = 0; round < 3; round++)
                for (const email of members)
                    await reset(email, "2001:db8:77::1");
            assert.equal(await sent(), resetsPerNetworkPerDay());
            assert.ok(resetsPerNetworkPerDay() < members.length * 3);
            // Other addresses in the same IPv6 /64 are the same network.
            await reset("alice@example.test", "2001:db8:77::2");
            assert.equal(await sent(), resetsPerNetworkPerDay());
            // Another network is not held up.
            await reset("alice@example.test", "198.51.100.40");
            assert.equal(await sent(), resetsPerNetworkPerDay() + 1);

            // While email can't be sent, asking again and again uses up
            // neither the account's hourly resets nor the day's email.
            await resetLimits();
            await writeFile(path.join(outbox, "blocker"), "");
            process.env.EMAIL_OUTBOX_DIR = path.join(outbox, "blocker", "box");
            const dee = await db.user.findUniqueOrThrow({
                where: { email: "dee@example.test" },
            });
            for (let i = 0; i < 5; i++)
                await assert.rejects(
                    reset("dee@example.test", "198.51.100.41"),
                );
            assert.equal(await count(`email:reset:${dee.id}`), 0);
            assert.equal(await count("email:day"), 0);
            assert.equal(await count("email:reset-net:198.51.100.41"), 0);
            // Nor does a welcome email that fails.
            await pool.query("DELETE FROM newsletter_subscriber");
            await newsletter.subscribe(
                "late@example.test",
                others[1].id,
                freshIp(),
            );
            await afterResponsesSettled();
            assert.equal(await count("email:day:list"), 0);
            assert.equal(await count("email:day"), 0);
            // Once email works again the member's reset goes out.
            process.env.EMAIL_OUTBOX_DIR = outbox;
            const before = await sent();
            await reset("dee@example.test", "198.51.100.41");
            assert.equal(await sent(), before + 1);
            assert.equal(await count(`email:reset:${dee.id}`), 1);
            await pool.query("DELETE FROM newsletter_subscriber");
        },
    );

    await t.test("the database refuses malformed rows", async () => {
        for (const [email, token] of [
            ["Upper@example.test", randomBytes(32).toString("base64url")],
            [" pad@example.test", randomBytes(32).toString("base64url")],
            ["ok@example.test", "too-short"],
            ["ok@example.test", `${"a".repeat(42)}\\`],
        ])
            await assert.rejects(
                pool.query(
                    `INSERT INTO newsletter_subscriber (id, email, "unsubscribeToken") VALUES ($1, $2, $3)`,
                    [randomUUID(), email, token],
                ),
                /check constraint/,
            );
    });

    await t.test(
        "addresses and opt-outs outlive the account that added them",
        async () => {
            await resetLimits();
            const fay = others.at(-1);
            assert.ok(fay);
            await newsletter.subscribe("fay@example.test", fay.id, freshIp());
            await newsletter.subscribe("gone@example.test", fay.id, freshIp());
            await newsletter.subscribe("stays@example.test", fay.id, freshIp());
            const find = async (email: string) => {
                const row = (await rows()).find((r) => r.email === email);
                assert.ok(row, email);
                return row;
            };
            assert.equal(
                await newsletter.unsubscribe(
                    (await find("gone@example.test")).token,
                ),
                true,
            );

            await db.user.delete({ where: { id: fay.id } });

            // The deleted member's own address is kept but stops getting mail.
            const own = await find("fay@example.test");
            assert.equal(own.userId, null);
            assert.ok(own.unsubscribedAt);
            // An address that had left stays off the list, even when someone else
            // types it in again.
            const gone = await find("gone@example.test");
            assert.equal(gone.userId, null);
            assert.ok(gone.unsubscribedAt);
            await newsletter.subscribe("gone@example.test", bob.id, freshIp());
            assert.ok((await find("gone@example.test")).unsubscribedAt);
            // An address someone else added and never left stays on the list.
            const stays = await find("stays@example.test");
            assert.equal(stays.userId, null);
            assert.equal(stays.unsubscribedAt, null);
        },
    );
});

type ParsedEmail = {
    headers: Record<string, string>;
    text: string;
    html: string;
};

/** Just enough of a MIME reader for what nodemailer writes. */
function parseEml(raw: string): ParsedEmail {
    const split = (part: string) => {
        const at = part.indexOf("\n\n");
        const head = part.slice(0, at).replace(/\n[ \t]+/g, " ");
        const headers: Record<string, string> = {};
        for (const line of head.split("\n")) {
            const colon = line.indexOf(":");
            headers[line.slice(0, colon).trim().toLowerCase()] = line
                .slice(colon + 1)
                .trim();
        }
        return { headers, body: part.slice(at + 2) };
    };
    const decode = (headers: Record<string, string>, body: string) => {
        const encoding = headers["content-transfer-encoding"]?.toLowerCase();
        if (encoding === "base64")
            return Buffer.from(body.replace(/\s+/g, ""), "base64").toString(
                "utf8",
            );
        if (encoding === "quoted-printable") {
            const bytes = body
                .replace(/=\n/g, "")
                .replace(/=([0-9A-F]{2})/g, (_, hex) =>
                    String.fromCharCode(Number.parseInt(hex, 16)),
                );
            return Buffer.from(bytes, "latin1").toString("utf8");
        }
        return body;
    };
    const { headers, body } = split(raw.replace(/\r\n/g, "\n"));
    const boundary = headers["content-type"]?.match(
        /boundary="?([^";]+)"?/,
    )?.[1];
    const parts = boundary
        ? body
              .split(`--${boundary}`)
              .slice(1, -1)
              .map((p) => split(p.replace(/^\n/, "")))
        : [{ headers, body }];
    const find = (type: string) => {
        const part = parts.find((p) =>
            p.headers["content-type"]?.startsWith(type),
        );
        return part ? decode(part.headers, part.body).trimEnd() : "";
    };
    return { headers, text: find("text/plain"), html: find("text/html") };
}
