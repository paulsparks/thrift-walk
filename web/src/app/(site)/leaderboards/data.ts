import { db } from "@/lib/db";

// The leaderboards rank across every player, but the access policies only let
// a user read their own scan jobs and wishlist rows. So these queries use the
// unscoped server client and return only what the page shows: a display name
// or item name, and a count. No IDs, emails or other fields leave this file.

const LIMIT = 10;

export type LeaderboardRow = { name: string; count: number };

/** Players with the most finished (Completed) 3D scans. */
export async function topScanners(): Promise<LeaderboardRow[]> {
    const groups = await db.scanJob.groupBy({
        by: ["ownerId"],
        where: { status: "Completed" },
        _count: { _all: true },
        orderBy: [{ _count: { ownerId: "desc" } }, { ownerId: "asc" }],
        take: LIMIT,
    });
    if (groups.length === 0) return [];

    const users = await db.user.findMany({
        where: { id: { in: groups.map((g) => g.ownerId) } },
        select: { id: true, name: true },
    });
    const names = new Map(users.map((u) => [u.id, u.name]));

    return groups.map((g) => ({
        name: names.get(g.ownerId) ?? "Unknown player",
        count: g._count._all,
    }));
}

/** Items saved to the most wishlists. */
export async function mostWishlisted(): Promise<LeaderboardRow[]> {
    const groups = await db.wishlistItem.groupBy({
        by: ["itemId"],
        _count: { _all: true },
        orderBy: [{ _count: { itemId: "desc" } }, { itemId: "asc" }],
        take: LIMIT,
    });
    if (groups.length === 0) return [];

    const items = await db.item.findMany({
        where: { id: { in: groups.map((g) => g.itemId) } },
        select: { id: true, name: true },
    });
    const names = new Map(items.map((i) => [i.id, i.name]));

    return groups.map((g) => ({
        name: names.get(g.itemId) ?? "Unknown item",
        count: g._count._all,
    }));
}
