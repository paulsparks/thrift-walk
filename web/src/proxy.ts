import { getSessionCookie } from "better-auth/cookies";
import { type NextRequest, NextResponse } from "next/server";

import { currentSession } from "@/lib/approval";
import { auth } from "@/lib/auth";

/** Pages reachable without a session. Everything else is gated by default. */
const PUBLIC_PAGES = new Set([
    "/sign-in",
    "/sign-up",
    "/forgot-password",
    "/reset-password",
    "/terms",
    "/privacy",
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

async function signOut(request: NextRequest) {
    const response = NextResponse.redirect(new URL("/sign-in", request.url));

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

export default async function proxy(request: NextRequest) {
    const { pathname, search } = request.nextUrl;
    const cookie = getSessionCookie(request);

    if (pathname === "/sign-out" || pathname === "/api/auth/sign-out") {
        if (cookie) verifiedSessions.delete(cookie);
    }
    if (pathname === "/sign-out") {
        return signOut(request);
    }

    if (
        isPublic(pathname) ||
        pathname.startsWith("/api/market/server/") ||
        pathname.startsWith("/api/scan-transfer/") ||
        (pathname === "/api/health" && request.headers.has("authorization"))
    ) {
        return NextResponse.next();
    }

    const gameAsset = isGameAsset(pathname);
    if (gameAsset && cookie && isVerified(cookie)) {
        return NextResponse.next();
    }

    const session = await currentSession(request.headers);

    if (session?.user.approved) {
        if (cookie) rememberVerified(cookie);
        return NextResponse.next();
    }
    if (cookie) verifiedSessions.delete(cookie);
    if (session && pathname === "/approval") {
        return NextResponse.next();
    }

    if (gameAsset) {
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
    matcher: ["/((?!_next/static/|favicon\\.ico$).*)"],
};
