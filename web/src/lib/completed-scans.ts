import type { ClientContract } from "@zenstackhq/orm";

import type { SchemaType } from "~/zenstack/schema";

/** A user's finished 3D scans. Failed, cancelled and running jobs don't count. */
export function completedScansWhere(userId: string) {
    return { ownerId: userId, status: "Completed" } as const;
}

/**
 * How many finished 3D scans a user has. Deleted scans are gone from the
 * table, so they stop counting.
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
