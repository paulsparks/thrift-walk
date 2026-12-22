import { db } from "@/lib/db";
import {
    levelFor,
    XP_PER_SCAN,
    XP_PER_TOKEN,
    xpToReachLevel,
} from "@/lib/level";
import { shortCache } from "@/lib/short-cache";

// The leaderboards rank across every player, but the access policies only let
// a user read their own scans, wishlist rows and stores, and token rows have
// no policies at all. So these queries use the unscoped server client and
// return only what the page shows: a display name, store name or item name, a
// count, a rank, and whether the row is the viewer's own. The viewer's ID
// comes in from the session so a row can be marked as theirs here, on the
// server; no IDs, emails or other fields leave this file.
//
// Only approved accounts count: an account the team has not let in (or has
// shut out) is not ranked, its stall and items are not shown, and its
// wishlist saves are not counted. Deleted accounts take all their rows with
// them (every table here cascades from the user).
//
// Each board is one query that does the counting and ranking in the database
// and returns at most LIMIT + 1 rows (the top LIMIT and, if they are further
// down, the viewer's own), so the page stays the same size with any number of
// players. The level board needs a second, equally small query when the
// viewer is outside its top LIMIT.
//
// Ranks are shared: rows with equal counts get the same rank and the next rank
// skips (1, 2, 2, 4). Within a tie, rows are listed by name (case ignored,
// compared character by character in the "C" collation so the order is the
// same whatever locale the database was created with), then by an internal ID
// so the order never changes between loads. That order also decides which of
// several tied rows make the top LIMIT.

const LIMIT = 10;

/** How long the page reuses a viewer's boards (allBoards). */
export const BOARDS_FRESH_MS = 15_000;

export type LeaderboardRow = {
    /** 1 for the top; rows with the same count share a rank (1, 2, 2, 4). */
    rank: number;
    name: string;
    /** A short second line: a level's title, an item's store, a stall. */
    detail?: string;
    count: number;
    /** The signed-in player's own row (their name, item or stall). */
    you: boolean;
};

/**
 * Where the signed-in player stands on a board when none of their rows made
 * the top LIMIT.
 */
export type Standing = {
    rank: number;
    /** Someone else has the same count, so shares the rank. */
    tied: boolean;
    count: number;
    /** The item or store that is theirs, on the boards that rank things. */
    name?: string;
    detail?: string;
};

export type Leaderboard = {
    rows: LeaderboardRow[];
    /**
     * The viewer's own standing, only when they are on the board but below
     * the rows shown: null when one of the rows is theirs or they have
     * nothing on this board.
     */
    you: Standing | null;
};

// What the ranking query returns for each row.
type RankedRow = {
    name: string;
    detail: string | null;
    count: number;
    rank: number;
    tied: boolean;
    place: number;
    you: boolean;
};

// Ranks the rows of a `counts` query, which selects `id` (unique per row,
// for a stable order), `name`, `detail` (or NULL), `n` (the count, an int)
// and `you` (whether the row is the viewer's: $1 is the viewer's ID). Returns
// the top LIMIT and the viewer's best row below them. `named` boards rank
// things (items, stalls), so the viewer's standing says which of theirs it is.
//
// `counts` is always one of the constant queries below, never anything
// built from a request: the only values in it are the $1 and $2 parameters.
async function rankBoard(
    counts: string,
    viewerId: string,
    named = false,
): Promise<Leaderboard> {
    const rows = await db.$queryRawUnsafe<RankedRow[]>(
        `WITH counts AS (${counts}),
        ranked AS (
            SELECT name, detail, n, you,
                rank() OVER (ORDER BY n DESC)::int AS rank,
                count(*) OVER (PARTITION BY n) > 1 AS tied,
                row_number() OVER (ORDER BY n DESC, lower(name) COLLATE "C", id COLLATE "C")::int AS place
            FROM counts
        )
        SELECT name, detail, n AS count, rank, tied, place, you
        FROM ranked
        WHERE place <= $2 OR place = (SELECT min(place) FROM ranked WHERE you)
        ORDER BY place`,
        viewerId,
        LIMIT,
    );
    const top = rows.filter((r) => r.place <= LIMIT);
    const mine = rows.find((r) => r.place > LIMIT);
    return {
        rows: top.map((r) => ({
            rank: r.rank,
            name: r.name,
            ...(r.detail === null ? {} : { detail: r.detail }),
            count: r.count,
            you: r.you,
        })),
        you: mine
            ? {
                  rank: mine.rank,
                  tied: mine.tied,
                  count: mine.count,
                  ...(named
                      ? {
                            name: mine.name,
                            ...(mine.detail === null
                                ? {}
                                : { detail: mine.detail }),
                        }
                      : {}),
              }
            : null,
    };
}

// Every approved player with any XP: their lifetime scan count, lifetime
// tokens earned and the XP the two make (lib/level.ts). The XP constants are
// numbers from code, not input.
const PLAYERS = `players AS (
    SELECT u.id, u.name,
        coalesce(s.n, 0) AS scans,
        coalesce(a."lifetimeEarned", 0) AS earned,
        coalesce(s.n, 0)::bigint * ${Number(XP_PER_SCAN)}
            + coalesce(a."lifetimeEarned", 0)::bigint * ${Number(XP_PER_TOKEN)} AS xp
    FROM "user" u
    LEFT JOIN (
        SELECT "userId", count(*)::int AS n
        FROM scan_completion
        GROUP BY "userId"
    ) s ON s."userId" = u.id
    LEFT JOIN token_account a ON a."userId" = u.id
    WHERE u.approved AND (s.n > 0 OR a."lifetimeEarned" > 0)
)`;

/**
 * Players by level: the XP from every 3D scan they have ever finished and
 * every token they have ever earned (see lib/level.ts). Players on the same
 * level share a rank and are listed by XP, then by name. Players with no XP
 * yet are left off.
 */
export async function topLevels(viewerId: string): Promise<Leaderboard> {
    const rows = await db.$queryRawUnsafe<
        {
            name: string;
            scans: number;
            earned: number;
            place: number;
            you: boolean;
        }[]
    >(
        `WITH ${PLAYERS},
        ranked AS (
            SELECT name, scans, earned, id = $1 AS you,
                row_number() OVER (ORDER BY xp DESC, lower(name) COLLATE "C", id COLLATE "C")::int AS place
            FROM players
        )
        SELECT name, scans, earned, place, you
        FROM ranked
        WHERE place <= $2 OR you
        ORDER BY place`,
        viewerId,
        LIMIT,
    );

    // Sorted by XP, so the levels never go up the list and everyone on a
    // higher level is above: players on the same level share a rank.
    const top = rows
        .filter((r) => r.place <= LIMIT)
        .map((r) => {
            const level = levelFor(r.scans, r.earned);
            return {
                name: r.name,
                detail: level.title,
                count: level.level,
                you: r.you,
            };
        });

    const mine = rows.find((r) => r.place > LIMIT);
    let you: Standing | null = null;
    if (mine) {
        // Rank by level: one more than the players on a higher level, who
        // are those with at least the XP the next level starts at.
        const { level } = levelFor(mine.scans, mine.earned);
        const next = xpToReachLevel(level + 1);
        const [counts] = await db.$queryRawUnsafe<
            { above: number; same: number }[]
        >(
            `WITH ${PLAYERS}
            SELECT
                count(*) FILTER (WHERE xp >= $1)::int AS above,
                count(*) FILTER (WHERE xp >= $2 AND xp < $1)::int AS same
            FROM players`,
            next,
            xpToReachLevel(level),
        );
        you = {
            rank: counts.above + 1,
            tied: counts.same > 1,
            count: level,
        };
    }
    return { rows: ranked(top), you };
}

// Gives rows with equal counts the same rank, as a scoreboard does. The rows
// are already sorted by count, highest first.
function ranked<T extends { count: number }>(
    rows: T[],
): (T & { rank: number })[] {
    return rows.map((row, i) => {
        let first = i;
        while (first > 0 && rows[first - 1].count === row.count) first--;
        return { ...row, rank: first + 1 };
    });
}

/**
 * Players with the most 3D scans ever finished. This counts the lifetime
 * record (ScanCompletion), not the scans kept now, so deleting a scan to make
 * room for a new one never drops a player down the board.
 */
export function topScanners(viewerId: string): Promise<Leaderboard> {
    return rankBoard(
        `SELECT u.id, u.name, NULL::text AS detail, count(*)::int AS n,
            u.id = $1 AS you
        FROM scan_completion c
        JOIN "user" u ON u.id = c."userId"
        WHERE u.approved
        GROUP BY u.id`,
        viewerId,
    );
}

/**
 * Players holding the most tokens right now: their balance, which goes down
 * when they spend. (Lifetime tokens earned count towards levels instead.)
 */
export function highRollers(viewerId: string): Promise<Leaderboard> {
    return rankBoard(
        `SELECT u.id, u.name, NULL::text AS detail, a.balance AS n,
            u.id = $1 AS you
        FROM token_account a
        JOIN "user" u ON u.id = a."userId"
        WHERE u.approved AND a.balance > 0`,
        viewerId,
    );
}

/**
 * Claimed stalls with the most items on display. A stall shows only items
 * from the store it was claimed for, and giving a stall up takes its items
 * off display, so a claimed store's placed items are what is on display in
 * its stall. Stalls with nothing on display are left off.
 */
export async function busiestStalls(viewerId: string): Promise<Leaderboard> {
    const board = await rankBoard(
        `SELECT c."stallId" AS id, s.name, c."stallId" AS detail,
            count(*)::int AS n, c."userId" = $1 AS you
        FROM stall_claim c
        JOIN "user" u ON u.id = c."userId"
        JOIN store s ON s.id = c."storeId"
        JOIN item i ON i."storeId" = c."storeId"
        JOIN item_placement p ON p."itemId" = i.id
        WHERE u.approved
        GROUP BY c."stallId", s.id`,
        viewerId,
        true,
    );
    // "stall-4" is shown as "Stall 4", as on its sign in the mall.
    const stall = <T extends { detail?: string }>(row: T): T => ({
        ...row,
        detail: row.detail?.replace(/^stall-/, "Stall "),
    });
    return {
        rows: board.rows.map(stall),
        you: board.you && stall(board.you),
    };
}

/**
 * Items on the most wishlists right now, counting saves by approved members.
 * An item is "yours" if you sell it; when none of yours makes the top rows,
 * the standing is your most saved item's.
 */
export function mostWishlisted(viewerId: string): Promise<Leaderboard> {
    return rankBoard(
        `SELECT i.id, i.name, s.name AS detail, count(*)::int AS n,
            s."ownerId" = $1 AS you
        FROM wishlist_item w
        JOIN "user" saver ON saver.id = w."userId"
        JOIN item i ON i.id = w."itemId"
        JOIN store s ON s.id = i."storeId"
        JOIN "user" seller ON seller.id = s."ownerId"
        WHERE saver.approved AND seller.approved
        GROUP BY i.id, s.id`,
        viewerId,
        true,
    );
}

const recentBoards = shortCache<{
    levels: Leaderboard;
    scanners: Leaderboard;
    rollers: Leaderboard;
    stalls: Leaderboard;
    wishlisted: Leaderboard;
}>(BOARDS_FRESH_MS);

/**
 * Every board for one viewer, as the page shows them. Each board counts
 * across a whole table, so a viewer's boards are reused for BOARDS_FRESH_MS:
 * reloading the page again and again does not count them again each time.
 */
export function allBoards(viewerId: string) {
    return recentBoards(viewerId, async () => {
        const [levels, scanners, rollers, stalls, wishlisted] =
            await Promise.all([
                topLevels(viewerId),
                topScanners(viewerId),
                highRollers(viewerId),
                busiestStalls(viewerId),
                mostWishlisted(viewerId),
            ]);
        return { levels, scanners, rollers, stalls, wishlisted };
    });
}
