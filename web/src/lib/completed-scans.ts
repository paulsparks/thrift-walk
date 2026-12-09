import type { ClientContract } from "@zenstackhq/orm";

import type { SchemaType } from "~/zenstack/schema";

/** A user's finished 3D scans. Failed, cancelled and running jobs don't count. */
export function completedScansWhere(userId: string) {
    return { ownerId: userId, status: "Completed" } as const;
}

/**
 * How many finished 3D scans a user has now. Deleted scans are gone from the
 * table, so they stop counting (countLifetimeCompletedScans keeps them).
 *
 * Pass the session's policy-enforcing client: it can only read the signed-in
 * user's own scan jobs, so for anyone else this returns 0 rather than leaking.
 */
export function countCompletedScans(
    db: ClientContract<SchemaType>,
    userId: string,
) {
    return db.scanJob.count({ where: completedScansWhere(userId) });
}

/**
 * How many 3D scans a user has ever finished, including ones they have since
 * deleted. This is what a level is worked out from, so it never goes down.
 *
 * The database keeps the record: a trigger on scan_job adds a ScanCompletion
 * row the first time a scan becomes Completed, whoever marks it, and nothing
 * removes one.
 *
 * Pass the session's policy-enforcing client, as for countCompletedScans.
 */
export function countLifetimeCompletedScans(
    db: ClientContract<SchemaType>,
    userId: string,
) {
    return db.scanCompletion.count({ where: { userId } });
}

/** How many scans the profile's Scan History tab lists. */
export const SCAN_HISTORY_LIMIT = 15;

/**
 * A user's most recently finished scans, newest first, for Scan History.
 *
 * `updatedAt` is when the scan finished: the worker stamps it as it marks the
 * job Completed, and nothing moves it afterwards.
 *
 * Pass the session's policy-enforcing client, as for countCompletedScans.
 */
export function listRecentCompletedScans(
    db: ClientContract<SchemaType>,
    userId: string,
) {
    return db.scanJob.findMany({
        where: completedScansWhere(userId),
        orderBy: [{ updatedAt: "desc" }, { id: "asc" }],
        take: SCAN_HISTORY_LIMIT,
        select: { id: true, name: true, updatedAt: true },
    });
}
