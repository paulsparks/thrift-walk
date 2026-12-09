import { db } from "@/lib/db";

// The failures this file writes. Each one moves the job's updatedAt, so they
// must not be read back as the worker having done something. (The dispatcher
// words two of them the same way; a live one also claims and advances jobs.)
const EXPIRED =
    "Cloud scan expired before a complete model was received. Please try a new scan.";
const NEVER_STARTED =
    "The scanner did not start within 3 minutes. Please try a new scan.";
const STOPPED = "The scanner stopped responding. Please try a new scan.";

/** A stopped dispatcher must not leave scans active indefinitely. */
export async function expireScans(ownerId: string) {
    const now = Date.now();
    const active = await db.scanJob.findMany({
        where: { ownerId, status: "Processing" },
        select: { id: true },
    });
    const dispatches = active.length
        ? await db.scanRunpodDispatch.findMany({
              where: {
                  jobId: { in: active.map((job) => job.id) },
                  OR: [
                      { createdAt: { lt: new Date(now - 3 * 60_000) } },
                      { expiresAt: { lt: new Date(now - 60_000) } },
                  ],
              },
              select: { jobId: true, expiresAt: true },
          })
        : [];
    const expired = dispatches.filter(
        (d) => d.expiresAt.getTime() + 60_000 < now,
    );
    if (expired.length)
        await db.scanJob.updateMany({
            where: {
                ownerId,
                status: "Processing",
                id: { in: expired.map((d) => d.jobId) },
            },
            data: {
                status: "Failed",
                error: EXPIRED,
            },
        });
    if (dispatches.length)
        await db.scanJob.updateMany({
            where: {
                ownerId,
                status: "Processing",
                progress: { lte: 1 },
                id: { in: dispatches.map((d) => d.jobId) },
            },
            data: {
                status: "Failed",
                error: NEVER_STARTED,
            },
        });
    // Not owner-scoped: other users' stuck jobs count toward the global
    // SCAN_MAX_QUEUED_TOTAL admission limit and must not block everyone.
    const stale = new Date(now - 61 * 60_000);
    const stopped = {
        status: "Failed" as const,
        error: STOPPED,
    };
    // The worker refreshes updatedAt as a Processing job advances.
    await db.scanJob.updateMany({
        where: { status: "Processing", updatedAt: { lt: stale } },
        data: stopped,
    });
    // A Pending job's updatedAt does not move while it waits its turn, so a
    // long wait behind a busy worker is not a failure. Only expire waiting
    // jobs when the worker has not claimed, advanced, finished or failed
    // anything in that time. Both backends stop a scan after 5 minutes, so a
    // live worker always touches some job well within this window.
    // A job failed from here says nothing about the worker, or one stalled job
    // would keep every waiting job alive for another hour.
    const workerActive = await db.scanJob.findFirst({
        where: {
            updatedAt: { gte: stale },
            OR: [
                { status: { in: ["Processing", "Completed"] } },
                {
                    status: "Failed",
                    error: { notIn: [EXPIRED, NEVER_STARTED, STOPPED] },
                },
            ],
        },
        select: { id: true },
    });
    if (!workerActive) {
        await db.scanJob.updateMany({
            where: { status: "Pending", updatedAt: { lt: stale } },
            data: stopped,
        });
    }
}
