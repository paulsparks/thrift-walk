import { clientIp, guessNetwork } from "./client-ip";
import { db } from "./db";
import { digest, hits } from "./market/procedures";

// How often one network may type a wrong password for one email address. The
// limit on sign-ins as a whole (rateLimit in lib/auth.ts) only slows a network
// down, so on its own it would leave a guesser some 86,000 tries a day at one
// member's password.
//
// Counted for the address and the network together, never for the address
// alone: a stranger could then keep its owner out by typing wrong passwords.
// For the same reason a right password, and a password reset, clear the count.
//
// Addresses without an account count the same, so the answer doesn't tell
// whether there is one. The counts live in MarketRate; the address is hashed
// there. Tries made at the same moment can go a little over, but only by as
// many as rateLimit lets one network make at once.
export const WRONG_PASSWORDS = 10;
const WINDOW_MS = 15 * 60_000;
export const WRONG_PASSWORDS_MESSAGE =
    "Too many wrong passwords. Wait 15 minutes, then try again.";

function keyFor(email: string, headers: Headers) {
    return `sign-in:${guessNetwork(clientIp(headers))}:${digest(email.toLowerCase())}`;
}

/** Whether this network has to wait before trying `email` again. */
export async function mustWaitToSignIn(email: string, headers: Headers) {
    const row = await db.marketRate.findUnique({
        where: { key: keyFor(email, headers) },
    });
    return (
        row !== null &&
        row.count >= WRONG_PASSWORDS &&
        row.expiresAt.getTime() > Date.now()
    );
}

export async function countWrongPassword(email: string, headers: Headers) {
    await hits(db, keyFor(email, headers), WINDOW_MS);
}

export async function forgetWrongPasswords(email: string, headers: Headers) {
    await db.marketRate.deleteMany({ where: { key: keyFor(email, headers) } });
}

/**
 * For after a password reset, on every network: the link is often opened on
 * another one (a phone) than the wrong passwords were typed on.
 */
export async function forgetWrongPasswordsEverywhere(email: string) {
    await db.marketRate.deleteMany({
        where: {
            key: {
                startsWith: "sign-in:",
                endsWith: `:${digest(email.toLowerCase())}`,
            },
        },
    });
}
