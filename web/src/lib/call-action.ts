import { unstable_rethrow } from "next/navigation";

import { withRedirect } from "./auth-redirect";

/**
 * Calls a server action from the browser. When no proper answer comes back
 * (no connection, a server error, or a new version of the site that no longer
 * knows this page's action), the result is `failed(message)`, for the page to
 * show; otherwise the whole page would turn into the error page. When the
 * session is over, it goes to sign in and comes back here afterwards.
 */
export async function callAction<T>(
    action: () => Promise<T>,
    failed: (message: string) => T,
): Promise<T> {
    try {
        return await action();
    } catch (e) {
        // An action that redirects arrives here too. That one is for Next.
        unstable_rethrow(e);
        const session = await fetch("/api/market/session", {
            cache: "no-store",
        }).catch(() => null);
        if (session?.status === 401) {
            const { pathname, search } = window.location;
            window.location.assign(withRedirect("/sign-in", pathname + search));
            return failed("Your session ended. Sign in again.");
        }
        return failed(
            "That didn’t go through. Check your connection and try again. If it keeps happening, reload this page.",
        );
    }
}
