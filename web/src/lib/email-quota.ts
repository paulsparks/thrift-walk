import { db } from "./db";
import { hits } from "./market/procedures";

// Limits on the email the site sends itself (lib/email.ts). In production
// that goes through one SMTP account, and a personal Gmail account sends only
// about 500 messages a day: once that is used up every send fails until the
// next day, password resets included. So the site keeps its own count, below
// the provider's, and shares it out so that strangers cannot use it all:
//
// - all email together: EMAIL_DAILY_LIMIT a day (default 240). A "day" is
//   24 hours from the first email after the last one ended, so two of them
//   can fall within one of the provider's rolling days: keep the limit under
//   half the provider's (Gmail: 500);
// - mailing list email (welcome emails, administrators' test emails): at
//   most half of that;
// - password resets for accounts that are not approved yet, which anyone can
//   make: at most a tenth;
// so at least 40% is always left for approved members' password resets.
// - Each account may also ask for RESETS_PER_ACCOUNT_PER_HOUR reset emails
//   an hour, so nobody's inbox can be flooded with them.
// - Each client network (lib/client-ip.ts) may ask for a few reset emails a
//   day (resetsPerNetworkPerDay), so that one stranger cannot spend the
//   approved members' share by asking for resets for their addresses.
//
// The counts live in MarketRate (keys "email:*") and are shared by every web
// process. A message counts once its slot is taken; a sender whose email was
// refused or could not be sent gives the slot back (EmailSlot.giveBack), so a
// mail server that is down for a while does not use up anyone's allowance.

const DAY_MS = 86_400_000;
const HOUR_MS = 3_600_000;
export const DEFAULT_DAILY_EMAIL_LIMIT = 240;
export const RESETS_PER_ACCOUNT_PER_HOUR = 3;

/** Emails the site may send in one day (see above). */
export function dailyEmailLimit() {
    const limit = Number(process.env.EMAIL_DAILY_LIMIT?.trim() || NaN);
    return Number.isInteger(limit) && limit > 0
        ? limit
        : DEFAULT_DAILY_EMAIL_LIMIT;
}

/** Reset emails one client network may ask for each day. */
export function resetsPerNetworkPerDay() {
    return Math.max(3, Math.floor(dailyEmailLimit() / 24));
}

/** Who an email is for, which decides which share of the day it uses. */
export type EmailPurpose = "list" | "reset" | "reset-unapproved";

function shareOf(purpose: EmailPurpose, limit: number) {
    if (purpose === "list") return Math.max(1, Math.floor(limit / 2));
    if (purpose === "reset-unapproved")
        return Math.max(1, Math.floor(limit / 10));
    return limit;
}

type Limit = [key: string, max: number, windowMs: number];

/** Counts taken for one email, which can be given back if it isn't sent. */
export type EmailSlot = { giveBack(): Promise<void> };

async function giveBack(keys: string[]) {
    if (!keys.length) return;
    await db.$qb
        .updateTable("MarketRate")
        .set((eb) => ({ count: eb("count", "-", 1) }))
        .where("key", "in", keys)
        .where("count", ">", 0)
        .where("expiresAt", ">", new Date().toISOString())
        .execute();
}

/**
 * Counts one email under each of `limits` ([key, most allowed, window]).
 * Null, with nothing counted, if any of them is used up.
 */
async function take(limits: Limit[]): Promise<EmailSlot | null> {
    const taken: string[] = [];
    for (const [key, max, windowMs] of limits) {
        taken.push(key);
        if ((await hits(db, key, windowMs)) > max) {
            await giveBack(taken);
            return null;
        }
    }
    let given = false;
    return {
        async giveBack() {
            if (given) return;
            given = true;
            await giveBack(taken);
        },
    };
}

/**
 * Takes one email from today's allowance. Null means none is left for this
 * purpose, and the email must not be sent.
 */
export function takeEmailSlot(purpose: EmailPurpose) {
    const limit = dailyEmailLimit();
    const limits: Limit[] = [["email:day", limit, DAY_MS]];
    if (purpose !== "reset")
        limits.unshift([
            `email:day:${purpose}`,
            shareOf(purpose, limit),
            DAY_MS,
        ]);
    return take(limits);
}

/**
 * Counts a password reset email for one account, asked for from `network`
 * (lib/client-ip.ts; undefined when the request did not come over HTTP).
 * Null means the account has had RESETS_PER_ACCOUNT_PER_HOUR in the last
 * hour already, or the network its resetsPerNetworkPerDay.
 */
export function takeResetSlot(userId: string, network?: string) {
    const limits: Limit[] = [
        [`email:reset:${userId}`, RESETS_PER_ACCOUNT_PER_HOUR, HOUR_MS],
    ];
    if (network !== undefined)
        limits.push([
            `email:reset-net:${network}`,
            resetsPerNetworkPerDay(),
            DAY_MS,
        ]);
    return take(limits);
}
