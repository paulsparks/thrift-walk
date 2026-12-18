import { connection } from "next/server";

import { db } from "@/lib/db";
import { STALL_COUNT, WORLD_ID } from "@/lib/market/validation";
import { shortCache } from "@/lib/short-cache";

// The numbers on the home page. They count across every member, but the
// access policies only let a user read their own stores and scans, so these
// queries use the unscoped server client. Only counts leave this file: no
// IDs, names or emails.

export type HomeStats = {
    /** Stalls in the mall, from STALL_COUNT. */
    stallCount: number;
    /** Stalls a player holds right now. */
    stallsClaimed: number;
    /** Items in members' stores (ownerless legacy items are left out). */
    itemsInStores: number;
    /** Items set out on a table or wall in the mall right now. */
    itemsOnDisplay: number;
    /** Scans that have ever finished, including ones deleted since. */
    scansFinished: number;
    /** Approved accounts. */
    members: number;
};

// Every anonymous visit to the home page would otherwise count whole tables.
const recentStats = shortCache<HomeStats>(30_000, 1);

/**
 * Reads the counts for this request (never at build time), or the ones read
 * in the last 30 seconds. Returns null if the database can't be reached, and
 * the page then leaves the numbers out.
 */
export async function getHomeStats(): Promise<HomeStats | null> {
    await connection();
    try {
        return await recentStats("home", readHomeStats);
    } catch (error) {
        console.error("Home page stats could not be read", error);
        return null;
    }
}

async function readHomeStats(): Promise<HomeStats> {
    const [
        stallsClaimed,
        itemsInStores,
        itemsOnDisplay,
        scansFinished,
        members,
    ] = await Promise.all([
        db.stallClaim.count(),
        db.item.count({ where: { storeId: { not: null } } }),
        db.itemPlacement.count({ where: { worldId: WORLD_ID } }),
        db.scanCompletion.count(),
        db.user.count({ where: { approved: true } }),
    ]);
    return {
        stallCount: STALL_COUNT,
        stallsClaimed: Math.min(stallsClaimed, STALL_COUNT),
        itemsInStores,
        itemsOnDisplay,
        scansFinished,
        members,
    };
}
