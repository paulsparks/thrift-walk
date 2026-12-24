/** Shown instead of signing in, which can't work without the cookie. */
export const COOKIES_BLOCKED =
    "Your browser is blocking cookies, and ThriftWalk needs one to keep you signed in. Allow cookies for this site, then try again.";

/**
 * Goes to `target` once the visitor has signed in or used an invite code. A
 * full page load, not the router: before that, the router remembered that the
 * members' pages lead to the sign-in page, and it would go straight back
 * there. It also clears what this tab still held of an account that was
 * signed in before.
 */
export function enter(target: string) {
    window.location.replace(target);
}
