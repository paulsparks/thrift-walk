import { type NextRequest, NextResponse } from "next/server";

import { auth } from "@/lib/auth";
import { db } from "@/lib/db";
import { validId } from "@/lib/market/validation";
import { scanAssetResponse } from "@/lib/scan-storage";

export const runtime = "nodejs";

/** Streams a finished scan's .glb to its owner (web preview, game client). */
export async function GET(
    req: NextRequest,
    { params }: { params: Promise<{ id: string }> },
) {
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session) {
        return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    }

    const { id } = await params;
    if (!validId(id)) {
        return NextResponse.json({ error: "Not found" }, { status: 404 });
    }
    const job = await db.scanJob.findFirst({
        where: { id, ownerId: session.user.id, status: "Completed" },
        select: { name: true, glbPath: true },
    });

    if (!job?.glbPath) {
        return NextResponse.json({ error: "Not found" }, { status: 404 });
    }

    const preview = req.nextUrl.searchParams.get("preview") === "1";
    const filename = `${job.name.replace(/[^\w.-]+/g, "_") || "model"}.glb`;
    const response = await scanAssetResponse(req, id, job.glbPath, preview, {
        "Content-Disposition": `inline; filename="${preview ? "preview.png" : filename}"`,
    });
    return (
        response ?? NextResponse.json({ error: "Not found" }, { status: 404 })
    );
}
