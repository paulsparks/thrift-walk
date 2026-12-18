import { connection } from "next/server";

import { emailRoute } from "@/lib/email";

/**
 * Whether this server can email password recovery links. Recovery mail goes
 * out through RESET_EMAIL_WEBHOOK_URL, or else through the site's own email
 * (SMTP_HOST, or EMAIL_OUTBOX_DIR in development; see sendResetPassword in
 * lib/auth.ts and lib/email.ts). With none of them better-auth still answers
 * the request, but no link is ever sent, so the pages offer the team's
 * contact details instead.
 *
 * Awaiting `connection()` reads the setting from the running server on each
 * request rather than freezing it into a build.
 */
export async function passwordRecoveryAvailable() {
    await connection();
    // The same test as lib/auth.ts, so the two always agree.
    return (
        Boolean(process.env.RESET_EMAIL_WEBHOOK_URL) || emailRoute() !== null
    );
}
