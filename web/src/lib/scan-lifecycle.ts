import { db } from "@/lib/db";

/** A stopped dispatcher must not leave scans active indefinitely. */
export async function expireScans(ownerId: string) {
    const now = Date.now();
    const active = await db.scanJob.findMany({
        where: { ownerId, status: "Processing" },
        select: { id: true },
    });
    const dispatches = await db.scanRunpodDispatch.findMany({
        where: {
            jobId: { in: active.map((job) => job.id) },
            OR: [
                { createdAt: { lt: new Date(now - 3 * 60_000) } },
                { expiresAt: { lt: new Date(now - 60_000) } },
            ],
        },
        select: { jobId: true, expiresAt: true },
    });
    const expired = dispatches.filter(
        (d) => d.expiresAt.getTime() + 60_000 < now,
    );
    await db.scanJob.updateMany({
        where: {
            ownerId,
            status: "Processing",
            id: { in: expired.map((d) => d.jobId) },
        },
        data: {
            status: "Failed",
            error: "Cloud scan expired before a complete model was received. Please try a new scan.",
        },
    });
    await db.scanJob.updateMany({
        where: {
            ownerId,
            status: "Processing",
            progress: { lte: 1 },
            id: { in: dispatches.map((d) => d.jobId) },
        },
        data: {
            status: "Failed",
            error: "The scanner did not start within 3 minutes. Please try a new scan.",
        },
    });
    await db.scanJob.updateMany({
        where: {
            ownerId,
            status: { in: ["Pending", "Processing"] },
            updatedAt: { lt: new Date(now - 61 * 60_000) },
        },
        data: {
            status: "Failed",
            error: "The scanner stopped responding. Please try a new scan.",
        },
    });
}
