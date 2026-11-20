import { type NextRequest, NextResponse } from "next/server";

import { auth } from "@/lib/auth";
import { db } from "@/lib/db";
import { resolveScanPath } from "@/lib/scan-storage";

import { rm } from "node:fs/promises";

export const runtime = "nodejs";

/** Permanently deletes one of the signed-in user's scans (including active work). */
export async function DELETE(
    req: NextRequest,
    { params }: { params: Promise<{ id: string }> },
) {
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session) {
        return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    }

    const { id } = await params;

    const result = await db.$transaction(async (tx) => {
        // Serialize deletion with item attachment, which holds a SHARE lock.
        const job = await tx.$qb
            .selectFrom("ScanJob")
            .select(["id", "status"])
            .where("id", "=", id)
            .where("ownerId", "=", session.user.id)
            .forUpdate()
            .executeTakeFirst();
        if (!job) return { status: 404, error: "Not found" };
        if (
            await tx.item.findFirst({
                where: { scanJobId: id },
                select: { id: true },
            })
        )
            return {
                status: 409,
                error: "This scan is used by a store item. Change or delete that item first.",
            };
        await tx.scanJob.delete({ where: { id } });
        return null;
    });
    if (result)
        return NextResponse.json(
            { error: result.error },
            { status: result.status },
        );

    // The row is gone, so a leftover folder is only wasted space.
    await rm(resolveScanPath(id), { recursive: true, force: true }).catch(
        (err) => console.error("Could not remove scan files", err),
    );

    return new NextResponse(null, { status: 204 });
}

/** Cancel immediately; the durable dispatch journal drives remote cancellation. */
export async function POST(
    req: NextRequest,
    { params }: { params: Promise<{ id: string }> },
) {
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session)
        return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    const { id } = await params;
    const result = await db.$transaction(async (tx) => {
        const job = await tx.$qb
            .selectFrom("ScanJob")
            .select(["id", "status"])
            .where("id", "=", id)
            .where("ownerId", "=", session.user.id)
            .forUpdate()
            .executeTakeFirst();
        if (!job) return { status: 404, error: "Not found" };
        if (job.status === "Cancelled") return null;
        if (job.status !== "Pending" && job.status !== "Processing")
            return { status: 409, error: "This scan has already finished." };
        await tx.scanJob.update({
            where: { id },
            data: { status: "Cancelled", error: null },
        });
        return null;
    });
    if (result)
        return NextResponse.json(
            { error: result.error },
            { status: result.status },
        );
    return new NextResponse(null, { status: 204 });
}
