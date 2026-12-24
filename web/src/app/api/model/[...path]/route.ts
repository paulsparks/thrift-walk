import { authContext, dbWithAuth } from "@/lib/db";
import { session } from "@/lib/market/service";
import { fail, MarketError, sameOrigin, text } from "@/lib/market/validation";

export const runtime = "nodejs";

// The address ZenStack's browser hooks call (Providers.tsx). The site uses one
// of them, to take an item off the member's own wishlist
// (wishlist-remove-button.tsx), and that is all this route does. Do not put
// ZenStack's general query handler here: it runs whatever query it is sent,
// and a short one that nests relations (a store's items, their store's items,
// and so on) asks for more rows than the database or this server can hold.
// Give anything else the site needs its own operation in /api/market.
async function handler(
    req: Request,
    ctx: { params: Promise<{ path: string[] }> },
) {
    try {
        const { path } = await ctx.params;
        if (
            req.method !== "DELETE" ||
            path.join("/") !== "wishlistItem/deleteMany"
        )
            fail(403, "FORBIDDEN", "Use the validated marketplace API.");
        sameOrigin(req);
        const s = await session(req);
        const itemId = wantedItem(new URL(req.url).searchParams.get("q"));
        const { count } = await dbWithAuth
            .$setAuth(authContext(s))
            .wishlistItem.deleteMany({ where: { itemId } });
        // The shape the hook expects.
        return answer({ data: { count } }, 200);
    } catch (e) {
        if (e instanceof MarketError)
            return answer({ code: e.code, message: e.message }, e.status);
        console.error("Wishlist request failed", e);
        return answer(
            {
                code: "UNAVAILABLE",
                message: "Service unavailable. Please retry.",
            },
            503,
        );
    }
}

/** The item in `{"where":{"itemId":"..."}}`, the only query taken here. */
function wantedItem(q: string | null): string {
    let query: { where?: { itemId?: unknown } } | null = null;
    try {
        query = JSON.parse(q ?? "");
    } catch {
        // Refused below.
    }
    const itemId = text(query?.where?.itemId, "Item ID");
    if (JSON.stringify(query) !== JSON.stringify({ where: { itemId } }))
        fail(422, "INVALID_INPUT", "Name one item, and nothing else.");
    return itemId;
}

const answer = (body: unknown, status: number) =>
    Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

export {
    handler as DELETE,
    handler as GET,
    handler as PATCH,
    handler as POST,
    handler as PUT,
};
