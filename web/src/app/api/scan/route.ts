import { type NextRequest, NextResponse } from "next/server";

import { auth } from "@/lib/auth";
import { db } from "@/lib/db";
import { redis } from "@/lib/redis";
import {
    SCAN_ACTIVE_STATUSES,
    SCAN_MAX_ACTIVE_PER_USER,
    SCAN_MAX_NAME_LENGTH,
    SCAN_MAX_PHOTO_BYTES,
    SCAN_MAX_PHOTOS,
    SCAN_MAX_QUEUED_TOTAL,
    SCAN_MAX_STORED_PER_USER,
    SCAN_MIN_PHOTOS,
    SCAN_QUEUE,
} from "@/lib/scan-config";
import { expireScans } from "@/lib/scan-lifecycle";
import { removeScanFiles, resolveScanPath } from "@/lib/scan-storage";

import { mkdir, writeFile } from "node:fs/promises";

export const runtime = "nodejs";

const MIME_EXTENSIONS: Record<string, string> = {
    "image/jpeg": "jpg",
    "image/png": "png",
    "image/heic": "heic",
    "image/heif": "heif",
};
const NAME_EXTENSIONS = new Set(["jpg", "jpeg", "png", "heic", "heif"]);

/**
 * Browsers often report HEIC files as "" or application/octet-stream, so fall
 * back to the file name's extension when the MIME type isn't recognised.
 */
function photoExtension(file: File): string | undefined {
    const fromType = MIME_EXTENSIONS[file.type];
    if (fromType) return fromType;

    const fromName = file.name.split(".").pop()?.toLowerCase();
    if (!fromName || !NAME_EXTENSIONS.has(fromName)) return undefined;
    return fromName === "jpeg" ? "jpg" : fromName;
}

function error(message: string, status: number) {
    return NextResponse.json({ error: message }, { status });
}

const tooManyActive = () =>
    error(
        `You already have ${SCAN_MAX_ACTIVE_PER_USER} scans in progress. Wait for one to finish.`,
        429,
    );
const tooManyStored = () =>
    error(
        `You can keep ${SCAN_MAX_STORED_PER_USER} scans. Delete some to add more.`,
        409,
    );
const canceledDuringUpload = () =>
    error("This scan was canceled or deleted during upload.", 409);

/**
 * Cheap checks that run before the upload body is read, so a rejected request
 * never costs memory, disk or worker time. Returns an error response, or null
 * if the user may submit another scan.
 */
async function admissionError(ownerId: string) {
    const [active, queued, stored] = await Promise.all([
        db.scanJob.count({
            where: { ownerId, status: { in: SCAN_ACTIVE_STATUSES } },
        }),
        db.scanJob.count({ where: { status: { in: SCAN_ACTIVE_STATUSES } } }),
        db.scanJob.count({ where: { ownerId } }),
    ]);

    if (active >= SCAN_MAX_ACTIVE_PER_USER) return tooManyActive();
    if (queued >= SCAN_MAX_QUEUED_TOTAL) {
        return error("The scanner is busy right now. Try again soon.", 503);
    }
    if (stored >= SCAN_MAX_STORED_PER_USER) return tooManyStored();
    return null;
}

/** Lists the signed-in user's most recent scans (polled by the scan list). */
export async function GET(req: NextRequest) {
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session) return error("Unauthorized", 401);

    await expireScans(session.user.id);
    const scans = await db.scanJob.findMany({
        where: { ownerId: session.user.id },
        orderBy: { createdAt: "desc" },
        take: SCAN_MAX_STORED_PER_USER,
        select: {
            id: true,
            name: true,
            status: true,
            progress: true,
            error: true,
            createdAt: true,
        },
    });

    return NextResponse.json({ scans });
}

/**
 * Accepts a multipart upload (`name` + several `photos`), stores the photos,
 * creates a ScanJob and queues it for the Python worker.
 */
export async function POST(req: NextRequest) {
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session) return error("Unauthorized", 401);
    if (process.env.SCAN_BACKEND === "disabled")
        return error("Scan uploads are disabled on this server.", 503);
    const ownerId = session.user.id;

    await expireScans(ownerId);
    const rejected = await admissionError(ownerId);
    if (rejected) return rejected;

    let form: FormData;
    try {
        form = await req.formData();
    } catch {
        return error("Could not read the upload.", 400);
    }

    const name =
        String(form.get("name") ?? "")
            .trim()
            .slice(0, SCAN_MAX_NAME_LENGTH) || "Untitled item";
    const photos = form
        .getAll("photos")
        .filter((value): value is File => value instanceof File);

    if (photos.length < SCAN_MIN_PHOTOS || photos.length > SCAN_MAX_PHOTOS) {
        return error(
            `Upload between ${SCAN_MIN_PHOTOS} and ${SCAN_MAX_PHOTOS} photos.`,
            400,
        );
    }

    const extensions: string[] = [];
    for (const photo of photos) {
        const extension = photoExtension(photo);
        if (!extension) {
            return error(`${photo.name} is not a JPG, PNG or HEIC image.`, 400);
        }
        if (photo.size > SCAN_MAX_PHOTO_BYTES) {
            return error(
                `${photo.name} is larger than ${SCAN_MAX_PHOTO_BYTES / 1024 / 1024} MB.`,
                400,
            );
        }
        extensions.push(extension);
    }

    // Plain `db` (no policy plugin): scan jobs are written only by the server
    // and the worker, never by clients through /api/model.
    const job = await db.scanJob.create({
        data: { name, ownerId },
    });

    // Two uploads can pass the early check at the same moment. Count again now
    // that this job exists, and back out (before saving any photo) if the user
    // went over. At worst both back out; neither can slip past the limit.
    const [activeNow, storedNow] = await Promise.all([
        db.scanJob.count({
            where: { ownerId, status: { in: SCAN_ACTIVE_STATUSES } },
        }),
        db.scanJob.count({ where: { ownerId } }),
    ]);
    if (
        activeNow > SCAN_MAX_ACTIVE_PER_USER ||
        storedNow > SCAN_MAX_STORED_PER_USER
    ) {
        await db.scanJob
            .delete({ where: { id: job.id } })
            .catch(() => undefined);
        return activeNow > SCAN_MAX_ACTIVE_PER_USER
            ? tooManyActive()
            : tooManyStored();
    }

    try {
        const imagePaths = extensions.map(
            (extension, i) =>
                `${job.id}/${String(i + 1).padStart(2, "0")}.${extension}`,
        );

        await mkdir(resolveScanPath(job.id), { recursive: true });
        // One at a time so we never hold every photo in memory at once.
        for (const [i, photo] of photos.entries()) {
            await writeFile(
                resolveScanPath(imagePaths[i]),
                Buffer.from(await photo.arrayBuffer()),
            );
        }

        const attached = await db.scanJob.updateMany({
            where: { id: job.id, status: "Pending" },
            data: { imagePaths },
        });
        if (!attached.count) {
            await removeScanFiles(job.id);
            return canceledDuringUpload();
        }
        // Runpod's CPU dispatcher reads durable Pending rows directly.
        if (process.env.SCAN_BACKEND !== "runpod") {
            await redis.lpush(SCAN_QUEUE, JSON.stringify({ jobId: job.id }));
        }
    } catch (err) {
        await removeScanFiles(job.id);
        // Canceling removes the scan folder, which makes the next photo write
        // fail. That is not an upload error: keep the Cancelled row.
        const current = await db.scanJob
            .findUnique({ where: { id: job.id }, select: { status: true } })
            .catch(() => undefined);
        if (current === null || (current && current.status !== "Pending"))
            return canceledDuringUpload();
        console.error("Scan upload failed", err);
        // Don't leave a job that will never be picked up.
        await db.scanJob
            .delete({ where: { id: job.id } })
            .catch(() => undefined);
        return error("Could not save the upload. Please try again.", 500);
    }

    return NextResponse.json({ id: job.id }, { status: 201 });
}
