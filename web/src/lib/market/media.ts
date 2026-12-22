import sharp from "sharp";

import { db } from "@/lib/db";
import { fileResponse } from "@/lib/file-response";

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
export async function upload(req: Request, ownerId: string) {
    const recent = await db.imageAsset.count({
        where: { ownerId, createdAt: { gt: new Date(Date.now() - 86400000) } },
    });
    if (recent >= DAILY_UPLOAD_LIMIT)
        fail(
            429,
            "UPLOAD_LIMIT",
            `You can upload ${DAILY_UPLOAD_LIMIT} images in 24 hours. Try again later.`,
        );
    const bytes = await boundedBody(req, 10 * 1024 * 1024 + 65536);
    let data: FormData;
    try {
        data = await new Response(new Uint8Array(bytes), {
            headers: { "content-type": req.headers.get("content-type") || "" },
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
    let normalized: Buffer;
    let width: number;
    let height: number;
    try {
        const image = sharp(Buffer.from(await file.arrayBuffer()), {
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
        const result = await image
            .rotate()
            .webp({ quality: 85 })
            .toBuffer({ resolveWithObject: true });
        normalized = result.data;
        if (normalized.length > 10 * 1024 * 1024)
            throw new Error("Normalized image exceeds size limit");
        width = result.info.width;
        height = result.info.height;
    } catch {
        return fail(
            422,
            "INVALID_IMAGE",
            "Use a valid, still JPEG, PNG, or WebP, at most 4096 pixels per side.",
        );
    }
    const id = randomUUID();
    await mkdir(root(), { recursive: true });
    try {
        await writeFile(pathOf(id, "full"), normalized, { flag: "wx" });
        if (Math.max(width, height) > FRAME_PIXELS)
            await writeFile(
                pathOf(id, "frame"),
                await sharp(normalized)
                    .resize(FRAME_PIXELS, FRAME_PIXELS, { fit: "inside" })
                    // Looks as good as the full one shrunk by the game.
                    .webp({ quality: 90 })
                    .toBuffer(),
                { flag: "wx" },
            );
        await writeFile(
            pathOf(id, "thumb"),
            await sharp(normalized)
                .resize(256, 256, { fit: "inside", withoutEnlargement: true })
                .webp()
                .toBuffer(),
            { flag: "wx" },
        );
        await db.imageAsset.create({
            data: {
                id,
                ownerId,
                storageKey: id,
                mediaType: "image/webp",
                width,
                height,
                size: normalized.length,
            },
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
    await db.$transaction(async (tx) => {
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
            .forUpdate("ImageAsset")
            .skipLocked()
            .execute();
        if (candidates.length)
            await tx.imageAsset.deleteMany({
                where: {
                    id: { in: candidates.map(({ id }) => id) },
                    items: { none: {} },
                },
            });
    });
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
