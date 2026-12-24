import { zenstackAdapter } from "@zenstackhq/better-auth";
import { betterAuth } from "better-auth";
import { APIError, createAuthMiddleware, isAPIError } from "better-auth/api";

import { afterResponse } from "./after-response";
import { clientIp, guessNetwork } from "./client-ip";
import { db } from "./db";
import { emailRoute, passwordResetEmail, sendEmail } from "./email";
import { type EmailSlot, takeEmailSlot, takeResetSlot } from "./email-quota";
import { bioSchema } from "./profile-bio";
import {
    countWrongPassword,
    forgetWrongPasswords,
    forgetWrongPasswordsEverywhere,
    mustWaitToSignIn,
    WRONG_PASSWORDS_MESSAGE,
} from "./sign-in-limit";
import { HIDDEN_CHARACTERS, MAX_ACCENTS, textProblem } from "./text-rules";

// The same limits as the profile form (components/profile-editor.tsx). The
// browser checks them for a friendly message; the server enforces them,
// because /api/auth/sign-up/email and /api/auth/update-user take any JSON.
export const NAME_MAX_LENGTH = 120;
export const IMAGE_MAX_LENGTH = 2048;
// The longest address email can be delivered to.
export const EMAIL_MAX_LENGTH = 254;

/** Why `value` cannot be a display name, or undefined if it can. */
export function displayNameError(value: unknown) {
    if (typeof value !== "string") return "Enter a display name.";
    const name = value.trim();
    if (!name) return "Enter a display name.";
    if (name.length > NAME_MAX_LENGTH)
        return `Use a display name of ${NAME_MAX_LENGTH} characters or fewer.`;
    const problem = textProblem(name);
    return problem && `Your display name ${problem}`;
}

/** A name from an identity provider, changed as little as makes it one. */
function tidyName(value: unknown, fallback = "") {
    const tidied = String(value ?? "")
        .replace(new RegExp(HIDDEN_CHARACTERS, "gu"), " ")
        .replace(new RegExp(`(\\p{M}{${MAX_ACCENTS}})\\p{M}+`, "gu"), "$1");
    for (const candidate of [tidied, fallback]) {
        const name = candidate.trim().slice(0, NAME_MAX_LENGTH).trim();
        if (!displayNameError(name)) return name;
    }
    return "Member";
}

/**
 * Why `value` cannot be a profile photo link, or undefined if it can. Empty
 * and null mean no photo.
 */
export function photoUrlError(value: unknown) {
    if (value === null || value === undefined) return undefined;
    if (typeof value !== "string") return "Use a link to a photo.";
    const link = value.trim();
    if (!link) return undefined;
    if (link.length > IMAGE_MAX_LENGTH)
        return `Use a photo link of ${IMAGE_MAX_LENGTH} characters or fewer.`;
    if (HIDDEN_CHARACTERS.test(link))
        return "Remove the hidden characters from your photo link.";
    let url: URL;
    try {
        url = new URL(link);
    } catch {
        return "Use a photo link that starts with https://.";
    }
    if (url.protocol !== "https:" || url.username || url.password)
        return "Use a photo link that starts with https:// and has no user name or password in it.";
    return undefined;
}

/**
 * Checks the name and photo a user is created or updated with. What a person
 * typed (sign-up, profile edits, and any other route) is refused with the
 * reason. What an identity provider such as Google sends at sign-in is
 * tidied instead, so an odd profile there cannot lock anyone out.
 */
function checkProfile(
    data: Record<string, unknown>,
    path: string | undefined,
    fallbackName?: string,
) {
    const fromProvider = /^\/(callback|oauth2)\/|^\/sign-in\/social$/.test(
        path ?? "",
    );
    const changes: { name?: string; image?: string | null } = {};
    if (data.name !== undefined) {
        const error = displayNameError(data.name);
        if (!error) changes.name = (data.name as string).trim();
        else if (!fromProvider)
            throw APIError.fromStatus("BAD_REQUEST", { message: error });
        else changes.name = tidyName(data.name, fallbackName);
    }
    if (data.image !== undefined) {
        const error = photoUrlError(data.image);
        if (!error)
            changes.image =
                typeof data.image === "string" && data.image.trim()
                    ? data.image.trim()
                    : null;
        else if (!fromProvider)
            throw APIError.fromStatus("BAD_REQUEST", { message: error });
        else changes.image = null;
    }
    return changes;
}

/**
 * Sends a password reset link: through the delivery webhook when one is set,
 * otherwise the site's own email (SMTP, or the development outbox; see
 * lib/email.ts). _components/recovery.ts makes the same choice. Throws when
 * the email could not be sent. Returns whether it was sent: false, quietly,
 * when the day's email is used up. Day slots it takes are added to `slots`.
 */
async function deliverReset(
    user: { email: string; name: string; approved?: unknown },
    url: string,
    slots: EmailSlot[],
): Promise<boolean> {
    const endpoint = process.env.RESET_EMAIL_WEBHOOK_URL;
    if (!endpoint) {
        if (!emailRoute())
            throw new Error(
                "Password recovery email delivery is not configured",
            );
        // The site's share of the day's email: accounts not yet approved,
        // which anyone can make, get only a small part.
        const day = await takeEmailSlot(
            user.approved === true ? "reset" : "reset-unapproved",
        );
        if (!day) {
            // One line, not a stack trace for every request.
            console.error("password reset: daily email limit reached");
            return false;
        }
        slots.push(day);
        const sent = await sendEmail({
            to: user.email,
            ...passwordResetEmail(url),
        });
        if (!sent.ok)
            throw new Error("Password recovery email delivery failed");
        return true;
    }
    const response = await fetch(endpoint, {
        method: "POST",
        headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${process.env.RESET_EMAIL_WEBHOOK_SECRET || ""}`,
        },
        body: JSON.stringify({
            to: user.email,
            name: user.name,
            resetUrl: url,
        }),
        signal: AbortSignal.timeout(10000),
    });
    if (!response.ok)
        throw new Error("Password recovery email delivery failed");
    return true;
}

/**
 * Whether any value sent with a request holds a NUL character. The database
 * refuses text with one, even to look something up by, which would end in a
 * server error. Nothing the site sends has one.
 */
function hasNul(...parts: unknown[]) {
    return parts
        .flatMap((part) => Object.values(part ?? {}))
        .some((value) => typeof value === "string" && value.includes("\0"));
}

export const auth = betterAuth({
    baseURL: process.env.BETTER_AUTH_URL,
    database: zenstackAdapter(db, {
        provider: "postgresql",
    }),
    // A session lasts 7 days and is renewed, at most once a day, when its
    // owner visits. Only a check that asks for it (method: "POST") renews it.
    // proxy.ts is the only one that does, because a renewal is worth nothing
    // unless the browser also gets the new cookie, and most other checks have
    // no way to send it.
    session: { deferSessionRefresh: true },
    // The site has no use for these, and they would check any number of
    // guesses at the password of a session somebody left open.
    disabledPaths: ["/verify-password", "/change-password"],
    rateLimit: {
        enabled: true,
        window: 60,
        max: 30,
        // Per network. Many people can share one (an office, a phone
        // carrier), so there is room for several signing in at once. Guessing
        // one member's password is slowed further in lib/sign-in-limit.ts.
        customRules: {
            "/sign-in/email": { window: 10, max: 10 },
            "/sign-up/email": { window: 10, max: 10 },
        },
    },
    advanced: {
        // Only the password reset email uses this. Its request is answered
        // without waiting for the mail server, or the time the answer takes
        // would tell whether the address has an account.
        backgroundTasks: {
            handler: (task) => afterResponse("background task", () => task),
        },
    },
    hooks: {
        before: createAuthMiddleware(async (ctx) => {
            if (hasNul(ctx.body, ctx.query, ctx.params))
                throw APIError.fromStatus("BAD_REQUEST", {
                    message: "Remove the hidden characters and try again.",
                    code: "INVALID_CHARACTER",
                });
            const email = ctx.body?.email;
            if (typeof email !== "string") return;
            if (
                ctx.path === "/sign-up/email" &&
                email.length > EMAIL_MAX_LENGTH
            )
                throw APIError.fromStatus("BAD_REQUEST", {
                    message: `Use an email address of ${EMAIL_MAX_LENGTH} characters or fewer.`,
                    code: "INVALID_EMAIL",
                });
            if (
                ctx.path === "/sign-in/email" &&
                ctx.headers &&
                (await mustWaitToSignIn(email, ctx.headers))
            )
                throw APIError.fromStatus("TOO_MANY_REQUESTS", {
                    message: WRONG_PASSWORDS_MESSAGE,
                    code: "TOO_MANY_WRONG_PASSWORDS",
                });
        }),
        after: createAuthMiddleware(async (ctx) => {
            if (ctx.path !== "/sign-in/email" || !ctx.headers) return;
            const { newSession, returned } = ctx.context;
            if (newSession)
                await forgetWrongPasswords(ctx.body.email, ctx.headers);
            else if (isAPIError(returned) && returned.status === "UNAUTHORIZED")
                await countWrongPassword(ctx.body.email, ctx.headers);
        }),
    },
    emailAndPassword: {
        enabled: true,
        // A password reset signs the account out everywhere. Whoever knew
        // the old password, or signed up with this address before its owner
        // did, loses the sessions they hold.
        revokeSessionsOnPasswordReset: true,
        onPasswordReset: async ({ user }) => {
            // The other links sent to this account stop working too, or
            // someone with an older one could change the password again.
            await db.verification.deleteMany({
                where: {
                    identifier: { startsWith: "reset-password:" },
                    value: user.id,
                },
            });
            await forgetWrongPasswordsEverywhere(user.email);
        },
        sendResetPassword: async ({ user, url }, request) => {
            // Whoever asks for a reset may name any page of the site for the
            // link to end on, and anyone can ask for any address. Only the
            // page with the new password form is of any use to its owner.
            const link = `${url.split("?")[0]}?callbackURL=%2Freset-password`;
            // A few an hour per account, and a few a day per client network
            // (lib/email-quota.ts). Past that the request is quietly
            // dropped: the answer looks the same as ever, and the inbox is
            // not flooded.
            const slot = await takeResetSlot(
                user.id,
                request ? guessNetwork(clientIp(request.headers)) : undefined,
            );
            if (!slot) {
                console.warn("password reset: limit for an account or network");
                return;
            }
            // An email that is not sent gives its counts back, so a mail
            // server that is down for a while does not use them up.
            const slots: EmailSlot[] = [slot];
            let sent = false;
            try {
                sent = await deliverReset(user, link, slots);
            } finally {
                if (!sent) await Promise.all(slots.map((s) => s.giveBack()));
            }
        },
    },
    socialProviders:
        process.env.GOOGLE_CLIENT_ID && process.env.GOOGLE_CLIENT_SECRET
            ? {
                  google: {
                      clientId: process.env.GOOGLE_CLIENT_ID,
                      clientSecret: process.env.GOOGLE_CLIENT_SECRET,
                  },
              }
            : {},
    databaseHooks: {
        user: {
            create: {
                before: async (user, context) => ({
                    data: checkProfile(
                        user,
                        context?.path,
                        user.email?.split("@")[0],
                    ),
                }),
            },
            update: {
                before: async (user, context) => ({
                    data: checkProfile(user, context?.path),
                }),
            },
        },
    },
    user: {
        additionalFields: {
            bio: {
                type: "string",
                required: false,
                defaultValue: "",
                validator: { input: bioSchema },
            },
            approved: { type: "boolean", defaultValue: false, input: false },
            role: {
                type: ["User", "Admin"],
                defaultValue: "User",
                input: false,
            },
        },
    },
});
