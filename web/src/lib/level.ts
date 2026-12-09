// A player's level, worked out from two things they have done:
//
//   XP = 100 × 3D scans ever completed + 2 × lifetime tokens earned
//
// A scan is the main achievement (photographing a real item), so one scan is
// worth as much as five daily visits: the daily grant is 10 tokens, so a visit
// is worth 20 XP.
//
// A level never goes down, because both counts only ever go up. Every scan a
// player has finished counts, including ones they have since deleted, so
// deleting a scan never lowers a level. Lifetime tokens earned, not the
// balance, is what counts, so spending or losing tokens never lowers one
// either.
//
// Everyone starts at level 1 with 0 XP. Going from level n to n + 1 takes
// 100 + 25 × (n − 1) XP: 100, then 125, then 150, and so on, so early levels
// come quickly and each later one takes a little longer. The total XP needed
// to reach level L is therefore
//
//   25 × (L − 1) × (L + 6) / 2
//
// There is no top level.
//
//   Level   Total XP   Scans alone   Daily visits alone
//       2        100             1                    5
//       5        550             6                   28
//      10      1,800            18                   90
//      25      9,300            93                  465
//      50     34,300           343                1,715
//
// Someone who scans three items a week and visits daily earns 440 XP a week:
// level 5 in the second week, level 10 after a month, level 25 in about five
// months and level 50 in about a year and a half.
//
// The level itself is not stored: it is recomputed from the two counts
// whenever it is shown. Both counts are kept in the database. It records each
// scan the first time the scan is completed, and keeps that record when the
// scan is deleted (countLifetimeCompletedScans in completed-scans.ts); the
// token account holds the lifetime total of tokens earned.
//
// Everything here is whole-number arithmetic, so a player exactly on a
// threshold is always on the higher level.

/** XP for each 3D scan ever completed, whether or not it was kept. */
export const XP_PER_SCAN = 100;
/** XP for each token ever earned (the daily grant and casino winnings). */
export const XP_PER_TOKEN = 2;

// Counts above this are treated as this, which keeps every sum below exact in
// a JavaScript number. Token totals are 32-bit columns, far below it.
const MAX_COUNT = 1_000_000_000_000;

// The rank shown beside the level number, by the level it starts at.
const RANKS = [
    { from: 1, title: "Window Shopper" },
    { from: 5, title: "Bargain Hunter" },
    { from: 10, title: "Treasure Seeker" },
    { from: 20, title: "Explorer" },
    { from: 30, title: "Vintage Hound" },
    { from: 40, title: "Curator" },
    { from: 50, title: "Mall Legend" },
] as const;

export type Level = {
    /** 1 for a new player, with no upper limit. */
    level: number;
    /** All the XP the player has. */
    xp: number;
    /** XP gained since reaching this level: 0 to xpForNextLevel − 1. */
    xpIntoLevel: number;
    /** XP between this level and the next, so progress is xpIntoLevel of it. */
    xpForNextLevel: number;
    /** The rank for this level, e.g. "Bargain Hunter". */
    title: string;
};

// A whole number from 0 to MAX_COUNT; anything that is not a count is 0.
function count(value: number): number {
    if (!(value > 0)) return 0;
    return Math.min(Math.floor(value), MAX_COUNT);
}

/** The total XP at which a player reaches `level` (0 for level 1). */
export function xpToReachLevel(level: number): number {
    // One of the two factors is always even, so the division is exact.
    return (25 * (level - 1) * (level + 6)) / 2;
}

/** The rank for a level, e.g. "Explorer" for levels 20 to 29. */
export function rankTitle(level: number): string {
    let title: string = RANKS[0].title;
    for (const rank of RANKS) if (level >= rank.from) title = rank.title;
    return title;
}

/**
 * The level of a player who has completed this many 3D scans in their
 * lifetime (deleted ones included) and earned this many tokens in their
 * lifetime (see the top of this file for the rules).
 */
export function levelFor(
    lifetimeCompletedScans: number,
    lifetimeTokensEarned: number,
): Level {
    const xp =
        XP_PER_SCAN * count(lifetimeCompletedScans) +
        XP_PER_TOKEN * count(lifetimeTokensEarned);
    // The square root only gives a first guess, which may be one out; the
    // loops settle it against the exact thresholds.
    let level = Math.max(
        1,
        Math.floor((Math.sqrt(49 + (8 * xp) / 25) - 5) / 2),
    );
    while (xpToReachLevel(level + 1) <= xp) level++;
    while (level > 1 && xpToReachLevel(level) > xp) level--;
    const reached = xpToReachLevel(level);
    return {
        level,
        xp,
        xpIntoLevel: xp - reached,
        xpForNextLevel: xpToReachLevel(level + 1) - reached,
        title: rankTitle(level),
    };
}
