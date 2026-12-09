import {
    levelFor,
    rankTitle,
    XP_PER_SCAN,
    XP_PER_TOKEN,
    xpToReachLevel,
} from "../src/lib/level";
import assert from "node:assert/strict";
import { test } from "node:test";

// The rules written out the slow way: add up each level's cost in turn.
function slowLevel(xp: number) {
    let level = 1;
    let reached = 0;
    for (;;) {
        const cost = 100 + 25 * (level - 1);
        if (reached + cost > xp) return { level, reached, cost };
        reached += cost;
        level++;
    }
}

test("a new player is level 1 with nothing towards level 2", () => {
    assert.deepEqual(levelFor(0, 0), {
        level: 1,
        xp: 0,
        xpIntoLevel: 0,
        xpForNextLevel: 100,
        title: "Window Shopper",
    });
});

test("a scan is 100 XP and a token is 2 XP", () => {
    assert.equal(XP_PER_SCAN, 100);
    assert.equal(XP_PER_TOKEN, 2);
    assert.equal(levelFor(1, 0).xp, 100);
    assert.equal(levelFor(0, 1).xp, 2);
    assert.equal(levelFor(3, 45).xp, 390);
    // Five daily grants of 10 tokens are worth one scan.
    assert.deepEqual(levelFor(0, 50), levelFor(1, 0));
});

test("level 2 comes with the first scan or the fifth daily visit", () => {
    assert.equal(levelFor(1, 0).level, 2);
    assert.equal(levelFor(0, 40).level, 1);
    assert.equal(levelFor(0, 50).level, 2);
});

test("the documented thresholds", () => {
    assert.equal(xpToReachLevel(1), 0);
    assert.equal(xpToReachLevel(2), 100);
    assert.equal(xpToReachLevel(3), 225);
    assert.equal(xpToReachLevel(5), 550);
    assert.equal(xpToReachLevel(10), 1_800);
    assert.equal(xpToReachLevel(25), 9_300);
    assert.equal(xpToReachLevel(50), 34_300);
    // The table's "scans alone" and "daily visits alone" columns: the fewest
    // that reach the level, and one fewer falls short.
    for (const [level, scans, visits] of [
        [2, 1, 5],
        [5, 6, 28],
        [10, 18, 90],
        [25, 93, 465],
        [50, 343, 1_715],
    ]) {
        assert.equal(levelFor(scans, 0).level, level);
        assert.equal(levelFor(scans - 1, 0).level, level - 1);
        assert.equal(levelFor(0, visits * 10).level, level);
        assert.equal(levelFor(0, (visits - 1) * 10).level, level - 1);
    }
});

test("each level costs 25 XP more than the one before", () => {
    for (let level = 1; level < 500; level++)
        assert.equal(
            xpToReachLevel(level + 1) - xpToReachLevel(level),
            100 + 25 * (level - 1),
        );
});

test("exactly on a threshold is the higher level; one XP short is not", () => {
    // Tokens move XP by 2, so use them to land on and either side of each
    // threshold (every threshold is a multiple of 25: odd ones are stepped
    // over, from one XP below to one above).
    for (let level = 2; level <= 2_000; level++) {
        const at = xpToReachLevel(level);
        const cost = xpToReachLevel(level + 1) - at;
        if (at % 2 === 0) {
            assert.deepEqual(levelFor(0, at / 2), {
                level,
                xp: at,
                xpIntoLevel: 0,
                xpForNextLevel: cost,
                title: rankTitle(level),
            });
            const below = levelFor(0, at / 2 - 1);
            assert.equal(below.level, level - 1);
            assert.equal(below.xpIntoLevel, below.xpForNextLevel - 2);
        } else {
            const below = levelFor(0, (at - 1) / 2);
            assert.equal(below.level, level - 1);
            assert.equal(below.xpIntoLevel, below.xpForNextLevel - 1);
            const above = levelFor(0, (at + 1) / 2);
            assert.equal(above.level, level);
            assert.equal(above.xpIntoLevel, 1);
        }
    }
    // Scans land on a threshold whenever it is a multiple of 100.
    assert.equal(xpToReachLevel(10), 1_800);
    assert.equal(levelFor(18, 0).level, 10);
    assert.equal(levelFor(18, 0).xpIntoLevel, 0);
    assert.equal(levelFor(17, 49).level, 9);
    assert.equal(levelFor(17, 50).level, 10);
});

test("matches the rules added up one level at a time", () => {
    for (let tokens = 0; tokens <= 30_000; tokens++) {
        const got = levelFor(0, tokens);
        const want = slowLevel(tokens * 2);
        assert.equal(got.level, want.level, `${tokens} tokens`);
        assert.equal(got.xpIntoLevel, tokens * 2 - want.reached);
        assert.equal(got.xpForNextLevel, want.cost);
    }
    for (let scans = 0; scans <= 2_000; scans++)
        for (const tokens of [0, 1, 7, 49, 50, 1_234]) {
            const got = levelFor(scans, tokens);
            const want = slowLevel(scans * 100 + tokens * 2);
            assert.equal(got.level, want.level, `${scans} scans, ${tokens}`);
            assert.equal(got.xp - got.xpIntoLevel, want.reached);
        }
});

test("progress always lies within the level", () => {
    for (let scans = 0; scans <= 400; scans++)
        for (let tokens = 0; tokens <= 400; tokens += 7) {
            const { level, xp, xpIntoLevel, xpForNextLevel } = levelFor(
                scans,
                tokens,
            );
            assert.ok(Number.isInteger(level) && level >= 1);
            assert.ok(xpIntoLevel >= 0 && xpIntoLevel < xpForNextLevel);
            assert.equal(xp, xpToReachLevel(level) + xpIntoLevel);
        }
});

test("more scans or more tokens never lower the level", () => {
    for (let scans = 0; scans <= 150; scans++)
        for (let tokens = 0; tokens <= 600; tokens++) {
            const here = levelFor(scans, tokens);
            const moreScans = levelFor(scans + 1, tokens);
            const moreTokens = levelFor(scans, tokens + 1);
            assert.ok(moreScans.level >= here.level);
            assert.ok(moreScans.xp > here.xp);
            assert.ok(moreTokens.level >= here.level);
            assert.ok(moreTokens.xp > here.xp);
        }
    // And across a wide range, in big uneven steps.
    let last = levelFor(0, 0);
    for (let n = 1; n < 2_000_000_000; n = Math.ceil(n * 1.37)) {
        const next = levelFor(n, n);
        assert.ok(next.level >= last.level);
        last = next;
    }
});

test("large values stay exact", () => {
    // The most tokens a 32-bit column holds, and a great many scans.
    for (const [scans, tokens] of [
        [0, 2_147_483_647],
        [1_000_000, 2_147_483_647],
        [1_000_000_000, 0],
        [1_000_000_000_000, 1_000_000_000_000],
    ]) {
        const { level, xp, xpIntoLevel, xpForNextLevel } = levelFor(
            scans,
            tokens,
        );
        assert.equal(xp, 100 * scans + 2 * tokens);
        assert.ok(Number.isSafeInteger(xpToReachLevel(level + 1)));
        assert.ok(xpToReachLevel(level) <= xp);
        assert.ok(xpToReachLevel(level + 1) > xp);
        assert.equal(xpIntoLevel, xp - xpToReachLevel(level));
        assert.equal(
            xpForNextLevel,
            xpToReachLevel(level + 1) - xpToReachLevel(level),
        );
    }
    assert.equal(levelFor(0, 2_147_483_647).level, 18_533);
    // Beyond the limit nothing more is counted, and nothing breaks.
    assert.deepEqual(
        levelFor(Number.MAX_SAFE_INTEGER, Number.POSITIVE_INFINITY),
        levelFor(1_000_000_000_000, 1_000_000_000_000),
    );
});

test("anything that is not a count is treated as zero or rounded down", () => {
    assert.deepEqual(levelFor(-3, -50), levelFor(0, 0));
    assert.deepEqual(levelFor(Number.NaN, Number.NaN), levelFor(0, 0));
    assert.deepEqual(levelFor(2.9, 10.9), levelFor(2, 10));
    assert.deepEqual(levelFor(-1, 50), levelFor(0, 50));
});

test("rank titles follow the level bands", () => {
    const bands = [
        [1, 4, "Window Shopper"],
        [5, 9, "Bargain Hunter"],
        [10, 19, "Treasure Seeker"],
        [20, 29, "Explorer"],
        [30, 39, "Vintage Hound"],
        [40, 49, "Curator"],
        [50, 10_000, "Mall Legend"],
    ] as const;
    for (const [from, to, title] of bands) {
        assert.equal(rankTitle(from), title);
        assert.equal(rankTitle(to), title);
    }
    assert.equal(levelFor(6, 0).title, "Bargain Hunter");
    assert.equal(levelFor(5, 24).title, "Window Shopper");
    assert.equal(levelFor(5, 25).title, "Bargain Hunter");
});
