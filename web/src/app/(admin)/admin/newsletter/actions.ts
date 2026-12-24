"use server";

import { headers } from "next/headers";

import { MarketError } from "@/lib/market/validation";
import { sendTestWelcome } from "@/lib/newsletter";

/**
 * The admin page's "Send me a test" button: the welcome email to the
 * signed-in administrator's own address. sendTestWelcome checks the
 * session and the rate limit.
 */
export async function sendTestWelcomeEmail(): Promise<{
    ok: boolean;
    message: string;
}> {
    try {
        return { ok: true, message: await sendTestWelcome(await headers()) };
    } catch (e) {
        if (e instanceof MarketError) return { ok: false, message: e.message };
        console.error("newsletter test email", e);
        return {
            ok: false,
            message: "That didn’t work. Try again in a moment.",
        };
    }
}
