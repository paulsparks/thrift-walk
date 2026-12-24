import { type NextRequest, NextResponse } from "next/server";

import { auth } from "@/lib/auth";
import { db } from "@/lib/db";
import { rate } from "@/lib/market/procedures";
import { sameOrigin } from "@/lib/market/validation";
import { multipartLimit } from "@/lib/multipart-limit";
import { redis } from "@/lib/redis";
import {
    SCAN_ACTIVE_STATUSES,
    SCAN_MAX_ACTIVE_PER_USER,
    SCAN_MAX_PER_DAY,
    SCAN_MAX_PHOTO_BYTES,
    SCAN_MAX_PHOTOS,
    SCAN_MAX_QUEUED_TOTAL,
    SCAN_MAX_STORED_PER_USER,
    SCAN_MAX_UPLOAD_BYTES,
    SCAN_MAX_UPLOADS_PER_MINUTE,
    SCAN_MIN_PHOTOS,
    SCAN_QUEUE,
    scanName,
} from "@/lib/scan-config";
import { expireScans } from "@/lib/scan-lifecycle";
import {
    countStarted,
    refusal,
    uncountStarted,
    uploadRoom,
    usedUpDay,
} from "@/lib/scan-request";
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
const tooManyToday = () =>
    error(
        `You can start ${SCAN_MAX_PER_DAY} scans in 24 hours. Try again later.`,
        429,
    );
const stillUploading = () =>
    error(
        "Your last photos are still uploading. Wait for them to finish and try again.",
        429,
    );
const tooManyUploading = () =>
    error(
        "Many scans are being uploaded right now. Try again in a minute.",
        503,
    );
const unreadable = () => error("Could not read the upload.", 400);
const wrongPhotoCount = () =>
    error(
        `Upload between ${SCAN_MIN_PHOTOS} and ${SCAN_MAX_PHOTOS} photos.`,
        400,
    );
const canceledDuringUpload = () =>
    error("This scan was canceled or deleted during upload.", 409);
const tooLarge = () =>
    error(
        `Upload at most ${SCAN_MAX_PHOTOS} photos of up to ${SCAN_MAX_PHOTO_BYTES / 1024 / 1024} MB each.`,
        413,
    );
// proxy.ts also refuses accounts that are not approved, but these routes do
// not rely on it.
const approvalRequired = () => error("Account approval required.", 403);

/**
 * The request with its body checked as it arrives: reading the form fails if
 * the body is over `limit` bytes or if `fits`, which sees every chunk, says no
 * to one. `state.refused` says which.
 *
 * A refused body is still taken in to its end, and thrown away. The proxy
 * shares its connections to this server between all visitors, and one with
 * the rest of a body stuck in it makes the next visitor wait, or fail.
 */
function checkedBody(
    req: Request,
    limit: number,
    fits: (chunk: Uint8Array) => boolean,
) {
    const state: { refused?: "size" | "parts" } = {};
    let size = 0;
    const body = req.body?.pipeThrough(
        new TransformStream<Uint8Array, Uint8Array>({
            transform(chunk, controller) {
                if (state.refused) return;
                size += chunk.byteLength;
                if (size > limit) state.refused = "size";
                else if (!fits(chunk)) state.refused = "parts";
                else controller.enqueue(chunk);
            },
            flush(controller) {
                if (state.refused)
                    controller.error(new Error("Upload refused"));
            },
        }),
    );
    const request = new Request(req.url, {
        method: req.method,
        headers: req.headers,
        body,
        duplex: "half",
    } as RequestInit);
    return { request, state };
}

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
    if (!session.user.approved) return approvalRequired();

    await expireScans(session.user.id);
    const rows = await db.scanJob.findMany({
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
            imagePaths: true,
        },
    });
    // A Pending job without photos is an upload still being received (POST
    // below): the uploader's own page shows it, and it gets its name only
    // once its photos are saved.
    const scans = rows
        .filter(
            ({ status, imagePaths }) =>
                status !== "Pending" || Boolean(imagePaths?.length),
        )
        .map(({ imagePaths: _, ...scan }) => scan);

    return NextResponse.json({ scans });
}

/**
 * Accepts a multipart upload (`name` + several `photos`), stores the photos,
 * creates a ScanJob and queues it for the Python worker.
 */
export async function POST(req: NextRequest) {
    const foreign = await refusal(() => sameOrigin(req));
    if (foreign) return foreign;
    const session = await auth.api.getSession({ headers: req.headers });
    if (!session) return error("Unauthorized", 401);
    if (!session.user.approved) return approvalRequired();
    if (process.env.SCAN_BACKEND === "disabled")
        return error("Scan uploads are disabled on this server.", 503);
    const ownerId = session.user.id;
    const tooOften = await refusal(() =>
        rate(db, `${ownerId}:scan-upload`, SCAN_MAX_UPLOADS_PER_MINUTE),
    );
    if (tooOften) return tooOften;

    await expireScans(ownerId);
    const rejected = await admissionError(ownerId);
    if (rejected) return rejected;

    // An upload that says it is too big is refused before any of it is read.
    // One that does not say (browsers always do) may be as big as allowed.
    const bytes =
        Number(req.headers.get("content-length")) || SCAN_MAX_UPLOAD_BYTES;
    if (bytes > SCAN_MAX_UPLOAD_BYTES) return tooLarge();
    // The photos and the name.
    const fits = multipartLimit(
        req.headers.get("content-type"),
        SCAN_MAX_PHOTOS + 1,
    );
    if (!fits) return unreadable();

    const room = uploadRoom(ownerId, bytes);
    if (room === "own") return stillUploading();
    if (room === "all") return tooManyUploading();
    try {
        return await receive(req, ownerId, bytes, fits);
    } finally {
        room.release();
    }
}

/** Takes in an upload of at most `bytes` that passed the checks above. */
async function receive(
    req: NextRequest,
    ownerId: string,
    bytes: number,
    fits: (chunk: Uint8Array) => boolean,
) {
    // Take the upload's place before reading it: the job is created now, and
    // counts towards the limits while its photos arrive. So a member's
    // uploads at the same moment hold at most SCAN_MAX_ACTIVE_PER_USER
    // bodies in memory, however many they send. (Its name and photos are
    // filled in once the body has been read; until then GET leaves it out.)
    // Plain `db` (no policy plugin): scan jobs are written only by the server
    // and the worker, never by clients through /api/model.
    //
    // Two uploads can pass the early check at the same moment, so the
    // member's uploads take turns here (a lock for this member that ends
    // with the transaction): each counts again and creates its job only if
    // the member is still within the limits. Exactly as many get through as
    // there are places, now and in the day's allowance.
    const admitted = await db.$transaction(async (tx) => {
        await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${`scan-admission:${ownerId}`}))`;
        const [activeNow, storedNow] = await Promise.all([
            tx.scanJob.count({
                where: { ownerId, status: { in: SCAN_ACTIVE_STATUSES } },
            }),
            tx.scanJob.count({ where: { ownerId } }),
        ]);
        if (activeNow >= SCAN_MAX_ACTIVE_PER_USER) return "active" as const;
        if (storedNow >= SCAN_MAX_STORED_PER_USER) return "stored" as const;
        if (await usedUpDay(tx, ownerId)) return "day" as const;
        const created = await tx.scanJob.create({
            data: { name: scanName(undefined), ownerId },
        });
        await countStarted(tx, ownerId, created.id);
        return created;
    });
    if (admitted === "active") return tooManyActive();
    if (admitted === "stored") return tooManyStored();
    if (admitted === "day") return tooManyToday();
    const job = admitted;
    // An upload that becomes no scan does not use up the day's allowance.
    const uncount = () =>
        uncountStarted(db, ownerId, job.id).catch(() => undefined);
    const drop = async () => {
        await db.scanJob
            .delete({ where: { id: job.id } })
            .catch(() => undefined);
        await uncount();
    };

    const upload = checkedBody(req, bytes, fits);
    let form: FormData;
    try {
        form = await upload.request.formData();
    } catch {
        await drop();
        if (upload.state.refused === "size") return tooLarge();
        if (upload.state.refused === "parts") return wrongPhotoCount();
        return unreadable();
    }

    const name = scanName(form.get("name"));
    const photos = form
        .getAll("photos")
        .filter((value): value is File => value instanceof File);

    if (photos.length < SCAN_MIN_PHOTOS || photos.length > SCAN_MAX_PHOTOS) {
        await drop();
        return wrongPhotoCount();
    }

    const extensions: string[] = [];
    for (const photo of photos) {
        const extension = photoExtension(photo);
        if (!extension) {
            await drop();
            return error(`${photo.name} is not a JPG, PNG or HEIC image.`, 400);
        }
        if (photo.size > SCAN_MAX_PHOTO_BYTES) {
            await drop();
            return error(
                `${photo.name} is larger than ${SCAN_MAX_PHOTO_BYTES / 1024 / 1024} MB.`,
                400,
            );
        }
        extensions.push(extension);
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
            data: { name, imagePaths },
        });
        if (!attached.count) {
            await removeScanFiles(job.id);
            await uncount();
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
        if (current === null || (current && current.status !== "Pending")) {
            await uncount();
            return canceledDuringUpload();
        }
        console.error("Scan upload failed", err);
        // Don't leave a job that will never be picked up.
        await drop();
        return error("Could not save the upload. Please try again.", 500);
    }

    return NextResponse.json({ id: job.id }, { status: 201 });
}
