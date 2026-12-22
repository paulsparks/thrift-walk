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
/**
 * A required piece of text, trimmed, of 1 to `max` characters. Characters are
 * counted as code points, as the game's text fields and the database's
 * length() checks count them, so an emoji is one character, not two.
 */
export function text(value: unknown, field: string, max = 120): string {
    const trimmed = typeof value === "string" ? value.trim() : "";
    if (
        !trimmed ||
        // A code point is at most two UTF-16 units: skip counting the obvious.
        trimmed.length > max * 2 ||
        (trimmed.length > max && [...trimmed].length > max)
    )
        fail(
            422,
            "INVALID_INPUT",
            `${field} must contain 1–${max} characters.`,
        );
    // The database cannot store a NUL character in text.
    if (trimmed.includes("\0"))
        fail(
            422,
            "INVALID_INPUT",
            `${field} contains a character that is not allowed.`,
        );
    return trimmed;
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
// The only world. Its WorldRevision row is created by migrations, and
// WORLD_ID in game/scripts/server/server.gd must match.
export const WORLD_ID = "retro_mall";

// Version of the contract between the game client and this API. Bump it (here
// and PROTOCOL in game/scripts/app/api.gd) whenever a deploy changes what the
// game sends or how it must read responses, so tabs still running the old
// build are told to reload instead of misreading data.
//   2: placements are stored in surface-local coordinates.
//   3: the retro mall map; items are placed in stalls that players claim.
//   4: in-game text chat (new messages between the game and its server).
//   5: player movement reaches clients as one packed snapshot per tick.
//   6: tokens (the game server tells each client its balance; token-* calls).
//   7: the casino (new messages between the game and its server; bets are
//      kept open on the backend until settled: casino-* calls).
//   8: the casino's baccarat, blackjack and poker tables, and taking chips
//      back off a bet (new messages between the game and its server).
//   9: the game server tells players only the world's revision; they fetch
//      the world over HTTP (a WebSocket message over 64 KiB is dropped).
//   10: a client that was not reading (a browser tab in the background) is
//      sent who is in the mall when it is back (a new message).
export const GAME_PROTOCOL = 10;
export const GAME_PROTOCOL_HEADER = "x-thrift-protocol";
export function requireGameProtocol(req: Request) {
    if (req.headers.get(GAME_PROTOCOL_HEADER) !== String(GAME_PROTOCOL))
        fail(
            426,
            "CLIENT_OUTDATED",
            "The game was updated. Reload this page to keep playing.",
        );
}

// Market stalls. Each stall in the game scene (game/scenes/objects/store/
// stall.tscn, numbered 1..STALL_COUNT) has three tables and three picture
// boards, named after the wall they stand against as seen from the concourse.
// To add stalls, place more in the map and raise STALL_COUNT.
export const STALL_COUNT = 10;
const STALL_SIDES = ["left", "back", "right"] as const;
export function stallId(value: unknown): string {
    const match = typeof value === "string" && /^stall-([1-9]\d?)$/.exec(value);
    if (!match || Number(match[1]) > STALL_COUNT)
        fail(422, "INVALID_STALL", "That stall does not exist.");
    return value as string;
}

// Display surfaces in the world. Each matches a node in the game scene in the
// "display_surface" group with the same surface_id and surface_kind (stall.gd
// names them). Placements are stored in that node's local space, so a stall
// can be moved or rotated in the editor without changing anything here.
export type SurfaceKind = "table" | "wall";
const SURFACES = new Map<string, { kind: SurfaceKind; stallId: string }>();
for (let number = 1; number <= STALL_COUNT; number++)
    for (const kind of ["table", "wall"] as const)
        for (const side of STALL_SIDES)
            SURFACES.set(`stall-${number}-${kind}-${side}`, {
                kind,
                stallId: `stall-${number}`,
            });
function surface(surfaceId: unknown) {
    return typeof surfaceId === "string" ? SURFACES.get(surfaceId) : undefined;
}
export function surfaceKind(surfaceId: unknown): SurfaceKind | undefined {
    return surface(surfaceId)?.kind;
}
// The stall a surface belongs to. Items may only be placed there by the
// player who has claimed that stall.
export function surfaceStall(surfaceId: unknown): string | undefined {
    return surface(surfaceId)?.stallId;
}
export function stallSurfaces(stall: string): string[] {
    return [...SURFACES]
        .filter(([, entry]) => entry.stallId === stall)
        .map(([id]) => id);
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

// Whether two items on the same surface are too close together. Models
// (`model`) stand on a table and are compared by footprint; picture frames
// hang on a wall and are compared as 0.6 × 0.8 m rectangles.
type Spot = { x: number; y: number; z: number; yaw: number };
export function overlaps(model: boolean, a: Spot, b: Spot) {
    const separation = model
        ? footprintHalf(a.yaw) + footprintHalf(b.yaw) + 0.01
        : 0.61;
    return (
        Math.abs(a.x - b.x) < separation &&
        (model ? Math.abs(a.z - b.z) < separation : Math.abs(a.y - b.y) < 0.81)
    );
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
