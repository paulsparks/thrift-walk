import { db } from "@/lib/db";
import { readScanAsset } from "@/lib/scan-storage";

export const runtime = "nodejs";

// Like listing images, models attached to store items are visible to visitors.
// Unlisted scans remain private at /api/scan/[id]/model.
export async function GET(
    req: Request,
    { params }: { params: Promise<{ id: string }> },
) {
    const { id } = await params;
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
    const asset = await readScanAsset(
        id,
        scan.glbPath,
        new URL(req.url).searchParams.get("preview") === "1",
    );
    if (!asset) return new Response("Model unavailable", { status: 404 });
    return new Response(asset.data, {
        headers: {
            "Content-Type": asset.contentType,
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
        },
    });
}
