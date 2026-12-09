/**
 * Shared by the browser (scan-dropzone, scan-list) and the server (api/scan).
 * Keep Node-only imports out of this file.
 */

/** Hard limits enforced by POST /api/scan. */
export const SCAN_MIN_PHOTOS = 3;
export const SCAN_MAX_PHOTOS = 20;
// Keep proxyClientMaxBodySize above 200 MiB plus multipart overhead.
export const SCAN_MAX_PHOTO_BYTES = 10 * 1024 * 1024;
export const SCAN_MAX_NAME_LENGTH = 80;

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
