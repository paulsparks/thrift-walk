import { db } from "@/lib/db";
import { validId } from "@/lib/market/validation";
import { scanAssetResponse } from "@/lib/scan-storage";

export const runtime = "nodejs";

// Like listing images, models attached to store items are visible to visitors.
// Unlisted scans remain private at /api/scan/[id]/model.
export async function GET(
    req: Request,
    { params }: { params: Promise<{ id: string }> },
) {
    const { id } = await params;
    if (!validId(id)) return new Response("Model unavailable", { status: 404 });
    const scan = await db.scanJob.findFirst({
        where: {
            id,
            status: "Completed",
            items: { some: { storeId: { not: null } } },
        },
        select: { glbPath: true },
    });
    if (!scan?.glbPath)
        return new Response("Model unavailable", { status: 404 });
    const response = await scanAssetResponse(
        req,
        id,
        scan.glbPath,
        new URL(req.url).searchParams.get("preview") === "1",
        { "X-Content-Type-Options": "nosniff" },
    );
    return response ?? new Response("Model unavailable", { status: 404 });
}
