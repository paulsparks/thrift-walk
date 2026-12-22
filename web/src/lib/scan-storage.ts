import { fileResponse } from "./file-response";
import { access, rm } from "node:fs/promises";
import path from "node:path";

/**
 * Absolute root folder for scan photos and finished models. A relative
 * SCAN_STORAGE_DIR starts at the repository root (the folder above this
 * app's), the same place the worker starts from (storage_root in
 * worker/scan_jobs.py), so both always use the same folder.
 */
export function scanStorageRoot(): string {
    const dir = process.env.SCAN_STORAGE_DIR;
    if (!dir) {
        throw new Error("SCAN_STORAGE_DIR is not set");
    }
    return path.resolve(process.cwd(), "..", dir);
}

/**
 * Turns a path stored in the database (relative to the storage root) into an
 * absolute path, refusing anything that would escape the root.
 */
export function resolveScanPath(relativePath: string): string {
    const root = scanStorageRoot();
    const resolved = path.resolve(root, relativePath);
    if (resolved !== root && !resolved.startsWith(root + path.sep)) {
        throw new Error("Scan path escapes the storage directory");
    }
    return resolved;
}

/**
 * Deletes a scan's folder. Never throws: resolveScanPath can throw
 * synchronously (e.g. unset root), which a `.catch()` on rm() would miss.
 */
export async function removeScanFiles(jobId: string): Promise<void> {
    try {
        await rm(resolveScanPath(jobId), { recursive: true, force: true });
    } catch (err) {
        console.error("Could not remove scan files", err);
    }
}

/**
 * Answers with a finished scan's model, or its preview image when `preview` is
 * set (see fileResponse: check that the caller may see the scan first).
 * Returns null if the file is missing. If it cannot be read, the answer is a
 * 503: the game tries again after that, but never after a 404.
 */
export async function scanAssetResponse(
    req: Request,
    jobId: string,
    glbPath: string,
    preview: boolean,
    headers: Record<string, string>,
): Promise<Response | null> {
    try {
        return await fileResponse(
            req,
            resolveScanPath(preview ? `${jobId}/preview.png` : glbPath),
            {
                ...headers,
                "Content-Type": preview ? "image/png" : "model/gltf-binary",
            },
        );
    } catch (err) {
        if ((err as NodeJS.ErrnoException).code === "ENOENT") return null;
        console.error("Could not send a scan's file", err);
        return new Response("Model unavailable", { status: 503 });
    }
}

/**
 * Whether a finished scan has a preview image on disk. Never throws: a missing
 * file or unset storage root just means there is no preview to show.
 */
export async function scanPreviewExists(jobId: string): Promise<boolean> {
    try {
        await access(resolveScanPath(`${jobId}/preview.png`));
        return true;
    } catch {
        return false;
    }
}
