import type { ClientOptions, TransactionClientContract } from "@zenstackhq/orm";
import { type NextRequest, NextResponse } from "next/server";

import { auth } from "@/lib/auth";
import { db } from "@/lib/db";
import { sameOrigin, validId } from "@/lib/market/validation";
import { isScanActive, type ScanStatus } from "@/lib/scan-config";
import { refusal } from "@/lib/scan-request";
import { removeScanFiles } from "@/lib/scan-storage";
import type { SchemaType } from "~/zenstack/schema";

export const runtime = "nodejs";

const notFound = () =>
    NextResponse.json({ error: "Not found" }, { status: 404 });

type Tx = TransactionClientContract<
    SchemaType,
    ClientOptions<SchemaType>,
    Record<never, never>,
    Record<never, never>
>;

/** Locks one of the owner's scans for the rest of the transaction. */
function lockOwnedScan(tx: Tx, id: string, ownerId: string) {
    return tx.$qb
        .selectFrom("ScanJob")
        .select(["id", "status"])
        .where("id", "=", id)
        .where("ownerId", "=", ownerId)
        .forUpdate()
        .executeTakeFirst();
}

/** Permanently deletes one of the signed-in user's scans (including active work). */
export async function DELETE(
    req: NextRequest,
    { params }: { params: Promise<{ id: string }> },
) {
    const foreign = await refusal(() => sameOrigin(req));
    if (foreign) return foreign;
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session) {
        return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    }

    const { id } = await params;
    if (!validId(id)) return notFound();

    const result = await db.$transaction(async (tx) => {
        // Serialize deletion with item attachment, which holds a SHARE lock.
        const job = await lockOwnedScan(tx, id, session.user.id);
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
    await removeScanFiles(id);

    return new NextResponse(null, { status: 204 });
}

/** Cancel immediately; the durable dispatch journal drives remote cancellation. */
export async function POST(
    req: NextRequest,
    { params }: { params: Promise<{ id: string }> },
) {
    const foreign = await refusal(() => sameOrigin(req));
    if (foreign) return foreign;
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session)
        return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    const { id } = await params;
    if (!validId(id)) return notFound();
    const result = await db.$transaction(async (tx) => {
        const job = await lockOwnedScan(tx, id, session.user.id);
        if (!job) return { status: 404, error: "Not found" };
        if (job.status === "Cancelled") return null;
        if (!isScanActive(job.status as ScanStatus))
            return { status: 409, error: "This scan has already finished." };
        await tx.scanJob.update({
            where: { id },
            data: { status: "Cancelled", error: null, imagePaths: [] },
        });
        return { wasPending: job.status === "Pending" };
    });
    if (result && "error" in result)
        return NextResponse.json(
            { error: result.error },
            { status: result.status },
        );
    // A waiting job's photos are unused, and the local worker skips non-Pending
    // jobs without cleaning up, so free them here. A Processing job's folder is
    // still in use: the local worker or the Runpod dispatcher removes it once
    // it has stopped the work.
    if (result?.wasPending) await removeScanFiles(id);
    return new NextResponse(null, { status: 204 });
}
