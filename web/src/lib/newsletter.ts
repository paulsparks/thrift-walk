import { after } from "next/server";

import { currentSession } from "./approval";
import { auth } from "./auth";
import { db } from "./db";
import { emailRoute, type SendResult, sendEmail } from "./email";
import { takeEmailSlot } from "./email-quota";
import { hits, rate } from "./market/procedures";
import { fail } from "./market/validation";
import { rejoinEmail, welcomeEmail } from "./newsletter-welcome";
import { readSiteConfig, type SiteConfig } from "./site-config";
import {
    createHash,
    createHmac,
    randomBytes,
    randomUUID,
    timingSafeEqual,
} from "node:crypto";

// The mailing list behind the footer's "Join the market" form. Signed-in,
// approved members add an address. The site sends each address one welcome
// email when it first joins (sendWelcome below, through lib/email.ts), and an
// address that unsubscribed a link to confirm it wants back (sendRejoin); the
// team emails later updates to the list by hand. Every email carries the
// address's unsubscribe link. Rows live in NewsletterSubscriber, which has no
// client access policies: everything goes through this file on the internal
// client.

/** What a successful signup says, whether or not the address was new. */
export const SUBSCRIBED_MESSAGE =
    "Thanks, that address is on the list. Every email has a link to unsubscribe.";

/**
 * What it says for the member's own account address, whatever the address's
 * state: accounts don't prove they own their address, so even this answer
 * must not tell whether it had unsubscribed. The second is for a site that
 * can't send email.
 */
export const OWN_ADDRESS_MESSAGE =
    "Thanks, that address is on the list. If you had unsubscribed it, check your email first: a link there puts it back.";
export const OWN_ADDRESS_NO_EMAIL_MESSAGE =
    "Thanks, that address is on the list. If you had unsubscribed it, it stays off for now: we can’t send the email to confirm it.";

/** How long the link that confirms rejoining works. */
export const REJOIN_LINK_SECONDS = 86_400;
/** Rejoin emails one address can get each week, whoever asks. */
export const REJOIN_EMAILS_PER_WEEK = 3;

/** Signups allowed per account, and per IP address, each minute. */
export const SUBSCRIBE_LIMIT_PER_USER = 5;
/** Signups allowed per account each day: each may send a welcome email. */
export const SUBSCRIBE_LIMIT_PER_USER_PER_DAY = 20;
export const SUBSCRIBE_LIMIT_PER_IP = 20;
/** Unsubscribe requests allowed per IP address each minute. */
export const UNSUBSCRIBE_LIMIT_PER_IP = 30;
/** Test welcome emails an administrator may send themselves each minute. */
export const TEST_WELCOME_LIMIT_PER_ADMIN = 2;

export const MAX_EMAIL_LENGTH = 254;

// Deliberately plainer than RFC 5321: letters, digits and . _ % + - before the
// @ (starting and ending with a letter or digit), and a domain of dot-separated
// labels ending in a letters-only top-level domain. It turns away typos and
// keeps every stored address safe to paste into a CSV or a mail client's To
// line. Run on the trimmed, lower-cased address.
const EMAIL =
    /^[a-z0-9](?:[a-z0-9._%+-]{0,62}[a-z0-9])?@(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;

/** Trims and lower-cases an address, or fails with a 422 if it isn't one. */
export function normalizeEmail(value: unknown): string {
    if (typeof value !== "string")
        fail(422, "INVALID_EMAIL", "Enter an email address.");
    const email = value.trim().toLowerCase();
    if (!email) fail(422, "INVALID_EMAIL", "Enter an email address.");
    if (email.length > MAX_EMAIL_LENGTH)
        fail(422, "INVALID_EMAIL", "That email address is too long.");
    if (!EMAIL.test(email) || email.includes(".."))
        fail(
            422,
            "INVALID_EMAIL",
            "That doesn’t look like an email address. Check it and try again.",
        );
    return email;
}

/** 32 random bytes, base64url: 43 characters. */
function newToken() {
    return randomBytes(32).toString("base64url");
}

const TOKEN = /^[A-Za-z0-9_-]{43}$/;

/** Whether `value` has the shape of an unsubscribe token. */
export function isUnsubscribeToken(value: unknown): value is string {
    return typeof value === "string" && TOKEN.test(value);
}

/** The client's IP address for rate limiting (lib/client-ip.ts). */
export { clientIp } from "./client-ip";

/**
 * Puts an address on the list for a signed-in member. Idempotent: signing up
 * an address that is already there leaves one row with its original
 * unsubscribe link. It never puts an address that unsubscribed back: when that
 * is the member's own account address (`ownEmail`), the address is emailed a
 * link to confirm (sendRejoin), since anyone can register an account with
 * someone else's address. The answer doesn't depend on the address's state, so
 * it never tells anyone whether it was already on the list or had left it.
 *
 * The emails go out after the response (sendWelcome), so neither a
 * slow mail server nor whether this address was new changes how long the
 * answer takes, and a signup succeeds when email isn't set up at all.
 */
export async function subscribe(
    email: unknown,
    userId: string,
    ip: string,
    ownEmail?: string,
): Promise<string> {
    await rate(db, `newsletter:user:${userId}`, SUBSCRIBE_LIMIT_PER_USER);
    await rate(
        db,
        `newsletter:user-day:${userId}`,
        SUBSCRIBE_LIMIT_PER_USER_PER_DAY,
        86_400_000,
    );
    await rate(db, `newsletter:ip:${ip}`, SUBSCRIBE_LIMIT_PER_IP);
    const address = normalizeEmail(email);
    const own = ownEmail?.trim().toLowerCase() === address;
    await db.$qb
        .insertInto("NewsletterSubscriber")
        .values({
            id: randomUUID(),
            email: address,
            unsubscribeToken: newToken(),
            userId,
        })
        .onConflict((oc) => oc.column("email").doNothing())
        .execute();
    const contact = readSiteConfig();
    afterResponse(async () => {
        await sendWelcome(address, contact);
        if (own) await sendRejoin(address);
    });
    if (!own) return SUBSCRIBED_MESSAGE;
    return emailRoute() ? OWN_ADDRESS_MESSAGE : OWN_ADDRESS_NO_EMAIL_MESSAGE;
}

const NO_CONTACT: SiteConfig = { discordUrl: null, contactEmail: null };

const pending = new Set<Promise<unknown>>();

/**
 * Runs `task` once the response has been sent (Next's `after`). Outside a
 * request, where `after` can't be used, it starts the task right away
 * without waiting for it; welcomeEmailsSettled() waits for those.
 */
function afterResponse(task: () => Promise<unknown>) {
    const run = () => task().catch((e) => console.error("newsletter email", e));
    try {
        after(run);
        return;
    } catch {
        // Not inside a request.
    }
    const promise = run().finally(() => pending.delete(promise));
    pending.add(promise);
}

/** Waits for emails started outside a request (for tests). */
export async function welcomeEmailsSettled() {
    while (pending.size) await Promise.all([...pending]);
}

/**
 * Sends the welcome email to an address on the list, at most once ever.
 *
 * The send is claimed first: "welcomeSentAt" is set only while it is NULL,
 * in one statement, so of two signups at the same moment only one sends, and
 * an address that was welcomed, unsubscribed and signed up again is not
 * welcomed twice. That also caps what one member can do with someone else's
 * address: it gets one email, ever. If sending fails the claim is cleared, so
 * a later signup of the same address tries again.
 *
 * Returns what happened: null when there was nothing to send (already
 * welcomed, being welcomed, or not on the list).
 */
export async function sendWelcome(
    email: string,
    contact: SiteConfig = NO_CONTACT,
): Promise<SendResult | null> {
    // With nowhere to send it, leave the address unclaimed for later.
    if (!emailRoute()) return { ok: false, reason: "not-configured" };
    const [claim] = await db.$queryRaw<{ id: string; token: string }[]>`
        UPDATE newsletter_subscriber
        SET "welcomeSentAt" = CURRENT_TIMESTAMP
        WHERE email = ${email}
            AND "welcomeSentAt" IS NULL
            AND "unsubscribedAt" IS NULL
        RETURNING id, "unsubscribeToken" AS token`;
    if (!claim) return null;
    let result: SendResult = {
        ok: false,
        reason: "failed",
        error: "not sent",
    };
    try {
        // Within the mailing list's share of the day's email
        // (lib/email-quota.ts); if it is used up, a later signup tries again.
        const slot = await takeEmailSlot("list");
        if (!slot) {
            result = {
                ok: false,
                reason: "failed",
                error: "daily email limit reached",
            };
            return result;
        }
        try {
            result = await sendEmail({
                to: email,
                ...welcomeEmail({
                    origin: siteOrigin(),
                    unsubscribeUrl: unsubscribeUrl(claim.token),
                    contact,
                }),
            });
        } finally {
            // An email that wasn't sent doesn't use up the day's allowance.
            if (!result.ok) await slot.giveBack();
        }
        return result;
    } finally {
        // Only this call set it, so only this call clears it.
        if (!result.ok)
            await db.$executeRaw`
                UPDATE newsletter_subscriber
                SET "welcomeSentAt" = NULL
                WHERE id = ${claim.id}`;
    }
}

type OptOut = { id: string; email: string; unsubscribedAt: Date };

/**
 * Signs a rejoin link. The signature covers the address and the moment it
 * unsubscribed, so the link stops working once it is used or the address
 * unsubscribes again. The first line keeps it apart from anything else signed
 * with the same secret.
 */
async function signRejoin(row: OptOut, expires: string) {
    const { secret } = await auth.$context;
    return createHmac("sha256", secret)
        .update(
            `newsletter-rejoin\n${row.id}\n${row.email}\n${row.unsubscribedAt.toISOString()}\n${expires}`,
        )
        .digest();
}

// Row id, expiry in Unix seconds, signature.
const REJOIN_TOKEN = /^([A-Za-z0-9-]{1,64})\.(\d{1,12})\.([a-f0-9]{64})$/;

/** Whether `value` has the shape of a rejoin token. */
export function isRejoinToken(value: unknown): value is string {
    return typeof value === "string" && REJOIN_TOKEN.test(value);
}

/**
 * Emails an address that unsubscribed a link to confirm it wants back on the
 * list. Changes nothing on the list itself. Sends nothing to an address that
 * didn't unsubscribe, past REJOIN_EMAILS_PER_WEEK, or past the mailing list's
 * share of the day's email.
 */
async function sendRejoin(email: string) {
    if (!emailRoute()) return;
    const row = await db.newsletterSubscriber.findUnique({
        where: { email },
        select: { id: true, email: true, unsubscribedAt: true },
    });
    if (!row?.unsubscribedAt) return;
    const { id, unsubscribedAt } = row;
    const key = `newsletter:rejoin:${id}`;
    if ((await hits(db, key, 7 * 86_400_000)) > REJOIN_EMAILS_PER_WEEK) return;
    let sent = false;
    try {
        const slot = await takeEmailSlot("list");
        if (!slot) return;
        try {
            const expires = String(
                Math.floor(Date.now() / 1000) + REJOIN_LINK_SECONDS,
            );
            const signature = await signRejoin(
                { id, email, unsubscribedAt },
                expires,
            );
            const url = new URL("/api/newsletter/unsubscribe", siteOrigin());
            url.searchParams.set(
                "rejoin",
                `${id}.${expires}.${signature.toString("hex")}`,
            );
            sent = (await sendEmail({ to: email, ...rejoinEmail(url.href) }))
                .ok;
        } finally {
            if (!sent) await slot.giveBack();
        }
    } finally {
        // An email that wasn't sent doesn't count against the address.
        if (!sent)
            await db.$qb
                .updateTable("MarketRate")
                .set((eb) => ({ count: eb("count", "-", 1) }))
                .where("key", "=", key)
                .where("count", ">", 0)
                .execute();
    }
}

/**
 * Puts the address of a rejoin link back on the list. Returns false when the
 * link is not one of ours, has expired or was used, or the address has
 * unsubscribed again since.
 */
export async function confirmRejoin(token: unknown): Promise<boolean> {
    const parts = typeof token === "string" && REJOIN_TOKEN.exec(token);
    if (!parts) return false;
    const [, id, expires, signature] = parts;
    if (Number(expires) <= Date.now() / 1000) return false;
    const row = await db.newsletterSubscriber.findUnique({
        where: { id },
        select: { email: true, unsubscribedAt: true },
    });
    if (!row?.unsubscribedAt) return false;
    const { email, unsubscribedAt } = row;
    const expected = await signRejoin({ id, email, unsubscribedAt }, expires);
    if (!timingSafeEqual(expected, Buffer.from(signature, "hex"))) return false;
    // Only while that same opt-out stands.
    const { count } = await db.newsletterSubscriber.updateMany({
        where: { id, unsubscribedAt },
        data: { unsubscribedAt: null },
    });
    if (!count) return false;
    // In case it unsubscribed before its welcome email could be sent.
    const contact = readSiteConfig();
    afterResponse(() => sendWelcome(email, contact));
    return true;
}

/**
 * Sends the welcome email, marked as a test, to the signed-in
 * administrator's own address. It doesn't touch the list. The unsubscribe
 * link is the administrator's own when their address is on the list, and
 * otherwise one that matches no address. Returns what to tell them.
 */
export async function sendTestWelcome(headers: Headers): Promise<string> {
    const session = await currentSession(headers);
    if (!session?.user.approved || session.user.role !== "Admin")
        fail(403, "FORBIDDEN", "An approved administrator is required.");
    await rate(
        db,
        `newsletter:test:${session.user.id}`,
        TEST_WELCOME_LIMIT_PER_ADMIN,
    );
    const route = emailRoute();
    if (!route)
        fail(
            503,
            "EMAIL_NOT_CONFIGURED",
            "This server can’t send email yet. Set SMTP_HOST and the other SMTP settings (see deploy/README.md), then restart the web service.",
        );
    const to = session.user.email.trim().toLowerCase();
    const row = await db.newsletterSubscriber.findUnique({
        where: { email: to },
        select: { unsubscribeToken: true, unsubscribedAt: true },
    });
    const token =
        row && !row.unsubscribedAt ? row.unsubscribeToken : newToken();
    const slot = await takeEmailSlot("list");
    if (!slot)
        fail(
            429,
            "EMAIL_LIMIT",
            "The site has sent as much mailing list email as it may today. Try again tomorrow.",
        );
    let result: SendResult = {
        ok: false,
        reason: "failed",
        error: "not sent",
    };
    try {
        result = await sendEmail({
            to,
            ...welcomeEmail({
                origin: siteOrigin(),
                unsubscribeUrl: unsubscribeUrl(token),
                contact: readSiteConfig(),
                test: true,
            }),
        });
    } finally {
        if (!result.ok) await slot.giveBack();
    }
    if (!result.ok)
        fail(
            502,
            "EMAIL_FAILED",
            "The test email couldn’t be sent. The web server’s log says why.",
        );
    return route === "outbox"
        ? `Saved a test email to ${to} in the server’s outbox folder (EMAIL_OUTBOX_DIR), since SMTP isn’t set up.`
        : `Sent a test email to ${to}.`;
}

/**
 * Takes the address with this unsubscribe token off the list. Returns false
 * when no address has the token. Unsubscribing twice is fine: the first time
 * is kept.
 *
 * The row is found by the token's SHA-256 (an index in the migration), so the
 * time a lookup takes depends on a hash the caller can't steer, not on how
 * much of a real token they guessed.
 */
export async function unsubscribe(token: unknown): Promise<boolean> {
    if (!isUnsubscribeToken(token)) return false;
    const hash = createHash("sha256").update(token, "utf8").digest();
    const rows = await db.$queryRaw<{ id: string }[]>`
        UPDATE newsletter_subscriber
        SET "unsubscribedAt" = COALESCE("unsubscribedAt", CURRENT_TIMESTAMP)
        WHERE sha256(decode("unsubscribeToken", 'escape')) = ${hash}
        RETURNING id`;
    return rows.length > 0;
}

/** Rate limit for unsubscribe and rejoin requests from one IP address. */
export function limitUnsubscribe(ip: string) {
    return rate(db, `newsletter:unsubscribe:${ip}`, UNSUBSCRIBE_LIMIT_PER_IP);
}

/** The public origin unsubscribe links are built on. */
export function siteOrigin(fallback?: string) {
    return new URL(
        process.env.BETTER_AUTH_URL || fallback || "http://localhost:3000",
    ).origin;
}

/** The link that takes this token's address off the list. */
export function unsubscribeUrl(token: string, origin = siteOrigin()) {
    const url = new URL("/api/newsletter/unsubscribe", origin);
    url.searchParams.set("token", token);
    return url.href;
}

export type Subscriber = {
    email: string;
    createdAt: Date;
    /** When the welcome email went out, or null if it hasn't. */
    welcomeSentAt: Date | null;
    unsubscribeUrl: string;
};

/**
 * The addresses on the list (not those that unsubscribed), oldest first,
 * with the link that takes each one off it. Approved administrators only.
 */
export async function listSubscribers(headers: Headers): Promise<Subscriber[]> {
    const session = await currentSession(headers);
    if (!session?.user.approved || session.user.role !== "Admin")
        fail(403, "FORBIDDEN", "An approved administrator is required.");
    const rows = await db.newsletterSubscriber.findMany({
        where: { unsubscribedAt: null },
        orderBy: [{ createdAt: "asc" }, { email: "asc" }],
        select: {
            email: true,
            createdAt: true,
            welcomeSentAt: true,
            unsubscribeToken: true,
        },
    });
    const origin = siteOrigin();
    return rows.map((row) => ({
        email: row.email,
        createdAt: row.createdAt,
        welcomeSentAt: row.welcomeSentAt,
        unsubscribeUrl: unsubscribeUrl(row.unsubscribeToken, origin),
    }));
}
