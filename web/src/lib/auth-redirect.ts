/**
 * Only allow same-origin relative paths as post-login redirect targets,
 * so `?redirect=https://evil.com` or `?redirect=//evil.com` can't bounce users off-site.
 */
export function getSafeRedirect(value: string | string[] | null | undefined) {
    if (typeof value !== "string") return "/";

    try {
        // Only the origin: the setting may have a trailing slash or capitals.
        const base = new URL(process.env.BETTER_AUTH_URL as string).origin;
        const url = new URL(value, base);
        if (url.pathname.startsWith("//") || url.origin !== base) return "/";
        return url.pathname + url.search + url.hash;
    } catch {
        return "/";
    }
}

/** Build a link to an auth page that carries the redirect target along. */
export function withRedirect(path: string, redirectTo: string) {
    if (redirectTo === "/") return path;
    return `${path}?${new URLSearchParams({ redirect: redirectTo })}`;
}
