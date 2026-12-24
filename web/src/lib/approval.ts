import { auth } from "./auth";
import { clientIp, guessNetwork } from "./client-ip";
import { db } from "./db";
import { rate } from "./market/procedures";
import { fail } from "./market/validation";
import { randomInt } from "node:crypto";

/**
 * The session these headers belong to, read from the database. Never renews
 * it: proxy.ts does that, and passes the new cookie on.
 */
export function currentSession(headers: Headers) {
    return auth.api.getSession({
        headers,
        query: { disableCookieCache: true },
    });
}

async function requireAdmin(headers: Headers) {
    const session = await currentSession(headers);
    if (!session?.user.approved || session.user.role !== "Admin")
        fail(403, "FORBIDDEN", "An approved administrator is required.");
}

export { guessNetwork };

// New codes are ten of these characters: no 0, O, 1, I or L, which are easy to
// mix up. Codes handed out before that are six digits and still work. The
// database checks the same two forms (approval_code_code_check).
const CODE_CHARACTERS = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
const CODE_LENGTH = 10;
const CODE_FORM = /^(\d{6}|[2-9A-HJKMNP-Z]{10})$/;

/**
 * A typed code as it is stored: upper case, without spaces and dashes.
 * Null when it cannot be a code.
 */
export function normalizeCode(value: unknown) {
    if (typeof value !== "string" || value.length > 100) return null;
    const code = value.replace(/[\s\p{Pd}]/gu, "").toUpperCase();
    return CODE_FORM.test(code) ? code : null;
}

export async function listCodes(headers: Headers) {
    await requireAdmin(headers);
    const rows = await db.approvalCode.findMany({ orderBy: { code: "asc" } });
    return rows.map((row) => row.code);
}

export async function deleteCode(headers: Headers, value: string) {
    await requireAdmin(headers);
    const code = normalizeCode(value);
    if (!code) fail(422, "INVALID_CODE", "Invalid approval code.");
    await db.approvalCode.deleteMany({ where: { code } });
}

export async function issueCode(headers: Headers) {
    await requireAdmin(headers);
    for (let attempt = 0; attempt < 100; attempt++) {
        const code = Array.from(
            { length: CODE_LENGTH },
            () => CODE_CHARACTERS[randomInt(CODE_CHARACTERS.length)],
        ).join("");
        const created = await db.$qb
            .insertInto("ApprovalCode")
            .values({ code })
            .onConflict((oc) => oc.doNothing())
            .returning("code")
            .executeTakeFirst();
        if (created) return created.code;
    }
    return fail(503, "UNAVAILABLE", "Could not generate a code. Try again.");
}

// Old invite codes are only six digits, so wrong guesses are limited, both for
// each account and for each network address (one IPv4 address, or one IPv6 /64,
// which a single home or server usually holds whole). Each gets a few free
// wrong codes; after that every wrong code means a wait that doubles, from
// one minute up to a day. The count is forgotten after a week without a wrong
// code, so a steady attacker gets about one guess a day per account and per
// address. During a wait no code is checked, not even a right one: otherwise
// guesses during the wait would still find codes.
//
// Many unrelated people can share one address (a phone carrier's shared
// IPv4, an office, a venue's Wi-Fi at a sign-up event), so an address gets
// more free wrong codes than an account, and a right code clears both the
// account's count and its address's. The address's count and wait are only for
// six-digit codes. A code of ten characters cannot be guessed, so it works
// whatever others on the same address have typed. (Once no six-digit codes are
// left unused, that form and the address's count can both go.)
//
// The counts live in the rate limit table (MarketRate): `<scope>` holds the
// number of wrong codes until it is forgotten, `<scope>:wait` holds when the
// current wait ends.
export const FREE_WRONG_CODES = 5;
export const FREE_WRONG_CODES_PER_NETWORK = 20;
const FIRST_WAIT_MS = 60_000;
const LONGEST_WAIT_MS = 24 * 3_600_000;
const FORGET_AFTER_MS = 7 * 24 * 3_600_000;

/**
 * The wait after the `wrong`th wrong code in a row (0 for the `free` ones:
 * FREE_WRONG_CODES for an account, FREE_WRONG_CODES_PER_NETWORK for an
 * address).
 */
export function waitAfterWrongCode(wrong: number, free = FREE_WRONG_CODES) {
    if (wrong <= free) return 0;
    return Math.min(
        FIRST_WAIT_MS * 2 ** Math.min(wrong - free - 1, 30),
        LONGEST_WAIT_MS,
    );
}

function minutes(ms: number) {
    const total = Math.max(1, Math.ceil(ms / 60_000));
    if (total < 60) return total === 1 ? "1 minute" : `${total} minutes`;
    const hours = Math.ceil(total / 60);
    return hours === 1 ? "1 hour" : `${hours} hours`;
}

type Attempt = { approved: true } | { wrong: true } | { waitMs: number };

export async function redeemCode(headers: Headers, value: unknown) {
    const session = await currentSession(headers);
    if (!session) fail(401, "UNAUTHORIZED", "Sign in to enter a code.");
    if (session.user.approved) return;
    // A flood guard only: wrong codes are limited below.
    await rate(db, `approval:${session.user.id}`, 20);
    const code = normalizeCode(value);
    if (!code)
        fail(
            422,
            "INVALID_CODE",
            "Enter a code of 10 letters and digits. Older codes are six digits.",
        );
    const accountKey = `invite-guess:user:${session.user.id}`;
    const networkKey = `invite-guess:ip:${guessNetwork(clientIp(headers))}`;
    const scopes = (
        /^\d{6}$/.test(code) ? [accountKey, networkKey] : [accountKey]
    ).sort();
    const attempt = await db.$transaction(async (tx): Promise<Attempt> => {
        // Lock this account before consuming a code. Parallel submissions for
        // the same account can only spend one, even with two valid codes.
        const user = await tx.$qb
            .selectFrom("User")
            .select("approved")
            .where("id", "=", session.user.id)
            .forUpdate()
            .executeTakeFirstOrThrow();
        if (user.approved) return { approved: true };
        // Lock the counts this code falls under too (always in the same
        // order), so parallel guesses wait for each other and each sees the
        // wrong codes before it.
        const now = new Date();
        for (const key of scopes)
            await tx.$qb
                .insertInto("MarketRate")
                .values({
                    key,
                    count: 0,
                    expiresAt: new Date(
                        now.getTime() + FORGET_AFTER_MS,
                    ).toISOString(),
                })
                .onConflict((oc) => oc.doNothing())
                .execute();
        await tx.$qb
            .selectFrom("MarketRate")
            .select("key")
            .where("key", "in", scopes)
            .orderBy("key")
            .forUpdate()
            .execute();
        const counts = await tx.marketRate.findMany({
            where: { key: { in: scopes } },
        });
        const waits = await tx.marketRate.findMany({
            where: { key: { in: scopes.map((key) => `${key}:wait`) } },
        });
        const waitUntil = Math.max(
            0,
            ...waits.map((row) => row.expiresAt.getTime()),
        );
        if (waitUntil > now.getTime())
            return { waitMs: waitUntil - now.getTime() };

        const used = await tx.approvalCode.deleteMany({ where: { code } });
        if (used.count) {
            await tx.user.update({
                where: { id: session.user.id },
                data: { approved: true },
            });
            // Each clear needs a code an administrator handed out, so it
            // gives a guesser nothing.
            await tx.marketRate.deleteMany({
                where: {
                    key: {
                        in: [accountKey, networkKey].flatMap((key) => [
                            key,
                            `${key}:wait`,
                        ]),
                    },
                },
            });
            return { approved: true };
        }
        for (const row of counts) {
            const wrong =
                (row.expiresAt.getTime() > now.getTime() ? row.count : 0) + 1;
            await tx.marketRate.update({
                where: { key: row.key },
                data: {
                    count: wrong,
                    expiresAt: new Date(now.getTime() + FORGET_AFTER_MS),
                },
            });
            const wait = waitAfterWrongCode(
                wrong,
                row.key === networkKey
                    ? FREE_WRONG_CODES_PER_NETWORK
                    : FREE_WRONG_CODES,
            );
            if (wait) {
                const expiresAt = new Date(now.getTime() + wait);
                await tx.marketRate.upsert({
                    where: { key: `${row.key}:wait` },
                    create: { key: `${row.key}:wait`, count: 0, expiresAt },
                    update: { expiresAt },
                });
            }
        }
        return { wrong: true };
    });
    if ("waitMs" in attempt)
        fail(
            429,
            "TOO_MANY_GUESSES",
            `Too many wrong codes. Try again in ${minutes(attempt.waitMs)}.`,
        );
    if ("wrong" in attempt)
        fail(
            422,
            "INVALID_CODE",
            "This code is invalid or has already been used.",
        );
}
