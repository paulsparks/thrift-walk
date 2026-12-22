import { connection } from "next/server";

/**
 * Contact details the site shows (the Discord invite and the contact email).
 *
 * They come from the environment, not from the code, so a deployment can
 * change them without a rebuild: set SITE_DISCORD_URL and SITE_CONTACT_EMAIL
 * (see secretspec.toml and deploy/README.md). Either can be left unset, and
 * the pages then leave that contact out rather than show a broken link.
 */
export type SiteConfig = {
    /** HTTPS invite link to the community Discord, or null if not set. */
    discordUrl: string | null;
    /** Address for support, privacy and legal requests, or null if not set. */
    contactEmail: string | null;
};

function discordUrl(value: string | undefined) {
    const text = value?.trim();
    if (!text) return null;
    try {
        const url = new URL(text);
        return url.protocol === "https:" ? url.toString() : null;
    } catch {
        return null;
    }
}

function contactEmail(value: string | undefined) {
    const text = value?.trim();
    // Loose on purpose: this only keeps a typo from becoming a mailto: link.
    return text && /^[^\s@<>"']+@[^\s@<>"']+\.[^\s@<>"']+$/.test(text)
        ? text
        : null;
}

/**
 * Reads the settings from the environment as it is right now. For code that
 * runs outside a page render (after a response, in a script or a test); pages
 * use getSiteConfig().
 */
export function readSiteConfig(): SiteConfig {
    return {
        discordUrl: discordUrl(process.env.SITE_DISCORD_URL),
        contactEmail: contactEmail(process.env.SITE_CONTACT_EMAIL),
    };
}

/**
 * Reads the settings for this request. Awaiting `connection()` keeps the
 * values out of anything rendered at build time, so they are read from the
 * running server's environment.
 */
export async function getSiteConfig(): Promise<SiteConfig> {
    await connection();
    return readSiteConfig();
}
