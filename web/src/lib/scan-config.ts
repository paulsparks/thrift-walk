/**
 * Shared by the browser (scan-dropzone, scan-list) and the server (api/scan).
 * Keep Node-only imports out of this file.
 */

/** Hard limits enforced by POST /api/scan. */
export const SCAN_MIN_PHOTOS = 3;
export const SCAN_MAX_PHOTOS = 20;
export const SCAN_MAX_PHOTO_BYTES = 10 * 1024 * 1024;
export const SCAN_MAX_NAME_LENGTH = 80;

/**
 * The scan's name: trimmed and cut to SCAN_MAX_NAME_LENGTH characters,
 * counted as code points like every other text on the site, so an emoji is
 * never split in half. (Cut to twice that many UTF-16 units first, which
 * always holds that many code points, so a huge field is not split into
 * characters.) The database cannot store a NUL character, so those go.
 */
export function scanName(value: unknown) {
    const raw = typeof value === "string" ? value : "";
    const name = [
        ...raw
            .trim()
            .slice(0, SCAN_MAX_NAME_LENGTH * 2)
            .replaceAll("\0", ""),
    ]
        .slice(0, SCAN_MAX_NAME_LENGTH)
        .join("")
        .trim();
    return name || "Untitled item";
}

/**
 * The largest upload body POST /api/scan reads: every photo at its limit,
 * plus room for the form around them. /api/scan skips proxy.ts (see its
 * matcher); keep the Caddy upload limit in deploy/Caddyfile (215MB) above
 * this.
 */
export const SCAN_MAX_UPLOAD_BYTES =
    SCAN_MAX_PHOTOS * SCAN_MAX_PHOTO_BYTES + 1024 * 1024;

/**
 * Admission limits, checked by POST /api/scan before anything is saved.
 * Photos are deleted once a scan finishes, so only active scans hold much disk.
 */
export const SCAN_MAX_ACTIVE_PER_USER = 2; // waiting or being processed
export const SCAN_MAX_QUEUED_TOTAL = 20; // across all users
export const SCAN_MAX_STORED_PER_USER = 20; // scans a user can keep

/** What the UI recommends for good results (not enforced). */
export const SCAN_RECOMMENDED_MIN_PHOTOS = 5;

/** Redis list the web app pushes job ids onto and the worker pops from. */
export const SCAN_QUEUE = "scan:jobs";

/** TanStack Query key for the signed-in user's scan list. */
export const SCANS_QUERY_KEY = ["scans"] as const;

export type ScanStatus =
    | "Pending"
    | "Processing"
    | "Completed"
    | "Failed"
    | "Cancelled";

/** Shape returned by GET /api/scan (dates are ISO strings after JSON). */
export interface ScanSummary {
    id: string;
    name: string;
    status: ScanStatus;
    progress: number;
    error: string | null;
    createdAt: string;
}

/** Statuses of a scan that is waiting or being processed. */
export const SCAN_ACTIVE_STATUSES: ScanStatus[] = ["Pending", "Processing"];

export function isScanActive(status: ScanStatus) {
    return SCAN_ACTIVE_STATUSES.includes(status);
}

/**
 * Where a finished scan's owner downloads its .glb. The route requires the
 * owner's session and names the file after the scan.
 */
export function scanModelUrl(id: string) {
    return `/api/scan/${encodeURIComponent(id)}/model`;
}

/** The preview image rendered alongside a finished scan's model. */
export function scanPreviewUrl(id: string) {
    return `${scanModelUrl(id)}?preview=1`;
}
