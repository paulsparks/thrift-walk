import { NextResponse } from "next/server";

import type { db } from "@/lib/db";
import { MarketError } from "@/lib/market/validation";
import { SCAN_MAX_PER_DAY, SCAN_MAX_UPLOAD_BYTES } from "@/lib/scan-config";

import { totalmem } from "node:os";

/**
 * The checks shared with the market routes (sameOrigin, rate) refuse a request
 * by throwing. This runs one and gives its refusal in the shape the scan
 * routes answer errors in, or null if it passed.
 */
export async function refusal(check: () => unknown) {
    try {
        await check();
        return null;
    } catch (e) {
        if (!(e instanceof MarketError)) throw e;
        return NextResponse.json({ error: e.message }, { status: e.status });
    }
}

// Each scan a member starts leaves a row in MarketRate for a day, which stays
// when the scan is deleted: deleting must not make room for more scans. (The
// cleanup job in lib/market/media.ts removes the rows later.)
const DAY_MS = 86_400_000;
const startedKey = (ownerId: string, scanId: string) =>
    `${ownerId}:scan-started:${scanId}`;
type Rates = Pick<typeof db, "marketRate">;

/** Whether the member has started all the scans they may in 24 hours. */
export async function usedUpDay(client: Rates, ownerId: string) {
    const started = await client.marketRate.count({
        where: {
            key: { startsWith: startedKey(ownerId, "") },
            expiresAt: { gt: new Date() },
        },
    });
    return started >= SCAN_MAX_PER_DAY;
}

export async function countStarted(
    client: Rates,
    ownerId: string,
    scanId: string,
) {
    await client.marketRate.create({
        data: {
            key: startedKey(ownerId, scanId),
            count: 1,
            expiresAt: new Date(Date.now() + DAY_MS),
        },
    });
}

/** For an upload that came to nothing, so never became a scan. */
export async function uncountStarted(
    client: Rates,
    ownerId: string,
    scanId: string,
) {
    await client.marketRate.deleteMany({
        where: { key: startedKey(ownerId, scanId) },
    });
}

/**
 * Upload bytes the whole server takes in at once, given the most memory it may
 * use (WEB_MEMORY in deploy/README.md): it needs some 250 MB for itself, and
 * about three and a half times an upload's size until the photos are saved.
 * That makes one upload of the largest size at 1 GB, two at 2 GB and five at
 * 4 GB. Without a ceiling, as in development, two.
 */
export function uploadBytesAtOnce(ceiling: number, installed = totalmem()) {
    if (!ceiling || ceiling > installed) return 2 * SCAN_MAX_UPLOAD_BYTES;
    const fits = Math.floor((ceiling - 250 * 1024 * 1024) / 3.5);
    return Math.max(SCAN_MAX_UPLOAD_BYTES, fits);
}
export const UPLOAD_BYTES_AT_ONCE = uploadBytesAtOnce(
    process.constrainedMemory(),
);

// Bytes of the uploads being taken in now, by member.
const arriving = new Map<string, number>();

/**
 * Keeps room in memory for an upload of `bytes`, or says who is in the way:
 * the member's own other uploads (together at most one of the largest size),
 * or everyone's together. Call `release` once
 * the upload is saved or refused.
 */
export function uploadRoom(ownerId: string, bytes: number) {
    const mine = arriving.get(ownerId) ?? 0;
    if (mine + bytes > SCAN_MAX_UPLOAD_BYTES) return "own" as const;
    let total = bytes;
    for (const size of arriving.values()) total += size;
    if (total > UPLOAD_BYTES_AT_ONCE) return "all" as const;
    arriving.set(ownerId, mine + bytes);
    return {
        release() {
            const left = (arriving.get(ownerId) ?? 0) - bytes;
            if (left > 0) arriving.set(ownerId, left);
            else arriving.delete(ownerId);
        },
    };
}
