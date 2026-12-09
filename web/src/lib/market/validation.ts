export class MarketError extends Error {
    constructor(
        public status: number,
        public code: string,
        message: string,
    ) {
        super(message);
    }
}
export function fail(status: number, code: string, message: string): never {
    throw new MarketError(status, code, message);
}
export function text(value: unknown, field: string, max = 120): string {
    if (typeof value !== "string" || !value.trim() || value.trim().length > max)
        fail(
            422,
            "INVALID_INPUT",
            `${field} must contain 1–${max} characters.`,
        );
    return value.trim();
}
export function listingUrl(value: unknown): string {
    const raw = text(value, "Listing URL", 2048);
    let url: URL;
    try {
        url = new URL(raw);
    } catch {
        return fail(422, "INVALID_URL", "Enter an HTTPS listing URL.");
    }
    if (url.protocol !== "https:" || url.username || url.password)
        fail(422, "INVALID_URL", "Use HTTPS without embedded credentials.");
    return url.href;
}
// The only world. Its WorldRevision row is created by migrations.
export const WORLD_ID = "demo_store";

// Version of the contract between the game client and this API. Bump it (here
// and PROTOCOL in game/scripts/app/api.gd) whenever a deploy changes what the
// game sends or how it must read responses, so tabs still running the old
// build are told to reload instead of misreading data.
//   2: placements are stored in surface-local coordinates.
export const GAME_PROTOCOL = 2;
export const GAME_PROTOCOL_HEADER = "x-thrift-protocol";
export function requireGameProtocol(req: Request) {
    if (req.headers.get(GAME_PROTOCOL_HEADER) !== String(GAME_PROTOCOL))
        fail(
            426,
            "CLIENT_OUTDATED",
            "The game was updated. Reload this page to keep playing.",
        );
}

// Display surfaces in the world. Each must match a node in the game scene in the
// "display_surface" group with the same metadata/surface_id and surface_kind.
// Placements are stored in that node's local space, so a surface can be moved
// or rotated in the editor without changing anything here. Adding a new surface
// means adding a scene node with a unique surface_id and listing it here.
export type SurfaceKind = "table" | "wall";
const SURFACES: Record<string, SurfaceKind> = {
    "lobby-table": "table",
    "demo-board": "wall",
};
export function surfaceKind(surfaceId: unknown): SurfaceKind | undefined {
    return typeof surfaceId === "string" && Object.hasOwn(SURFACES, surfaceId)
        ? SURFACES[surfaceId]
        : undefined;
}

// Surface-local bounds by kind. These mirror market.gd (TABLE_* / WALL_*).
// Table: local origin at the base center, top at y = 0.9, 3.6 × 1.4 m top.
// Wall: local origin at the wall center, frames sit on the front face at z = 0.06.
const TABLE_HALF_X = 1.8;
const TABLE_HALF_Z = 0.7;
const TABLE_TOP = 0.9;
const WALL_HALF_X = 2.7;
const WALL_HALF_Y = 1.1;
const WALL_FRONT = 0.06;

// Half of an item's axis-aligned footprint (0.6 m square) rotated by yaw.
export function footprintHalf(yaw: number) {
    return 0.3 * (Math.abs(Math.cos(yaw)) + Math.abs(Math.sin(yaw)));
}

export function placement(value: Record<string, unknown>) {
    const kind = surfaceKind(value.surfaceId);
    const table = kind === "table";
    if (value.worldId !== WORLD_ID || !kind)
        fail(422, "INVALID_SURFACE", "Choose a display wall or table.");
    const { x, y, z, yaw } = value;
    if (
        ![x, y, z, yaw].every(
            (v) => typeof v === "number" && Number.isFinite(v),
        )
    )
        fail(422, "INVALID_TRANSFORM", "Invalid item transform.");
    const p = {
        x: x as number,
        y: y as number,
        z: z as number,
        yaw: yaw as number,
    };
    const grid = table ? [p.x, p.z] : [p.x, p.y];
    const half = footprintHalf(p.yaw);
    const outside = table
        ? Math.abs(p.x) > TABLE_HALF_X - half ||
          Math.abs(p.z) > TABLE_HALF_Z - half + 0.00001 ||
          Math.abs(p.y - TABLE_TOP) > 0.001
        : Math.abs(p.x) > WALL_HALF_X + 0.00001 ||
          Math.abs(p.y) > WALL_HALF_Y + 0.00001 ||
          Math.abs(p.z - WALL_FRONT) > 0.001;
    if (
        outside ||
        (table ? Math.abs(p.yaw) > Math.PI + 0.00001 : p.yaw !== 0) ||
        grid.some((v) => Math.abs(v * 10 - Math.round(v * 10)) > 0.001)
    )
        fail(
            422,
            "INVALID_BOUNDS",
            table
                ? "Keep the model on the table."
                : "Keep the frame inside the display wall.",
        );
    return p;
}
export function sameOrigin(req: Request) {
    const expected = new URL(process.env.BETTER_AUTH_URL || req.url).origin;
    if (req.headers.get("origin") !== expected)
        fail(403, "INVALID_ORIGIN", "Request origin was rejected.");
}

export async function boundedBody(
    req: Request,
    limit: number,
): Promise<Uint8Array> {
    const reader = req.body?.getReader();
    if (!reader) return new Uint8Array();
    const chunks: Uint8Array[] = [];
    let size = 0;
    while (true) {
        const next = await reader.read();
        if (next.done) break;
        size += next.value.length;
        if (size > limit) {
            await reader.cancel();
            fail(422, "REQUEST_TOO_LARGE", "Request exceeds the allowed size.");
        }
        chunks.push(next.value);
    }
    return Buffer.concat(chunks);
}
