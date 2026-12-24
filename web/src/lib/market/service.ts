import { currentSession } from "@/lib/approval";
import { authContext, db } from "@/lib/db";

import {
    betKey,
    casinoHand,
    casinoRound,
    casinoRun,
    tokenAmount,
    tokenEarned,
} from "../tokens/procedures";
import { digest, rate as enforceRate, worldRevision } from "./procedures";
import {
    description,
    fail,
    placement,
    requireGameProtocol,
    stallId,
    text,
    title,
} from "./validation";
import { timingSafeEqual } from "node:crypto";

// HTTP authentication and compatibility adapter. Business operations live in
// registered ZenStack procedures; the game keeps its existing URL/JSON protocol.
export async function session(req: Request) {
    const s = await currentSession(req.headers);
    if (!s) fail(401, "SESSION_ENDED", "Your session ended. Sign in again.");
    if (!s.user.approved)
        fail(403, "APPROVAL_REQUIRED", "Account approval required.");
    return s;
}
export function trusted(req: Request) {
    const expected = process.env.GAME_SERVER_SECRET;
    const actual =
        req.headers.get("authorization")?.replace(/^Bearer /, "") || "";
    if (
        !expected ||
        expected.length < 32 ||
        Buffer.byteLength(actual) !== Buffer.byteLength(expected) ||
        !timingSafeEqual(Buffer.from(actual), Buffer.from(expected))
    )
        fail(403, "FORBIDDEN", "Server authentication required.");
}
export const rate = (key: string, limit = 60) => enforceRate(db, key, limit);
// The world as the game server sees it (including who holds each stall).
export const snapshot = () => db.$procs.marketServerWorld();
// The answer to a caller that says it has the world at `revision` already: only
// the revision, if that is still the newest, or null if it needs a snapshot.
async function unchanged(revision: unknown) {
    if (revision == null) return null;
    const current = await worldRevision(db);
    return String(revision) === current ? { revision: current } : null;
}
function receipt(key: unknown, body: unknown) {
    return {
        key: text(key, "Request ID", 100),
        fingerprint: digest(JSON.stringify(body)),
    };
}
export async function clientOperation(
    req: Request,
    op: string,
    b: Record<string, unknown>,
) {
    const s = await session(req);
    const procs = db.$setAuth(authContext(s)).$procs;
    // Answers that depend on who is signed in say whose they are, so the
    // game notices when another tab has switched the shared cookie to a
    // different account before it uses them (Api.request in api.gd).
    const mine = async <T extends object>(answer: T | Promise<T>) => ({
        ...(await answer),
        accountId: s.user.id,
    });
    switch (op) {
        case "stores": {
            if (req.method === "GET") return procs.marketStores();
            if (req.method === "DELETE") {
                const id = text(b.id, "Store ID");
                return procs.marketDeleteStore({
                    args: {
                        id,
                        receipt: receipt(b.requestId, {
                            op,
                            method: "DELETE",
                            id,
                        }),
                    },
                });
            }
            const name = title(b.name, "Store name");
            return procs.marketCreateStore({
                args: { name, receipt: receipt(b.requestId, { op, name }) },
            });
        }
        case "inventory":
            return procs.marketInventory({
                args: { storeId: text(b.storeId, "Store ID") },
            });
        case "item": {
            const common = {
                storeId: text(b.storeId, "Store ID"),
                receipt: receipt(b.requestId, { op, method: req.method, ...b }),
            };
            if (req.method === "DELETE")
                return procs.marketDeleteItem({
                    args: { ...common, id: text(b.id, "Item ID") },
                });
            return procs.marketSaveItem({
                args: {
                    ...common,
                    ...(b.id ? { id: text(b.id, "Item ID") } : {}),
                    name: title(b.name, "Title"),
                    details: description(b.details),
                    imageAssetId:
                        b.imageAssetId == null
                            ? undefined
                            : text(b.imageAssetId, "Image"),
                    scanJobId:
                        b.scanJobId == null
                            ? undefined
                            : text(b.scanJobId, "3D scan"),
                    externalUrl: text(b.externalUrl, "Listing URL", 2048),
                },
            });
        }
        case "wishlist": {
            const itemId = text(b.itemId, "Item ID");
            if (req.method === "GET")
                return mine(procs.marketWishlist({ args: { itemId } }));
            if (typeof b.saved !== "boolean")
                fail(
                    422,
                    "INVALID_INPUT",
                    "Specify the desired wishlist state.",
                );
            return mine(
                procs.marketSetWishlist({
                    args: {
                        itemId,
                        saved: b.saved,
                        receipt: receipt(b.requestId, {
                            op,
                            itemId,
                            saved: b.saved,
                        }),
                    },
                }),
            );
        }
        case "ticket":
            return procs.marketIssueTicket();
        case "world":
            // A player's snapshot marks their own stall, so a copy made for
            // another account (or for an unnamed one) is never good enough.
            return mine(
                (b.viewer === s.user.id && (await unchanged(b.revision))) ||
                    procs.marketWorld(),
            );
        default:
            return fail(404, "NOT_FOUND", "Operation not found.");
    }
}
export async function serverOperation(
    req: Request,
    op: string,
    b: Record<string, unknown>,
) {
    trusted(req);
    // An old dedicated game server must not keep running against the new
    // data format: its world reads, admissions and placements all fail until
    // it is redeployed, so it cannot serve stale world-space positions.
    requireGameProtocol(req);
    const procs = db.$procs;
    switch (op) {
        case "world":
            return (await unchanged(b.revision)) ?? procs.marketServerWorld();
        case "redeem":
            return procs.marketRedeemTicket({
                args: {
                    ticket: text(b.ticket, "Ticket"),
                    worldId: text(b.worldId, "World ID"),
                },
            });
        case "validate":
            return procs.marketValidateSession({
                args: { sessionId: text(b.sessionId, "Session ID") },
            });
        case "place":
            return procs.marketPlace({
                args: {
                    sessionId: text(b.sessionId, "Session ID"),
                    itemId: text(b.itemId, "Item ID"),
                    worldId: text(b.worldId, "World ID"),
                    surfaceId: text(b.surfaceId, "Surface ID"),
                    ...placement(b),
                    receipt: receipt(b.requestId, {
                        op,
                        method: req.method,
                        ...b,
                    }),
                },
            });
        case "claim": {
            const args = {
                sessionId: text(b.sessionId, "Session ID"),
                stallId: stallId(b.stallId),
                storeId: text(b.storeId, "Store ID"),
            };
            return procs.marketClaimStall({
                args: {
                    ...args,
                    receipt: receipt(b.requestId, { op, ...args }),
                },
            });
        }
        case "release": {
            const sessionId = text(b.sessionId, "Session ID");
            return procs.marketReleaseStall({
                args: {
                    sessionId,
                    receipt: receipt(b.requestId, { op, sessionId }),
                },
            });
        }
        // The holder of a stall has left the game. The body names them as
        // playerId because the route rejects a client-style "userId" field.
        case "release-absent":
            return procs.marketReleaseAbsent({
                args: { userId: text(b.playerId, "Player ID") },
            });
        case "remove": {
            // A placement's revision is a 32-bit integer column.
            if (
                typeof b.revision !== "number" ||
                !Number.isInteger(b.revision) ||
                Math.abs(b.revision) > 2_147_483_647
            )
                fail(422, "INVALID_INPUT", "Invalid placement revision.");
            return procs.marketRemove({
                args: {
                    sessionId: text(b.sessionId, "Session ID"),
                    itemId: text(b.itemId, "Item ID"),
                    placementId: text(b.placementId, "Placement ID"),
                    revision: b.revision,
                    receipt: receipt(b.requestId, {
                        op,
                        method: req.method,
                        ...b,
                    }),
                },
            });
        }
        // Tokens (see ../tokens/procedures.ts). The game server calls
        // token-join when a player enters the mall, and the others when a
        // player spends or wins tokens. As above, a player is named by their
        // live session, or as playerId where they may have left the game.
        // A bet names its `round`, which records it as open until the game
        // server settles it; a win names the round it settles.
        case "token-join":
            return procs.tokenJoin({
                args: { sessionId: text(b.sessionId, "Session ID") },
            });
        case "token-balance":
            return procs.tokenBalance({
                args: { userId: text(b.playerId, "Player ID") },
            });
        case "token-debit":
            return procs.tokenDebit({
                args: {
                    sessionId: text(b.sessionId, "Session ID"),
                    amount: tokenAmount(b.amount),
                    reason: text(b.reason, "Reason", 40),
                    requestKey:
                        b.round == null
                            ? text(b.requestId, "Request ID", 100)
                            : betKey(b.requestId),
                    ...(b.round == null ? {} : { round: casinoRound(b.round) }),
                },
            });
        case "token-credit": {
            const amount = tokenAmount(b.amount);
            return procs.tokenCredit({
                args: {
                    userId: text(b.playerId, "Player ID"),
                    amount,
                    // Left out, a win counts in full towards the lifetime total.
                    ...(b.earned == null
                        ? {}
                        : { earned: tokenEarned(b.earned, amount) }),
                    reason: text(b.reason, "Reason", 40),
                    requestKey: text(b.requestId, "Request ID", 100),
                    ...(b.round == null ? {} : { round: casinoRound(b.round) }),
                },
            });
        }
        // Open casino bets (CasinoBet), settled without a win: one bet
        // called off, a round's losing bets closed, and the bets of a round
        // that will not be played out given back. casino-refund with no
        // round gives back every open bet: the game server asks that when it
        // starts, for the rounds it was in the middle of when it stopped. Its
        // own `run` keeps this from touching bets made since it started.
        case "casino-void":
            return procs.casinoVoid({
                args: {
                    userId: text(b.playerId, "Player ID"),
                    requestKey: betKey(b.requestId),
                },
            });
        case "casino-close":
            return procs.casinoClose({
                args: { round: casinoRound(b.round) },
            });
        case "casino-refund":
            return procs.casinoRefund({
                args: {
                    ...(b.round == null ? {} : { round: casinoRound(b.round) }),
                    ...(b.run == null ? {} : { run: casinoRun(b.run) }),
                },
            });
        // The same for a game server that is already open, which asks now and
        // then. It has a name of its own so that a web app from before runs
        // had IDs refuses it, instead of refunding the bets being played.
        case "casino-refund-older":
            return procs.casinoRefund({ args: { run: casinoRun(b.run) } });
        // A whole poker hand, every seat or none.
        case "casino-hand":
            return casinoHand(db, { requestId: b.requestId, seats: b.seats });
        default:
            return fail(404, "NOT_FOUND", "Operation not found.");
    }
}
