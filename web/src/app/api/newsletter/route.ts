import { currentSession } from "@/lib/approval";
import {
    boundedBody,
    fail,
    MarketError,
    sameOrigin,
} from "@/lib/market/validation";
import { clientIp, subscribe } from "@/lib/newsletter";

export const runtime = "nodejs";

/** A JSON body of `{ email }` fits in far less than this. */
const MAX_BODY_BYTES = 2048;

const noStore = { "Cache-Control": "no-store" };

/**
 * The footer's "Join the market" form: `{ email }` as JSON from a signed-in,
 * approved member (the proxy already turns everyone else away). Answers
 * `{ ok: true, message }`, or `{ error }` with an HTTP error status.
 */
export async function POST(req: Request) {
    try {
        // The same defence against cross-site requests as /api/market.
        sameOrigin(req);
        const type = req.headers.get("content-type") ?? "";
        if (!/^application\/json\s*(;|$)/i.test(type))
            fail(415, "UNSUPPORTED_MEDIA_TYPE", "Send the address as JSON.");
        const declared = Number(req.headers.get("content-length"));
        if (declared > MAX_BODY_BYTES)
            fail(413, "REQUEST_TOO_LARGE", "Request is too large.");
        const session = await currentSession(req.headers);
        if (!session) fail(401, "SESSION_ENDED", "Sign in to join the list.");
        if (!session.user.approved)
            fail(403, "APPROVAL_REQUIRED", "Account approval required.");

        let body: unknown;
        try {
            body = JSON.parse(
                new TextDecoder().decode(
                    await boundedBody(req, MAX_BODY_BYTES),
                ),
            );
        } catch (e) {
            if (e instanceof MarketError && e.code === "REQUEST_TOO_LARGE")
                fail(413, e.code, "Request is too large.");
            if (e instanceof MarketError) throw e;
            fail(422, "INVALID_JSON", "Invalid JSON.");
        }
        if (!body || typeof body !== "object" || Array.isArray(body))
            fail(422, "INVALID_INPUT", "Expected an object.");

        const message = await subscribe(
            (body as { email?: unknown }).email,
            session.user.id,
            clientIp(req.headers),
            session.user.email,
        );
        return Response.json({ ok: true, message }, { headers: noStore });
    } catch (e) {
        const error =
            e instanceof MarketError
                ? e
                : new MarketError(
                      503,
                      "UNAVAILABLE",
                      "That didn’t work. Try again in a moment.",
                  );
        if (!(e instanceof MarketError)) console.error("newsletter signup", e);
        return Response.json(
            { error: error.message, code: error.code },
            { status: error.status, headers: noStore },
        );
    }
}
