import {
    type ClientContract,
    type ClientOptions,
    type JsonValue,
    type ProceduresOptions,
    type TransactionClientContract,
    TransactionIsolationLevel,
} from "@zenstackhq/orm";

import type { MarketReceipt } from "~/zenstack/models";
import type { SchemaType } from "~/zenstack/schema";

import {
    description,
    fail,
    ITEM_LIMIT,
    listingUrl,
    MarketError,
    overlaps,
    placement,
    stallId,
    stallSurfaces,
    surfaceKind,
    surfaceStall,
    text,
    title,
    WORLD_ID,
} from "./validation";
import { createHash, randomBytes, randomUUID } from "node:crypto";

// These procedures run on the internal client, after the HTTP adapter authenticates
// the caller. Keep explicit ownership checks: this client does not install policies.
// Never expose these procedures through the generic model API.
export type Client = ClientContract<SchemaType>;
export type Tx = TransactionClientContract<
    SchemaType,
    ClientOptions<SchemaType>,
    Record<never, never>,
    Record<never, never>
>;
export const digest = (value: string) =>
    createHash("sha256").update(value).digest("hex");
const json = (value: unknown): JsonValue => JSON.parse(JSON.stringify(value));
function user(client: Client) {
    const id = client.$auth?.id;
    if (!id) fail(401, "SESSION_ENDED", "Your session ended. Sign in again.");
    return id;
}

/**
 * Counts one more use of `key` and returns how many there have been in the
 * current window, which starts with the first use after the last one ran
 * out and lasts `windowMs` (a minute unless said otherwise).
 */
export async function hits(client: Client, key: string, windowMs = 60000) {
    const now = new Date().toISOString();
    const expiresAt = new Date(Date.now() + windowMs).toISOString();
    const row = await client.$qb
        .insertInto("MarketRate")
        .values({ key, count: 1, expiresAt })
        .onConflict((oc) =>
            oc.column("key").doUpdateSet((eb) => ({
                count: eb
                    .case()
                    .when("MarketRate.expiresAt", "<", now)
                    .then(1)
                    .else(eb("MarketRate.count", "+", 1))
                    .end(),
                expiresAt: eb
                    .case()
                    .when("MarketRate.expiresAt", "<", now)
                    .then(expiresAt)
                    .else(eb.ref("MarketRate.expiresAt"))
                    .end(),
            })),
        )
        .returning("count")
        .executeTakeFirstOrThrow();
    return row.count;
}

export async function rate(
    client: Client,
    key: string,
    limit = 60,
    windowMs = 60000,
) {
    if ((await hits(client, key, windowMs)) > limit)
        fail(429, "RATE_LIMITED", "Too many requests. Try again shortly.");
}

// Reading a whole store or the whole world is the most work a member can ask
// for. One member's reads take turns, so that many sent at the same moment
// leave room for everyone else's requests in between. (The game and the
// website wait for one answer before they ask again.)
const reading = new Map<string, Promise<unknown>>();
async function wholeRead<T>(
    client: Client,
    uid: string,
    { name, limit }: { name: string; limit: number },
    read: () => Promise<T>,
): Promise<T> {
    await rate(client, `${uid}:${name}`, limit);
    const mine = Promise.resolve(reading.get(uid)).then(read, read);
    reading.set(uid, mine);
    try {
        return await mine;
    } finally {
        if (reading.get(uid) === mine) reading.delete(uid);
    }
}

async function write<T>(
    client: Client,
    uid: string,
    receipt: MarketReceipt,
    fn: (tx: Tx) => Promise<T>,
): Promise<T> {
    const key = text(receipt.key, "Request ID", 100);
    return client.$transaction(async (tx) => {
        await tx.$qb
            .selectFrom("User")
            .select("id")
            .where("id", "=", uid)
            .forUpdate()
            .executeTakeFirstOrThrow();
        const old = await tx.marketRequest.findUnique({
            where: { userId_key: { userId: uid, key } },
        });
        if (old) {
            if (old.fingerprint !== receipt.fingerprint)
                fail(
                    409,
                    "REQUEST_REUSED",
                    "Request ID was already used for different data.",
                );
            return old.result as T;
        }
        const result = await fn(tx);
        await tx.marketRequest.create({
            data: {
                userId: uid,
                key,
                fingerprint: receipt.fingerprint,
                result: json(result),
            },
        });
        return result;
    });
}
async function owner(tx: Tx, uid: string, storeId: string) {
    if (
        !(await tx.store.findFirst({
            where: { id: text(storeId, "Store ID"), ownerId: uid },
            select: { id: true },
        }))
    )
        fail(404, "NOT_FOUND", "Store not found.");
}
// The player a live session belongs to. Fails once the session has ended or
// the account is no longer approved.
export async function identity(tx: Tx, sessionId: string) {
    const session = await tx.$qb
        .selectFrom("Session")
        .innerJoin("User", "User.id", "Session.userId")
        .select("Session.userId")
        .where("User.approved", "=", true)
        .where("Session.id", "=", text(sessionId, "Session ID"))
        .where("expiresAt", ">", (eb) => eb.fn<string>("now", []))
        .forShare()
        .executeTakeFirst();
    if (!session)
        fail(401, "SESSION_ENDED", "Your session ended. Sign in again.");
    return session.userId;
}
// Every change to what is in the world (placements and stall claims, and
// editing or deleting items and stores, which can take items off display)
// takes this lock first, so they happen one at a time and cannot interleave:
// for example, an item cannot be placed in a stall while it is being given up.
// Taking it before any item or placement row also keeps one lock order: the
// world_revision triggers take it anyway, but only at the end of a statement,
// and a writer holding item rows while it waits there can deadlock with a
// stall being given up (releaseStall), which holds the world and then needs
// those rows.
async function lockWorld(tx: Tx) {
    await tx.$qb
        .selectFrom("WorldRevision")
        .select("id")
        .where("id", "=", WORLD_ID)
        .forUpdate()
        .executeTakeFirstOrThrow();
}
async function placementWrite<T>(
    client: Client,
    args: { sessionId: string; itemId: string; receipt: MarketReceipt },
    fn: (
        tx: Tx,
        item: {
            storeId: string | null;
            imageAssetId: string | null;
            scanJobId: string | null;
            externalUrl: string | null;
        },
        uid: string,
    ) => Promise<T>,
) {
    const uid = await client.$transaction((tx) => identity(tx, args.sessionId));
    await rate(client, `${uid}:placement`);
    return write(client, uid, args.receipt, async (tx) => {
        await identity(tx, args.sessionId);
        await lockWorld(tx);
        const item = await tx.$qb
            .selectFrom("Item")
            .innerJoin("Store", "Store.id", "Item.storeId")
            .select([
                "Item.storeId",
                "Item.imageAssetId",
                "Item.scanJobId",
                "Item.externalUrl",
            ])
            .where("Item.id", "=", text(args.itemId, "Item ID"))
            .where("Store.ownerId", "=", uid)
            .forUpdate("Item")
            .executeTakeFirst();
        if (!item) fail(404, "NOT_FOUND", "Item not found.");
        return fn(tx, item, uid);
    });
}
// Ends a player's stall claim and takes everything off the stall's tables and
// walls, which returns those items to the owner's inventory. The arrangement
// is remembered as the store's layout (replacing the one saved before), so
// the next stall claimed for that store starts out the same. Returns the
// stall that was released, or null if the player had none.
async function releaseStall(tx: Tx, uid: string) {
    await lockWorld(tx);
    const claim = await tx.stallClaim.findUnique({
        where: { userId: uid },
        select: { stallId: true, storeId: true },
    });
    if (!claim) return null;
    const inStall = {
        worldId: WORLD_ID,
        surfaceId: { in: stallSurfaces(claim.stallId) },
    };
    const shown = await tx.itemPlacement.findMany({
        where: inStall,
        select: {
            itemId: true,
            surfaceId: true,
            x: true,
            y: true,
            z: true,
            yaw: true,
        },
    });
    await tx.stallLayoutItem.deleteMany({ where: { storeId: claim.storeId } });
    if (shown.length)
        await tx.stallLayoutItem.createMany({
            data: shown.map(({ surfaceId, ...frame }) => ({
                ...frame,
                storeId: claim.storeId,
                // "stall-4-table-left" is saved as "table-left".
                surface: surfaceId.slice(claim.stallId.length + 1),
            })),
        });
    await tx.itemPlacement.deleteMany({ where: inStall });
    await tx.stallClaim.delete({ where: { stallId: claim.stallId } });
    return claim.stallId;
}
// Puts a store's saved layout back on display in a stall just claimed for it,
// and returns how many items that was. An item is left in the inventory if
// it can no longer stand where it was: it was sold or removed (its row is
// gone), is no longer ready to display, or changed between picture and model.
async function restoreLayout(tx: Tx, stall: string, storeId: string) {
    const saved = await tx.stallLayoutItem.findMany({
        where: { storeId },
        include: {
            item: {
                select: {
                    storeId: true,
                    imageAssetId: true,
                    scanJobId: true,
                    externalUrl: true,
                    placement: { select: { id: true } },
                },
            },
        },
        orderBy: { itemId: "asc" },
    });
    const restored: {
        id: string;
        itemId: string;
        worldId: string;
        surfaceId: string;
        model: boolean;
        x: number;
        y: number;
        z: number;
        yaw: number;
    }[] = [];
    for (const { item, itemId, surface, x, y, z, yaw } of saved) {
        const surfaceId = `${stall}-${surface}`;
        const model = !!item.scanJobId;
        if (
            item.storeId !== storeId ||
            item.placement ||
            !item.externalUrl ||
            (!item.imageAssetId && !item.scanJobId) ||
            surfaceKind(surfaceId) !== (model ? "table" : "wall")
        )
            continue;
        let frame: ReturnType<typeof placement>;
        try {
            frame = placement({ worldId: WORLD_ID, surfaceId, x, y, z, yaw });
        } catch (error) {
            // The saved spot is no longer inside the surface's bounds.
            if (error instanceof MarketError) continue;
            throw error;
        }
        if (
            restored.some(
                (other) =>
                    other.surfaceId === surfaceId &&
                    overlaps(model, frame, other),
            )
        )
            continue;
        restored.push({
            id: randomUUID(),
            itemId,
            worldId: WORLD_ID,
            surfaceId,
            model,
            ...frame,
        });
    }
    if (restored.length)
        await tx.itemPlacement.createMany({
            data: restored.map(({ model: _model, ...row }) => row),
        });
    return restored.length;
}
// The world's revision on its own. Triggers raise it with every change to what
// a snapshot holds (placements, items, stores and stall claims), in the same
// transaction as the change.
export async function worldRevision(client: Client) {
    const { revision } = await client.worldRevision.findUniqueOrThrow({
        where: { id: WORLD_ID },
    });
    return String(revision);
}
// A snapshot of the world: every placement, and which stalls are claimed.
// `viewer` is the player asking, who learns which stall is their own. The
// game server passes null and is the only caller told who holds each stall.
// It has no use for descriptions and links, by far the largest part, and its
// HTTP client takes no answer over 8 MiB (Api.request in api.gd), which a few
// stalls full of long texts would pass.
function world(client: Client, viewer: string | null) {
    const forPlayer = viewer !== null;
    return client.$transaction(
        async (tx) => {
            const rev = await tx.worldRevision.findUniqueOrThrow({
                where: { id: WORLD_ID },
            });
            const frames = await tx.itemPlacement.findMany({
                where: {
                    worldId: WORLD_ID,
                    item: { storeId: { not: null } },
                },
                include: {
                    item: {
                        select: {
                            name: true,
                            details: forPlayer,
                            externalUrl: forPlayer,
                            imageAssetId: true,
                            scanJobId: true,
                            store: { select: { name: true } },
                        },
                    },
                },
                orderBy: { id: "asc" },
            });
            const claims = await tx.stallClaim.findMany({
                include: { store: { select: { name: true } } },
                orderBy: { stallId: "asc" },
            });
            return {
                revision: String(rev.revision),
                placements: frames.flatMap(
                    ({ item: { store, ...item }, ...frame }) =>
                        store
                            ? [{ ...frame, ...item, storeName: store.name }]
                            : [],
                ),
                stalls: claims.map((claim) => {
                    const mine = claim.userId === viewer;
                    return {
                        stallId: claim.stallId,
                        storeName: claim.store.name,
                        ...(viewer === null
                            ? { userId: claim.userId, storeId: claim.storeId }
                            : { mine, storeId: mine ? claim.storeId : null }),
                    };
                }),
            };
        },
        { isolationLevel: TransactionIsolationLevel.RepeatableRead },
    );
}

export const marketProcedures = {
    marketStores: async ({ client }) => {
        const uid = user(client);
        return {
            accountId: uid,
            stores: await client.store.findMany({
                where: { ownerId: uid },
                orderBy: [{ createdAt: "asc" }, { id: "asc" }],
                select: { id: true, name: true },
            }),
        };
    },
    marketCreateStore: async ({ client, args }) => {
        const uid = user(client),
            name = title(args.name, "Store name");
        await rate(client, `${uid}:stores`);
        return write(client, uid, args.receipt, async (tx) => {
            if ((await tx.store.count({ where: { ownerId: uid } })) >= 3)
                fail(409, "STORE_LIMIT", "3 of 3 stores created");
            return tx.store.create({
                data: { id: randomUUID(), ownerId: uid, name },
                select: { id: true, name: true },
            });
        });
    },
    marketDeleteStore: async ({ client, args }) => {
        const uid = user(client);
        await rate(client, `${uid}:stores`);
        return write(client, uid, args.receipt, async (tx) => {
            // Deleting the store takes its items, placements and stall off
            // display, so take the world first, like every other change to
            // what is on display (see lockWorld).
            await lockWorld(tx);
            await owner(tx, uid, args.id);
            await tx.store.delete({ where: { id: args.id } });
            return { id: args.id };
        });
    },
    marketInventory: async ({ client, args }) => {
        const uid = user(client);
        // The game asks when the inventory opens and after each change to it.
        const often = { name: "inventory", limit: 120 };
        return wholeRead(client, uid, often, () =>
            client.$transaction(async (tx) => {
                await owner(tx, uid, args.storeId);
                const items = await tx.item.findMany({
                    where: { storeId: args.storeId },
                    include: { placement: true },
                    orderBy: { createdAt: "desc" },
                });
                return json({
                    accountId: uid,
                    items: items.map(({ placement: frame, ...item }) => ({
                        ...item,
                        placementId: frame?.id ?? null,
                        placementRevision: frame?.revision ?? null,
                    })),
                });
            }),
        );
    },
    marketSaveItem: async ({ client, args }) => {
        const uid = user(client);
        await rate(client, `${uid}:item`);
        return write(client, uid, args.receipt, async (tx) => {
            // Changing an item can take it off display: world first.
            if (args.id) await lockWorld(tx);
            await owner(tx, uid, args.storeId);
            if (
                args.id &&
                !(await tx.item.findFirst({
                    where: { id: args.id, storeId: args.storeId },
                    select: { id: true },
                }))
            )
                fail(404, "NOT_FOUND", "Item not found.");
            // This member's changes take turns (see write), so items added at
            // the same moment cannot all count the same free place.
            if (
                !args.id &&
                (await tx.item.count({ where: { storeId: args.storeId } })) >=
                    ITEM_LIMIT
            )
                fail(
                    409,
                    "ITEM_LIMIT",
                    `A store can hold ${ITEM_LIMIT} items. Delete some to add more.`,
                );
            if (!!args.imageAssetId === !!args.scanJobId)
                fail(
                    422,
                    "INVALID_MEDIA",
                    "Choose either an image or a completed 3D scan.",
                );
            const data = {
                name: title(args.name, "Title"),
                details: description(args.details),
                externalUrl: listingUrl(args.externalUrl),
                imageAssetId: args.imageAssetId
                    ? text(args.imageAssetId, "Image")
                    : null,
                scanJobId: args.scanJobId
                    ? text(args.scanJobId, "3D scan")
                    : null,
            };
            if (data.imageAssetId) {
                const image = await tx.$qb
                    .selectFrom("ImageAsset")
                    .select("id")
                    .where("id", "=", data.imageAssetId)
                    .where("ownerId", "=", uid)
                    .forShare()
                    .executeTakeFirst();
                if (!image)
                    fail(
                        422,
                        "INVALID_IMAGE",
                        "Upload an image owned by this account.",
                    );
            } else {
                const scan = await tx.$qb
                    .selectFrom("ScanJob")
                    .select("id")
                    .where("id", "=", text(data.scanJobId, "3D scan"))
                    .where("ownerId", "=", uid)
                    .where("status", "=", "Completed")
                    .where("glbPath", "is not", null)
                    .forShare()
                    .executeTakeFirst();
                if (!scan)
                    fail(
                        422,
                        "INVALID_SCAN",
                        "Choose a completed 3D scan owned by this account.",
                    );
            }
            if (args.id) {
                const previous = await tx.item.findUniqueOrThrow({
                    where: { id: args.id },
                    select: { scanJobId: true },
                });
                if (!!previous.scanJobId !== !!data.scanJobId)
                    await tx.itemPlacement.deleteMany({
                        where: { itemId: args.id },
                    });
                return tx.item.update({
                    where: { id: args.id },
                    data,
                    select: { id: true },
                });
            }
            return tx.item.create({
                data: { ...data, id: randomUUID(), storeId: args.storeId },
                select: { id: true },
            });
        });
    },
    marketDeleteItem: async ({ client, args }) => {
        const uid = user(client);
        await rate(client, `${uid}:item`);
        return write(client, uid, args.receipt, async (tx) => {
            await lockWorld(tx);
            await owner(tx, uid, args.storeId);
            const removed = await tx.item.deleteMany({
                where: { id: args.id, storeId: args.storeId },
            });
            if (!removed.count) fail(404, "NOT_FOUND", "Item not found.");
            return { id: args.id };
        });
    },
    marketWishlist: async ({ client, args }) => ({
        saved: !!(await client.wishlistItem.findUnique({
            where: {
                userId_itemId: {
                    userId: user(client),
                    itemId: text(args.itemId, "Item ID"),
                },
            },
            select: { id: true },
        })),
    }),
    marketSetWishlist: async ({ client, args }) => {
        const uid = user(client),
            itemId = text(args.itemId, "Item ID");
        await rate(client, `${uid}:wishlist`);
        return write(client, uid, args.receipt, async (tx) => {
            if (
                !(await tx.$qb
                    .selectFrom("Item")
                    .select("id")
                    .where("id", "=", itemId)
                    .forShare()
                    .executeTakeFirst())
            )
                fail(404, "NOT_FOUND", "This item is unavailable.");
            if (args.saved)
                await tx.wishlistItem.createMany({
                    data: [{ id: randomUUID(), userId: uid, itemId }],
                    skipDuplicates: true,
                });
            else
                await tx.wishlistItem.deleteMany({
                    where: { userId: uid, itemId },
                });
            return { saved: args.saved };
        });
    },
    marketIssueTicket: async ({ client }) => {
        const uid = user(client),
            sid = client.$auth?.sessions?.[0]?.id;
        if (!sid)
            fail(401, "SESSION_ENDED", "Your session ended. Sign in again.");
        await rate(client, `${uid}:ticket`);
        return client.$transaction(async (tx) => {
            if ((await identity(tx, sid)) !== uid)
                fail(
                    401,
                    "SESSION_ENDED",
                    "Your session ended. Sign in again.",
                );
            const ticket = randomBytes(32).toString("hex");
            const now = new Date();
            await tx.gameTicket.deleteMany({
                where: { expiresAt: { lt: now } },
            });
            await tx.gameTicket.create({
                data: {
                    hash: digest(ticket),
                    sessionId: sid,
                    worldId: WORLD_ID,
                    expiresAt: new Date(now.getTime() + 30000),
                },
            });
            return { ticket };
        });
    },
    marketWorld: async ({ client }) => {
        const uid = user(client);
        // The game asks once a minute, and when something in the mall changes:
        // up to about 200 times a minute if it never stops changing (see
        // world_changed in game/scripts/store/market.gd).
        const often = { name: "world", limit: 300 };
        return wholeRead(client, uid, often, () => world(client, uid));
    },
    marketServerWorld: async ({ client }) => world(client, null),
    marketClaimStall: async ({ client, args }) => {
        const stall = stallId(args.stallId);
        const uid = await client.$transaction((tx) =>
            identity(tx, args.sessionId),
        );
        await rate(client, `${uid}:stall`, 30);
        return write(client, uid, args.receipt, async (tx) => {
            await identity(tx, args.sessionId);
            await lockWorld(tx);
            const store = await tx.store.findFirst({
                where: { id: text(args.storeId, "Store ID"), ownerId: uid },
                select: { id: true, name: true },
            });
            if (!store) fail(404, "NOT_FOUND", "Store not found.");
            const claimed = {
                stallId: stall,
                storeId: store.id,
                storeName: store.name,
            };
            const own = await tx.stallClaim.findUnique({
                where: { userId: uid },
                select: { stallId: true, storeId: true },
            });
            // Claiming the stall you already hold, for the same store, changes
            // nothing: a retry after a lost reply must not look like a failure.
            if (own?.stallId === stall && own.storeId === store.id)
                return { ...claimed, restored: 0 };
            if (own)
                fail(
                    409,
                    "ALREADY_CLAIMED",
                    "You already have a stall. Give it up before claiming another.",
                );
            if (
                await tx.stallClaim.findUnique({
                    where: { stallId: stall },
                    select: { stallId: true },
                })
            )
                fail(
                    409,
                    "STALL_TAKEN",
                    "Someone else has claimed this stall.",
                );
            // A newly claimed stall starts with nothing left over from before,
            // then with the layout this store had the last time it was open.
            await tx.itemPlacement.deleteMany({
                where: {
                    worldId: WORLD_ID,
                    surfaceId: { in: stallSurfaces(stall) },
                },
            });
            await tx.stallClaim.create({
                data: { stallId: stall, userId: uid, storeId: store.id },
            });
            return {
                ...claimed,
                restored: await restoreLayout(tx, stall, store.id),
            };
        });
    },
    marketReleaseStall: async ({ client, args }) => {
        const uid = await client.$transaction((tx) =>
            identity(tx, args.sessionId),
        );
        await rate(client, `${uid}:stall`, 30);
        return write(client, uid, args.receipt, async (tx) => {
            await identity(tx, args.sessionId);
            return { stallId: await releaseStall(tx, uid) };
        });
    },
    // Called by the game server once a stall's holder has left the game.
    marketReleaseAbsent: async ({ client, args }) =>
        client.$transaction(async (tx) => ({
            stallId: await releaseStall(tx, text(args.userId, "Player ID")),
        })),
    marketRedeemTicket: async ({ client, args }) =>
        client.$transaction(async (tx) => {
            const ticket = await tx.$qb
                .deleteFrom("GameTicket")
                .where("hash", "=", digest(text(args.ticket, "Ticket")))
                .where("worldId", "=", args.worldId)
                .where("expiresAt", ">", (eb) => eb.fn<string>("now", []))
                .returning("sessionId")
                .executeTakeFirst();
            if (!ticket)
                fail(
                    401,
                    "INVALID_TICKET",
                    "Admission ticket expired or was already used.",
                );
            const userId = await identity(tx, ticket.sessionId);
            const account = await tx.user.findUniqueOrThrow({
                where: { id: userId },
                select: { name: true },
            });
            return { sessionId: ticket.sessionId, userId, name: account.name };
        }),
    marketValidateSession: async ({ client, args }) =>
        client.$transaction(async (tx) => ({
            userId: await identity(tx, args.sessionId),
        })),
    marketPlace: async ({ client, args }) =>
        placementWrite(client, args, async (tx, item, uid) => {
            if ((!item.imageAssetId && !item.scanJobId) || !item.externalUrl)
                fail(422, "INCOMPLETE_ITEM", "Finish setup in browser.");
            if (
                surfaceKind(args.surfaceId) !==
                (item.scanJobId ? "table" : "wall")
            )
                fail(
                    422,
                    "WRONG_SURFACE",
                    item.scanJobId
                        ? "Place 3D models on a table."
                        : "Place image frames on a wall.",
                );
            // Only the player who claimed a stall may fill it, and only with
            // items from the store they opened it for.
            const stall = surfaceStall(args.surfaceId);
            const claim = stall
                ? await tx.stallClaim.findUnique({
                      where: { stallId: stall },
                      select: { userId: true, storeId: true },
                  })
                : null;
            if (claim?.userId !== uid)
                fail(
                    403,
                    "NOT_YOUR_STALL",
                    "Claim this stall before placing items in it.",
                );
            if (claim.storeId !== item.storeId)
                fail(
                    422,
                    "WRONG_STORE",
                    "Your stall is showing a different store. Place items from that store.",
                );
            const p = placement(args);
            if (
                await tx.itemPlacement.findUnique({
                    where: { itemId: args.itemId },
                    select: { id: true },
                })
            )
                fail(
                    409,
                    "ALREADY_PLACED",
                    "Item is already placed. Refresh inventory.",
                );
            const neighbors = await tx.itemPlacement.findMany({
                where: { worldId: args.worldId, surfaceId: args.surfaceId },
                select: { x: true, y: true, z: true, yaw: true },
            });
            if (neighbors.some((other) => overlaps(!!item.scanJobId, p, other)))
                fail(409, "OCCUPIED", "That space is occupied.");
            return json(
                await tx.itemPlacement.create({
                    data: {
                        id: randomUUID(),
                        itemId: args.itemId,
                        worldId: args.worldId,
                        surfaceId: args.surfaceId,
                        ...p,
                    },
                }),
            );
        }),
    marketRemove: async ({ client, args }) =>
        placementWrite(client, args, async (tx) => {
            const removed = await tx.itemPlacement.deleteMany({
                where: {
                    id: text(args.placementId, "Placement ID"),
                    itemId: args.itemId,
                    revision: args.revision,
                },
            });
            if (!removed.count)
                fail(
                    409,
                    "PLACEMENT_CHANGED",
                    "Placement changed. Refresh inventory.",
                );
            return { id: args.placementId };
        }),
} satisfies Partial<ProceduresOptions<SchemaType>>;
