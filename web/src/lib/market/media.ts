import sharp from "sharp";

import { db } from "@/lib/db";
import { fileResponse } from "@/lib/file-response";
import { multipartLimit } from "@/lib/multipart-limit";

import { boundedBody, fail } from "./validation";
import { randomUUID } from "node:crypto";
import { mkdir, readdir, stat, unlink, writeFile } from "node:fs/promises";
import path from "node:path";

const root = () => path.resolve(process.env.MEDIA_ROOT || ".media");
// The most images one account may upload in 24 hours. Each save that picks a
// new picture uploads one, so this is far above what a seller needs; it bounds
// the disk one account can fill (up to 10 MB an image).
export const DAILY_UPLOAD_LIMIT = 200;
// An upload is kept as <id>.webp, with smaller copies beside it: one for lists,
// and one for the game's picture frames if the upload is bigger than that.
const COPIES = { full: "", frame: ".frame", thumb: ".thumb" };
type Copy = keyof typeof COPIES;
const pathOf = (id: string, copy: Copy) =>
    path.join(root(), `${id}${COPIES[copy]}.webp`);
// Longest side of the game's copy. The game shows nothing bigger
// (MAX_TEXTURE_SIZE in game/scripts/store/market.gd), and shrinking a photo in
// the browser holds the game up for a tenth of a second or more.
const FRAME_PIXELS = 1024;
const THUMB_PIXELS = 256;
// Uploads one account may have under way. The site sends one at a time; each
// holds up to 10 MB until it is done, and may take minutes to arrive.
export const UPLOADS_AT_ONCE = 2;
const underWay = new Map<string, number>();
// Pictures the whole server works on at once; the rest wait their turn. They
// are processed on the same four threads that read files and check passwords
// (Node's pool), so more at once makes every visitor wait.
const PICTURES_AT_ONCE = 2;
let processing = 0;
const waiting: (() => void)[] = [];
async function inTurn<T>(work: () => Promise<T>): Promise<T> {
    if (processing < PICTURES_AT_ONCE) processing++;
    // Whoever finishes hands over their place, so the count stays the same.
    else await new Promise<void>((go) => waiting.push(go));
    try {
        return await work();
    } finally {
        const next = waiting.shift();
        if (next) next();
        else processing--;
    }
}
async function checkDailyLimit(
    client: Pick<typeof db, "imageAsset">,
    ownerId: string,
) {
    const recent = await client.imageAsset.count({
        where: { ownerId, createdAt: { gt: new Date(Date.now() - 86400000) } },
    });
    if (recent >= DAILY_UPLOAD_LIMIT)
        fail(
            429,
            "UPLOAD_LIMIT",
            `You can upload ${DAILY_UPLOAD_LIMIT} images in 24 hours. Try again later.`,
        );
}
export async function upload(req: Request, ownerId: string) {
    const mine = underWay.get(ownerId) ?? 0;
    if (mine >= UPLOADS_AT_ONCE)
        fail(
            429,
            "UPLOADS_BUSY",
            "Your last pictures are still uploading. Wait a moment and try again.",
        );
    underWay.set(ownerId, mine + 1);
    try {
        return await store(await receive(req, ownerId), ownerId);
    } finally {
        const left = (underWay.get(ownerId) ?? 1) - 1;
        if (left) underWay.set(ownerId, left);
        else underWay.delete(ownerId);
    }
}
/** The picture in an upload form, as it was sent. */
async function receive(req: Request, ownerId: string): Promise<Buffer> {
    // Checked again once the picture is ready (store): others may be on their
    // way at the same time. This saves reading one that is refused anyway.
    await checkDailyLimit(db, ownerId);
    const type = req.headers.get("content-type") || "";
    const fits = multipartLimit(type, 1);
    if (!fits) fail(422, "INVALID_IMAGE", "Choose a valid image upload.");
    const bytes = await boundedBody(req, 10 * 1024 * 1024 + 65536, fits);
    let data: FormData;
    try {
        data = await new Response(new Uint8Array(bytes), {
            headers: { "content-type": type },
        }).formData();
    } catch {
        return fail(422, "INVALID_IMAGE", "Choose a valid image upload.");
    }
    const file = data.get("image");
    if (!(file instanceof File) || file.size > 10 * 1024 * 1024)
        fail(
            422,
            "INVALID_IMAGE",
            "Choose a JPEG, PNG, or WebP image up to 10 MB.",
        );
    return Buffer.from(await file.arrayBuffer());
}
/** The upload as WebP. Refuses anything but a still picture of a fair size. */
async function normalize(sent: Buffer) {
    try {
        const image = sharp(sent, {
            limitInputPixels: 4096 * 4096,
            failOn: "warning",
        });
        const metadata = await image.metadata();
        if (
            !["jpeg", "png", "webp"].includes(metadata.format || "") ||
            !metadata.width ||
            !metadata.height ||
            metadata.width > 4096 ||
            metadata.height > 4096 ||
            (metadata.pages || 1) > 1
        )
            throw new Error("Unsupported image");
        const { data, info } = await image
            .rotate()
            .webp({ quality: 85 })
            .toBuffer({ resolveWithObject: true });
        if (data.length > 10 * 1024 * 1024)
            throw new Error("Normalized image exceeds size limit");
        return { full: data, width: info.width, height: info.height };
    } catch {
        return fail(
            422,
            "INVALID_IMAGE",
            "Use a valid, still JPEG, PNG, or WebP, at most 4096 pixels per side.",
        );
    }
}
type Normalized = Awaited<ReturnType<typeof normalize>>;
/**
 * The picture made to fit a square of `pixels`. A very long, thin one stays at
 * least 2 pixels wide: the game cannot halve a picture of 1 pixel (it froze on
 * one), and a line that thin would hardly show anyway.
 */
function shrunk({ full, width, height }: Normalized, pixels: number) {
    const scale = Math.min(1, pixels / Math.max(width, height));
    const side = (length: number) => Math.max(2, Math.round(length * scale));
    return sharp(full).resize(side(width), side(height), { fit: "fill" });
}
async function store(sent: Buffer, ownerId: string) {
    const { width, height, ...copies } = await inTurn(async () => {
        const picture = await normalize(sent);
        const large = Math.max(picture.width, picture.height) > FRAME_PIXELS;
        return {
            ...picture,
            frame: large
                ? await shrunk(picture, FRAME_PIXELS)
                      // Looks as good as the full one shrunk by the game.
                      .webp({ quality: 90 })
                      .toBuffer()
                : null,
            thumb: await shrunk(picture, THUMB_PIXELS).webp().toBuffer(),
        };
    });
    const id = randomUUID();
    await mkdir(root(), { recursive: true });
    try {
        for (const copy of Object.keys(COPIES) as Copy[]) {
            const bytes = copies[copy];
            if (bytes) await writeFile(pathOf(id, copy), bytes, { flag: "wx" });
        }
        await db.$transaction(async (tx) => {
            // One at a time for each account, so that uploads finishing
            // together cannot all count the same free place.
            await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${`image-upload:${ownerId}`}))`;
            await checkDailyLimit(tx, ownerId);
            await tx.imageAsset.create({
                data: {
                    id,
                    ownerId,
                    storageKey: id,
                    mediaType: "image/webp",
                    width,
                    height,
                    size: copies.full.length,
                },
            });
        });
    } catch (e) {
        await Promise.allSettled(
            (Object.keys(COPIES) as Copy[]).map((copy) =>
                unlink(pathOf(id, copy)),
            ),
        );
        throw e;
    }
    return { id };
}
export async function media(req: Request, id: string, copy: Copy) {
    if (!/^[a-f0-9-]{36}$/.test(id)) fail(404, "NOT_FOUND", "Image not found.");
    // Only images attached to an item are public.
    if (
        !(await db.item.findFirst({
            where: { imageAssetId: id },
            select: { id: true },
        }))
    )
        fail(404, "NOT_FOUND", "Image not found.");
    const answer = (which: Copy) =>
        fileResponse(req, pathOf(id, which), {
            "Content-Type": "image/webp",
            "X-Content-Type-Options": "nosniff",
        });
    if (copy !== "frame") return answer(copy);
    // Small uploads, and those from before frame copies, have only the full one.
    return answer("frame").catch((e: NodeJS.ErrnoException) => {
        if (e.code !== "ENOENT") throw e;
        return answer("full");
    });
}
// Pictures the cleanup job deletes at a time. A statement can name at most
// 65,535 of them, and each batch holds up anyone saving an item with one.
const CLEANUP_BATCH = 1000;
/**
 * The cleanup job: prunes the tables first, then removes unattached images. A
 * file that cannot be removed is passed over, and reported by throwing once
 * everything else is done.
 */
export async function cleanupMedia() {
    const cutoff = new Date(Date.now() - 86400000);
    await db.marketRate.deleteMany({ where: { expiresAt: { lt: cutoff } } });
    // Request IDs are kept so a retry gets the first answer. Retries come
    // within seconds or minutes, so a day-old receipt is no longer needed.
    await db.marketRequest.deleteMany({ where: { createdAt: { lt: cutoff } } });
    // A called-off bet's marker only has to outlast the bet's debit, which
    // reaches the database within seconds of being sent.
    await db.casinoVoidMarker.deleteMany({
        where: { createdAt: { lt: cutoff } },
    });
    // better-auth deletes an expired session only if its cookie comes back.
    await db.session.deleteMany({ where: { expiresAt: { lt: new Date() } } });
    const removeBatch = () =>
        db.$transaction(async (tx) => {
            // Attachment takes a SHARE lock. Skip in-flight saves, then recheck
            // references in a fresh statement while holding the candidate locks.
            const candidates = await tx.$qb
                .selectFrom("ImageAsset")
                .select("ImageAsset.id")
                .where("ImageAsset.createdAt", "<", cutoff.toISOString())
                .where((eb) =>
                    eb.not(
                        eb.exists(
                            eb
                                .selectFrom("Item")
                                .select("Item.id")
                                .whereRef(
                                    "Item.imageAssetId",
                                    "=",
                                    "ImageAsset.id",
                                ),
                        ),
                    ),
                )
                .limit(CLEANUP_BATCH)
                .forUpdate("ImageAsset")
                .skipLocked()
                .execute();
            if (!candidates.length) return 0;
            const { count } = await tx.imageAsset.deleteMany({
                where: {
                    id: { in: candidates.map(({ id }) => id) },
                    items: { none: {} },
                },
            });
            return count;
        });
    // Ends when none are left, or when the only ones left are in use after all.
    while (await removeBatch());
    await mkdir(root(), { recursive: true });
    const failures: unknown[] = [];
    const attempt = <T>(work: Promise<T>) =>
        work.catch((e: NodeJS.ErrnoException) => {
            // Already gone, perhaps to another cleanup.
            if (e.code !== "ENOENT") failures.push(e);
        });
    for (const name of await readdir(root())) {
        if (!/^[a-f0-9-]{36}(\.frame|\.thumb)?\.webp$/.test(name)) continue;
        const file = path.join(root(), name);
        const info = await attempt(stat(file));
        if (!info || Date.now() - info.mtimeMs < 86400000) continue;
        if (
            !(await db.imageAsset.findUnique({
                where: { id: name.slice(0, 36) },
                select: { id: true },
            }))
        )
            await attempt(unlink(file));
    }
    if (failures.length)
        throw new AggregateError(
            failures,
            `${failures.length} image files could not be cleaned up`,
        );
}
