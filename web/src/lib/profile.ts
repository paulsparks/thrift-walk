import type { ClientContract } from "@zenstackhq/orm";

import type { SchemaType } from "~/zenstack/schema";

import {
    countCompletedScans,
    listRecentCompletedScans,
} from "./completed-scans";
import { levelFor } from "./level";
import { scanPreviewExists } from "./scan-storage";
import { getTokenSummary } from "./tokens/summary";

/**
 * Use the session's policy-enforcing client; inventory belongs to owned
 * stores. Token balances have no access policies and are read with the
 * server client, so `userId` must be the signed-in user's own ID.
 */
export async function getProfileData(
    db: ClientContract<SchemaType>,
    userId: string,
) {
    const [user, stores, wishlist, scanCount, recentScans, tokens] =
        await Promise.all([
            db.user.findUniqueOrThrow({
                where: { id: userId },
                select: { name: true, image: true, bio: true },
            }),
            db.store.findMany({
                where: { ownerId: userId },
                orderBy: [{ createdAt: "asc" }, { id: "asc" }],
                select: {
                    id: true,
                    name: true,
                    items: {
                        orderBy: [{ createdAt: "desc" }, { id: "asc" }],
                        select: {
                            id: true,
                            name: true,
                            details: true,
                            priceCents: true,
                            externalUrl: true,
                            imageAssetId: true,
                            scanJobId: true,
                            createdAt: true,
                            placement: { select: { id: true } },
                        },
                    },
                },
            }),
            db.wishlistItem.findMany({
                where: { userId },
                orderBy: [{ createdAt: "desc" }, { id: "asc" }],
                select: {
                    itemId: true,
                    item: {
                        select: {
                            name: true,
                            details: true,
                            priceCents: true,
                            externalUrl: true,
                            imageAssetId: true,
                            scanJobId: true,
                        },
                    },
                },
            }),
            countCompletedScans(db, userId),
            listRecentCompletedScans(db, userId),
            getTokenSummary(userId),
        ]);
    // Scan History: the newest finished scans, each with its model to download.
    const scans = await Promise.all(
        recentScans.map(async ({ id, name, updatedAt }) => ({
            id,
            name,
            completedAt: updatedAt,
            hasPreview: await scanPreviewExists(id),
        })),
    );
    const inventory = stores
        .flatMap((store) =>
            store.items.map((item) => ({
                ...item,
                storeId: store.id,
                storeName: store.name,
            })),
        )
        .sort(
            (a, b) =>
                b.createdAt.getTime() - a.createdAt.getTime() ||
                a.id.localeCompare(b.id),
        );
    return {
        user,
        stores,
        wishlist,
        inventory,
        scanCount,
        scans,
        // Spendable tokens: 0 for someone who has never entered the mall.
        tokenBalance: tokens.balance,
        // From finished scans and every token ever earned, not the balance:
        // spending or losing tokens never lowers a level.
        level: levelFor(scanCount, tokens.lifetimeEarned),
    };
}

export type ProfileData = Awaited<ReturnType<typeof getProfileData>>;
