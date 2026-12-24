import { ORMError } from "@zenstackhq/orm";
import { isAPIError } from "better-auth/api";
import { getSessionCookie } from "better-auth/cookies";
import { type NextRequest, NextResponse } from "next/server";

import { auth } from "@/lib/auth";
import { plainPage } from "@/lib/plain-page";

/** Pages reachable without a session. Everything else is gated by default. */
const PUBLIC_PAGES = new Set([
    "/sign-in",
    "/sign-up",
    "/forgot-password",
    "/reset-password",
    "/terms",
    "/privacy",
    "/api/newsletter/unsubscribe", // the link in every newsletter email
    "/api/auth/sign-in/email",
    "/api/auth/sign-up/email",
    "/api/auth/sign-in/social",
    "/api/auth/callback/google",
    "/api/auth/error",
    "/api/auth/sign-out",
    "/api/auth/request-password-reset",
    "/api/auth/reset-password",
]);

// What a phone needs to add the game to its home screen (the web app manifest
// linked from the game page, and its icons). Browsers fetch these without the
// session cookie, and they say nothing about any account.
const PUBLIC_FILES = new Set([
    "/game.webmanifest",
    "/game-icon-192.png",
    "/game-icon-512.png",
    "/apple-icon.png", // the home-screen icon for the site itself
]);

function isPublic(pathname: string) {
    return (
        PUBLIC_PAGES.has(pathname) ||
        PUBLIC_FILES.has(pathname) ||
        /^\/api\/auth\/reset-password\/[^/]+$/.test(pathname)
    );
}

// Static files of the game export (index.wasm, index.pck, index.js, the audio
// worklets, icons). The page itself (/game/, /game/index.html) is not an asset.
function isGameAsset(pathname: string) {
    return /^\/game\/[^/]+\.(wasm|pck|js|png)$/.test(pathname);
}

// The game page loads ~8 static assets (wasm, pck, js, images). Checking the
// session in the database for each one multiplies load, so remember for a
// short time which session cookies were just verified as signed-in and
// approved. Only game assets trust this; pages and APIs always check the
// database. A revoked session can therefore still fetch static game files for
// at most this long.
const VERIFIED_TTL_MS = 60_000;
const VERIFIED_MAX = 5000;
const verifiedSessions = new Map<string, number>();

function isVerified(cookie: string) {
    const expires = verifiedSessions.get(cookie);
    if (expires === undefined) return false;
    if (expires > Date.now()) return true;
    verifiedSessions.delete(cookie);
    return false;
}

function rememberVerified(cookie: string) {
    if (verifiedSessions.size >= VERIFIED_MAX) {
        const now = Date.now();
        for (const [key, expires] of verifiedSessions)
            if (expires <= now) verifiedSessions.delete(key);
        if (verifiedSessions.size >= VERIFIED_MAX) verifiedSessions.clear();
    }
    verifiedSessions.set(cookie, Date.now() + VERIFIED_TTL_MS);
}

/**
 * Whether a POST came from one of this site's own pages. Browsers send Origin
 * with every POST; an older one may leave it out but send Sec-Fetch-Site.
 * A request with neither is refused.
 */
function fromThisSite(request: NextRequest) {
    const origin = request.headers.get("origin");
    if (!origin) return request.headers.get("sec-fetch-site") === "same-origin";
    const allowed = new Set([request.nextUrl.origin]);
    if (process.env.BETTER_AUTH_URL)
        allowed.add(new URL(process.env.BETTER_AUTH_URL).origin);
    return allowed.has(origin);
}

async function signOut(request: NextRequest) {
    // 303: the browser follows a redirect after a POST with a GET.
    const response = NextResponse.redirect(
        new URL("/sign-in", request.url),
        303,
    );

    try {
        // Invalidates the session in the DB and returns the Set-Cookie headers that clear it.
        const { headers } = await auth.api.signOut({
            headers: request.headers,
            returnHeaders: true,
        });
        for (const cookie of headers.getSetCookie()) {
            response.headers.append("set-cookie", cookie);
        }
    } catch {
        // No session / already signed out: still land on the sign-in page.
    }

    return response;
}

type Session = typeof auth.$Infer.Session | null;

// The new cookies of sessions renewed in the last minute, by the cookie the
// request had. An answer can get lost: leaving a page cancels whatever it was
// still loading. So for a minute every answer carries the new cookie, not
// only the one to the request that renewed the session.
const RESEND_MS = 60_000;
const renewedCookies = new Map<string, string[]>();

/**
 * The session a request belongs to, read from the database, and the cookies
 * its answer has to carry. A session over a day old is renewed here, and only
 * here (see `session` in lib/auth.ts): the browser drops its cookie 7 days
 * after it last got one, so every renewal must reach it. Throws when the
 * database can't be asked.
 */
async function checkSession(request: NextRequest, cookie: string | null) {
    // Files (a name with a dot, such as the game's, and Next's own, such as
    // resized images) may be kept in a cache, which must never hold
    // somebody's cookie. They don't renew the session.
    const { pathname } = request.nextUrl;
    const file = pathname.startsWith("/_next/") || /\.[^/]*$/.test(pathname);
    try {
        const { response: session, headers } = await auth.api.getSession({
            headers: request.headers,
            method: file ? "GET" : "POST",
            query: { disableCookieCache: true },
            returnHeaders: true,
        });
        if (!session || !cookie || file) return { session, cookies: [] };
        const renewed = headers.getSetCookie();
        if (renewed.length) {
            renewedCookies.set(cookie, renewed);
            setTimeout(() => renewedCookies.delete(cookie), RESEND_MS).unref();
        }
        return { session, cookies: renewedCookies.get(cookie) ?? [] };
    } catch (error) {
        // The session ended just as it was being renewed, for example with a
        // sign-out in another tab.
        const cause = isAPIError(error) && error.cause;
        if (cause instanceof ORMError && cause.reason === "not-found")
            return { session: null, cookies: [] };
        throw error;
    }
}

/**
 * The answer while the database can't be reached: nobody gets in, since
 * nobody can be checked, but it says so and that trying again will help.
 */
function unavailable(pathname: string) {
    const headers = { "Retry-After": "30", "Cache-Control": "no-store" };
    if (isGameAsset(pathname))
        return new NextResponse(null, { status: 503, headers });
    if (pathname.startsWith("/api/")) {
        const message = "ThriftWalk isn’t answering. Try again in a moment.";
        return NextResponse.json(
            { error: message, message, code: "UNAVAILABLE" },
            { status: 503, headers },
        );
    }
    return plainPage(
        {
            sign: "Back soon",
            title: "We’ll be right back",
            body: [
                "ThriftWalk can’t open this page right now. Nothing you saved is lost. Wait a moment, then try again.",
            ],
            // An empty link opens the same address again.
            button: '<p><a class="button" href="">Try again</a></p>',
        },
        503,
        headers,
    );
}

export default async function proxy(request: NextRequest) {
    const { pathname } = request.nextUrl;
    const cookie = getSessionCookie(request);

    if (pathname === "/api/auth/sign-out" && cookie)
        verifiedSessions.delete(cookie);
    // Signing out takes a POST from one of this site's pages, so another site
    // cannot sign a member out with a link, an image or a redirect. A GET
    // shows a page with a Sign out button (app/(auth)/sign-out), so the
    // plain links to /sign-out still lead somewhere useful.
    if (pathname === "/sign-out") {
        if (request.method === "POST") {
            if (!fromThisSite(request))
                return new NextResponse(
                    "To sign out, use the Sign out button on ThriftWalk.",
                    {
                        status: 403,
                        headers: { "Cache-Control": "no-store" },
                    },
                );
            if (cookie) verifiedSessions.delete(cookie);
            return signOut(request);
        }
        if (request.method !== "GET" && request.method !== "HEAD")
            return new NextResponse(null, {
                status: 405,
                headers: { Allow: "GET, HEAD, POST" },
            });
        if (!cookie)
            return NextResponse.redirect(new URL("/sign-in", request.url));
        return NextResponse.next();
    }

    if (
        isPublic(pathname) ||
        pathname.startsWith("/api/market/server/") ||
        pathname.startsWith("/api/scan-transfer/") ||
        (pathname === "/api/health" && request.headers.has("authorization"))
    ) {
        return NextResponse.next();
    }

    if (isGameAsset(pathname) && cookie && isVerified(cookie)) {
        return NextResponse.next();
    }

    let checked: Awaited<ReturnType<typeof checkSession>>;
    try {
        checked = await checkSession(request, cookie);
    } catch {
        // better-auth has logged what went wrong.
        return unavailable(pathname);
    }
    if (cookie) {
        if (checked.session?.user.approved) rememberVerified(cookie);
        else verifiedSessions.delete(cookie);
    }
    const response = admit(request, checked.session);
    for (const renewed of checked.cookies)
        response.headers.append("set-cookie", renewed);
    return response;
}

/** Lets a request through, or says why not, given whose session it has. */
function admit(request: NextRequest, session: Session) {
    const { pathname, search } = request.nextUrl;

    if (session?.user.approved || (session && pathname === "/approval")) {
        return NextResponse.next();
    }

    if (isGameAsset(pathname)) {
        return new NextResponse(null, {
            status: session ? 403 : 401,
            headers: { "Cache-Control": "no-store" },
        });
    }

    if (pathname.startsWith("/api/")) {
        const message = session
            ? "Account approval required."
            : "Sign in required.";
        return NextResponse.json(
            {
                error: message,
                message,
                code: session ? "APPROVAL_REQUIRED" : "SESSION_ENDED",
            },
            {
                status: session ? 403 : 401,
                headers: { "Cache-Control": "no-store" },
            },
        );
    }

    const signInUrl = request.nextUrl.clone();
    signInUrl.pathname = session ? "/approval" : "/sign-in";
    signInUrl.search = "";
    // Keep the original path and query string so we can send them back after sign-in.
    signInUrl.searchParams.set("redirect", pathname + search);

    return NextResponse.redirect(signInUrl);
}

export const config = {
    // Next reads the whole body of every non-GET request the proxy sees into
    // memory before the route runs (up to proxyClientMaxBodySize in
    // next.config.ts, 1 MB). The three large uploads skip the proxy so they
    // can stream: POST /api/scan and POST /api/market/upload check the
    // session and approval themselves before reading the body, and
    // /api/scan-transfer/* checks its signed token first.
    matcher: [
        "/((?!_next/static/|favicon\\.ico$|api/scan$|api/scan-transfer/|api/market/upload$).*)",
    ],
};
