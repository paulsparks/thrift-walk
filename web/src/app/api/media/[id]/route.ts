import { media } from "@/lib/market/media";
import { MarketError } from "@/lib/market/validation";

export const runtime = "nodejs";
export async function GET(
    req: Request,
    ctx: { params: Promise<{ id: string }> },
) {
    try {
        const query = new URL(req.url).searchParams;
        return await media(
            req,
            (await ctx.params).id,
            query.get("thumb") === "1"
                ? "thumb"
                : query.get("frame") === "1"
                  ? "frame"
                  : "full",
        );
    } catch (e) {
        // The game never asks again after a 404, so only a picture that is
        // really not there may get one.
        if (
            (e instanceof MarketError && e.status === 404) ||
            (e as NodeJS.ErrnoException).code === "ENOENT"
        )
            return new Response("Image unavailable", { status: 404 });
        console.error("Could not send an image", e);
        return new Response("Image unavailable", { status: 503 });
    }
}
