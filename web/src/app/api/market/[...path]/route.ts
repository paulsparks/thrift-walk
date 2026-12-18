import { auth } from "@/lib/auth";
import { upload } from "@/lib/market/media";
import {
    clientOperation,
    rate,
    serverOperation,
    session,
} from "@/lib/market/service";
import {
    boundedBody,
    fail,
    MarketError,
    requireGameProtocol,
    sameOrigin,
} from "@/lib/market/validation";

export const runtime = "nodejs";
// The most a JSON body may hold. An item's fields allow 120 + 5000 + 2048
// characters (code points), which a client may send as \uXXXX escapes, 12
// bytes for a character outside the BMP: about 86 KB, so items get 128 KiB.
// Everything else is short.
const BODY_LIMIT = 16384;
const ITEM_BODY_LIMIT = 131072;

// Client operations. `protocol` marks the ones only the game calls: a tab still
// running an older build sends no (or an older) version and must reload before
// it can join or read the world. (server/* calls are checked in
// serverOperation, after the game server has authenticated.)
const operations: Record<string, { methods: string[]; protocol?: true }> = {
    session: { methods: ["GET"] },
    stores: { methods: ["GET", "POST", "DELETE"] },
    inventory: { methods: ["GET"] },
    item: { methods: ["POST", "DELETE"] },
    wishlist: { methods: ["GET", "POST"] },
    ticket: { methods: ["POST"], protocol: true },
    world: { methods: ["GET"], protocol: true },
    upload: { methods: ["POST"] },
};
async function handle(
    req: Request,
    ctx: { params: Promise<{ path: string[] }> },
) {
    try {
        const { path } = await ctx.params;
        const internal = path.length === 2 && path[0] === "server";
        const op = path.at(-1) || "";
        // Own entries only: "constructor" and the like are on every object.
        const operation = Object.hasOwn(operations, op)
            ? operations[op]
            : undefined;
        if (
            internal
                ? req.method !== "POST"
                : path.length !== 1 || !operation?.methods.includes(req.method)
        )
            fail(405, "METHOD_NOT_ALLOWED", "Method not allowed.");
        if (!internal && req.method !== "GET") sameOrigin(req);
        if (!internal && operation?.protocol) requireGameProtocol(req);
        if (op === "session" && !internal) {
            const { response: current, headers } = await auth.api.getSession({
                headers: req.headers,
                query: { disableCookieCache: true },
                returnHeaders: true,
            });
            if (!current)
                fail(
                    401,
                    "SESSION_ENDED",
                    "Your session ended. Sign in again.",
                );
            headers.set("Cache-Control", "no-store");
            return Response.json(
                { user: { id: current.user.id, name: current.user.name } },
                { headers },
            );
        }
        let result: unknown;
        if (op === "upload" && !internal) {
            const s = await session(req);
            await rate(`${s.user.id}:upload`, 12);
            result = await upload(req, s.user.id);
        } else {
            let body: Record<string, unknown>;
            if (req.method === "GET")
                body = Object.fromEntries(new URL(req.url).searchParams);
            else {
                const raw = new TextDecoder().decode(
                    await boundedBody(
                        req,
                        op === "item" ? ITEM_BODY_LIMIT : BODY_LIMIT,
                    ),
                );
                try {
                    body = JSON.parse(raw);
                } catch {
                    fail(422, "INVALID_JSON", "Invalid JSON.");
                }
                if (!body || Array.isArray(body) || typeof body !== "object")
                    fail(422, "INVALID_INPUT", "Expected an object.");
            }
            if ("ownerId" in body || "userId" in body)
                fail(
                    422,
                    "INVALID_INPUT",
                    "Identity must not be supplied by clients.",
                );
            result = internal
                ? await serverOperation(req, op, body)
                : await clientOperation(req, op, body);
        }
        return Response.json(result, {
            headers: { "Cache-Control": "no-store" },
        });
    } catch (e) {
        // Anything but a MarketError is unexpected: keep its cause.
        if (!(e instanceof MarketError))
            console.error("Market request failed", e);
        const error =
            e instanceof MarketError
                ? e
                : new MarketError(
                      503,
                      "UNAVAILABLE",
                      "Service unavailable. Please retry.",
                  );
        return Response.json(
            { code: error.code, message: error.message },
            { status: error.status, headers: { "Cache-Control": "no-store" } },
        );
    }
}

export { handle as GET, handle as POST, handle as DELETE };
