import {
    IconBuildingStore,
    IconCoins,
    IconCube,
    IconHeart,
} from "@tabler/icons-react";
import type { Metadata } from "next";
import Link from "next/link";
import { redirect } from "next/navigation";
import type { ReactNode } from "react";

import { PageHero, SectionHeading } from "@/components/mall";
import { rankTitle, XP_PER_SCAN, XP_PER_TOKEN } from "@/lib/level";
import { STALL_COUNT } from "@/lib/market/validation";
import { SCAN_MAX_PHOTOS, SCAN_MIN_PHOTOS } from "@/lib/scan-config";
import { getSessionDb } from "@/lib/session-db";
import { CASINO_DAILY_EARN_CAP, DAILY_GRANT } from "@/lib/tokens/procedures";

import { allBoards, type Leaderboard, type Standing } from "./data";

export const metadata: Metadata = {
    title: "Leaderboards",
    description:
        "The top players, scanners and token holders in the ThriftWalk mall, with its busiest stalls and most wishlisted items.",
};

type Unit = [singular: string, plural: string];

type Board = {
    title: string;
    text: string;
    /** Background and text classes for the icon's round badge. */
    color: string;
    icon: ReactNode;
    board: Leaderboard;
    unit: Unit;
    /** What a "you" row is called: "You" for a player, "Yours" for a thing. */
    mine: string;
    /** Shown under the rows when the viewer has nothing on this board. */
    absent: string;
    empty: { text: string; href: string; action: string };
};

const n = (value: number) => value.toLocaleString("en-US");

function countLabel(count: number, [singular, plural]: Unit) {
    return count === 1 ? singular : plural;
}

const ordinals = new Intl.PluralRules("en-US", { type: "ordinal" });
const suffixes: Record<string, string> = {
    one: "st",
    two: "nd",
    few: "rd",
    other: "th",
};
/** 1st, 2nd, 3rd, 4th, 11th, 21st... */
function ordinal(rank: number) {
    return `${n(rank)}${suffixes[ordinals.select(rank)] ?? "th"}`;
}

/** "14th", or "tied 14th" when someone else has the same count. */
function place(s: Standing) {
    return `${s.tied ? "tied " : ""}${ordinal(s.rank)}`;
}

// The level each rank title starts at, read from lib/level.ts so this list
// follows any change to the titles there.
function rankLadder(upTo = 200) {
    const ladder: { from: number; title: string }[] = [];
    for (let level = 1; level <= upTo; level++) {
        const title = rankTitle(level);
        if (ladder.at(-1)?.title !== title) ladder.push({ from: level, title });
    }
    return ladder;
}

// The plate a rank sits on: coral, teal and denim for the top three, like
// the stall numbers in the mall.
function rankPlate(rank: number) {
    if (rank === 1) return "bg-accent text-accent-content";
    if (rank === 2) return "bg-secondary text-secondary-content";
    if (rank === 3) return "bg-info text-info-content";
    return "bg-base-300 text-base-content";
}

export default async function Leaderboards() {
    // The proxy already requires sign-in; this also makes the page render per
    // request, so the rankings are current (to within BOARDS_FRESH_MS).
    const session = await getSessionDb();
    if (!session) redirect("/sign-in?redirect=/leaderboards");

    const { levels, scanners, rollers, stalls, wishlisted } = await allBoards(
        session.user.id,
    );

    const boards: Board[] = [
        {
            title: "Top scanners",
            text: "Players by 3D scans finished, counting ones they have since deleted.",
            color: "bg-secondary text-secondary-content",
            icon: <IconCube size={28} aria-hidden="true" />,
            board: scanners,
            unit: ["scan", "scans"],
            mine: "You",
            absent: "You are not on this board yet: it starts with your first finished 3D scan.",
            empty: {
                text: `No one has finished a 3D scan yet. Upload ${SCAN_MIN_PHOTOS} to ${SCAN_MAX_PHOTOS} photos of an item to make one.`,
                href: "/my-store/upload",
                action: "Scan an item",
            },
        },
        {
            title: "High rollers",
            text: "Players holding the most tokens right now.",
            color: "bg-accent text-accent-content",
            icon: <IconCoins size={28} aria-hidden="true" />,
            board: rollers,
            unit: ["token", "tokens"],
            mine: "You",
            absent: "You are not holding any tokens right now.",
            empty: {
                text: `No one is holding tokens yet. Every player gets ${DAILY_GRANT} free tokens the first time they enter the mall each day.`,
                href: "/play",
                action: "Play now",
            },
        },
        {
            title: "Busiest stalls",
            text: "Claimed stalls with the most items on display.",
            color: "bg-info text-info-content",
            icon: <IconBuildingStore size={28} aria-hidden="true" />,
            board: stalls,
            unit: ["item", "items"],
            mine: "Yours",
            absent: "You have no stall with items on display right now.",
            empty: {
                text: `No stall has items on display right now. Claim one of the mall’s ${STALL_COUNT} stalls in the game and set out your items.`,
                href: "/play",
                action: "Claim a stall",
            },
        },
        {
            title: "Most wishlisted",
            text: "Items on the most members’ wishlists right now.",
            color: "bg-neutral text-neutral-content",
            icon: <IconHeart size={28} aria-hidden="true" />,
            board: wishlisted,
            unit: ["save", "saves"],
            mine: "Yours",
            absent: "None of your items is on a wishlist yet.",
            empty: {
                text: "No one has wishlisted an item yet. In the mall, open an item on display and choose Add to wishlist.",
                href: "/play",
                action: "Walk the mall",
            },
        },
    ];

    return (
        <main>
            <PageHero
                eyebrow="High scores"
                title="Leaderboards"
                lead="The top 10 players by level, scans and tokens, the busiest stalls and the most wanted items. Updated every few seconds."
            />

            <TopPlayers board={levels} />

            <div className="tile-band" aria-hidden="true" />

            <section className="bg-base-100 py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <SectionHeading
                        eyebrow="Around the mall"
                        title="More boards"
                        lead="Your own row is highlighted. Outside the top 10, your place is shown under the board. Equal counts share a rank and are listed by name."
                        className="mb-12"
                    />
                    <ul className="grid grid-cols-1 gap-8 md:grid-cols-2">
                        {boards.map((b) => (
                            <li key={b.title}>
                                <BoardCard board={b} />
                            </li>
                        ))}
                    </ul>
                </div>
            </section>

            <section className="border-t-2 border-base-content bg-base-200 py-20">
                <div className="mx-auto max-w-6xl px-6 text-center">
                    <SectionHeading
                        center
                        title="Climb the boards"
                        lead="Scan your items, set them out in a stall and play your daily tokens in the casino."
                    />
                    <div className="mt-10 flex flex-wrap justify-center gap-4">
                        <a href="/play" className="btn btn-primary btn-lg">
                            Play now
                        </a>
                        <Link
                            href="/my-store/upload"
                            className="btn btn-secondary btn-lg"
                        >
                            Scan an item
                        </Link>
                        <Link
                            href="/my-store"
                            className="btn btn-outline btn-lg"
                        >
                            Open my store
                        </Link>
                    </div>
                </div>
            </section>
        </main>
    );
}

/**
 * The level board, drawn like an arcade high-score screen: neon lettering on
 * a sign board, which looks the same in both themes.
 */
function TopPlayers({ board }: { board: Leaderboard }) {
    const { rows, you } = board;
    const listed = rows.some((row) => row.you);
    const ladder = rankLadder();
    return (
        <section className="section-dark border-t-2 border-base-content py-20">
            <div className="mx-auto grid max-w-6xl grid-cols-1 gap-12 px-6 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)] lg:items-start">
                <div>
                    <SectionHeading
                        eyebrow="Top players"
                        title="Highest levels"
                        lead={`Every 3D scan you finish is worth ${n(XP_PER_SCAN)} XP and every token you earn is worth ${XP_PER_TOKEN}. A level never goes down: deleting a scan or spending tokens takes nothing away.`}
                    />
                    <ul className="mt-6 grid gap-2 text-sm opacity-90">
                        <li>
                            The {DAILY_GRANT} free tokens you get each day count
                            in full.
                        </li>
                        <li>
                            Casino winnings count up to {CASINO_DAILY_EARN_CAP}{" "}
                            tokens a day.
                        </li>
                        <li>
                            Players on the same level share a rank; more XP is
                            listed first.
                        </li>
                    </ul>
                    <h3 className="mt-8 font-sign text-xs font-bold uppercase tracking-[0.2em] opacity-80">
                        Rank titles
                    </h3>
                    <ol className="mt-3 flex flex-wrap gap-2">
                        {ladder.map((r) => (
                            <li
                                key={r.title}
                                className="rounded-md border border-current/30 px-2.5 py-1 font-sign text-xs"
                            >
                                <span className="opacity-70">Lv {r.from}</span>{" "}
                                <span className="font-bold">{r.title}</span>
                            </li>
                        ))}
                    </ol>
                    <p className="mt-8">
                        <Link
                            href="/profile"
                            className="link link-hover font-semibold text-[var(--neon-teal)]"
                        >
                            See your level and XP on your profile
                        </Link>
                    </p>
                </div>

                <div className="rounded-box border-2 border-secondary bg-[var(--sign-board)] p-5 text-[#f4f1de] shadow-[0_0_28px_rgb(0_168_150/0.25)] sm:p-7">
                    <div className="flex items-baseline justify-between gap-4 border-b border-dashed border-[var(--neon-teal)]/40 pb-3 font-sign text-xs font-bold uppercase tracking-[0.2em] text-[var(--neon-teal)]">
                        <span>Rank / Player</span>
                        <span>Level</span>
                    </div>
                    {rows.length === 0 ? (
                        <div className="py-12 text-center">
                            <p className="neon-flicker font-sign text-2xl font-bold uppercase tracking-[0.18em] text-[var(--neon-coral)] [text-shadow:0_0_12px_rgb(255_75_75/0.6)]">
                                Insert coin
                            </p>
                            <p className="mx-auto mt-4 max-w-sm text-sm opacity-80">
                                No one has earned XP yet. Finish a 3D scan or
                                collect your daily tokens to take the top spot.
                            </p>
                        </div>
                    ) : (
                        <ol aria-label="Top players by level">
                            {rows.map((row, i) => (
                                <li
                                    // Names can repeat and ranks can tie; the
                                    // position in the list is unique.
                                    // biome-ignore lint/suspicious/noArrayIndexKey: the order is fixed for the render
                                    key={i}
                                    className={`flex items-center gap-3 border-b border-dashed border-[#f4f1de]/15 py-3 font-sign last:border-b-0 sm:gap-4 ${
                                        row.you
                                            ? "-mx-3 rounded-md bg-[var(--neon-teal)]/15 px-3"
                                            : ""
                                    }`}
                                >
                                    <span
                                        className={`w-8 shrink-0 text-lg font-bold tabular-nums ${
                                            row.rank === 1
                                                ? "text-[var(--neon-coral)]"
                                                : "text-[var(--neon-teal)]"
                                        }`}
                                    >
                                        <span className="sr-only">Rank </span>
                                        {String(row.rank).padStart(2, "0")}
                                    </span>
                                    <span className="min-w-0 flex-1">
                                        <span className="flex items-center gap-2">
                                            <span
                                                className="truncate text-base font-bold uppercase tracking-wider"
                                                title={row.name}
                                            >
                                                {row.name}
                                            </span>
                                            {row.you && <YouTag label="You" />}
                                        </span>
                                        {row.detail && (
                                            <span
                                                className="block truncate text-xs uppercase tracking-wider text-[#f4f1de]/70"
                                                title={row.detail}
                                            >
                                                {row.detail}
                                            </span>
                                        )}
                                    </span>
                                    <span className="shrink-0 text-right">
                                        <span className="text-xs uppercase text-[#f4f1de]/70">
                                            Lv{" "}
                                        </span>
                                        <span className="sr-only">
                                            (level){" "}
                                        </span>
                                        <span className="text-2xl font-bold tabular-nums text-[var(--neon-coral)]">
                                            {n(row.count)}
                                        </span>
                                    </span>
                                </li>
                            ))}
                        </ol>
                    )}
                    {rows.length > 0 && !listed && (
                        <p className="mt-3 border-t border-dashed border-[var(--neon-teal)]/40 pt-3 font-sign text-sm uppercase tracking-wider">
                            {you ? (
                                <>
                                    <span className="font-bold text-[var(--neon-teal)]">
                                        You:
                                    </span>{" "}
                                    {place(you)}, level {n(you.count)}
                                </>
                            ) : (
                                <span className="text-[#f4f1de]/70">
                                    You have no XP yet.
                                </span>
                            )}
                        </p>
                    )}
                </div>
            </div>
        </section>
    );
}

function YouTag({ label }: { label: string }) {
    return (
        <span className="shrink-0 rounded bg-accent px-1.5 py-0.5 font-sign text-[0.65rem] font-bold uppercase tracking-widest text-accent-content">
            {label}
        </span>
    );
}

function BoardCard({ board: b }: { board: Board }) {
    const { rows, you } = b.board;
    const listed = rows.some((row) => row.you);
    return (
        <article className="card card-border hard-shadow-sm h-full border-base-content bg-base-200">
            <div className="card-body gap-5">
                <header className="flex items-center gap-4">
                    <div
                        className={`grid size-12 shrink-0 place-items-center rounded-full border-2 border-base-content ${b.color}`}
                    >
                        {b.icon}
                    </div>
                    <div className="min-w-0 flex-1">
                        <h3 className="font-display text-2xl font-extrabold">
                            {b.title}
                        </h3>
                        <p className="text-sm opacity-80">{b.text}</p>
                    </div>
                </header>

                {rows.length === 0 ? (
                    <div className="flex flex-1 flex-col items-center justify-center gap-4 rounded-box border-2 border-dashed border-base-content/40 bg-base-100 px-6 py-8 text-center">
                        <p className="sign sign-teal text-xs">Board open</p>
                        <p className="max-w-xs text-sm opacity-80">
                            {b.empty.text}
                        </p>
                        {/* A plain link: /play is a route handler that
                            redirects to the game, not a page. */}
                        <a href={b.empty.href} className="btn min-h-11">
                            {b.empty.action}
                        </a>
                    </div>
                ) : (
                    <ol
                        // grid-cols-1 lets a row be narrower than its name,
                        // which is then cut short instead of the page growing.
                        className="grid grid-cols-1 gap-2"
                        aria-label={`${b.title} rankings`}
                    >
                        {rows.map((row, i) => (
                            <li
                                // Names can repeat and ranks can tie; the
                                // position in the list is unique.
                                // biome-ignore lint/suspicious/noArrayIndexKey: the order is fixed for the render
                                key={i}
                                className={`flex items-center gap-3 rounded-box border-2 px-3 py-2.5 ${
                                    row.you
                                        ? "border-base-content bg-secondary text-secondary-content"
                                        : "border-base-content/80 bg-base-100"
                                }`}
                            >
                                <span
                                    className={`grid h-9 min-w-9 shrink-0 place-items-center rounded-md border-2 border-base-content px-1 font-sign font-bold tabular-nums ${rankPlate(row.rank)}`}
                                >
                                    <span className="sr-only">Rank </span>
                                    {String(row.rank).padStart(2, "0")}
                                </span>
                                <span className="min-w-0 flex-1">
                                    <span className="flex items-center gap-2">
                                        <span
                                            className="truncate font-semibold"
                                            title={row.name}
                                        >
                                            {row.name}
                                        </span>
                                        {row.you && <YouTag label={b.mine} />}
                                    </span>
                                    {row.detail && (
                                        <span
                                            className="block truncate text-xs opacity-75"
                                            title={row.detail}
                                        >
                                            {row.detail}
                                        </span>
                                    )}
                                </span>
                                <span className="shrink-0 text-right font-sign tabular-nums">
                                    <span className="text-lg font-bold">
                                        {n(row.count)}
                                    </span>{" "}
                                    <span className="text-xs uppercase opacity-75">
                                        {countLabel(row.count, b.unit)}
                                    </span>
                                </span>
                            </li>
                        ))}
                    </ol>
                )}
                {rows.length > 0 && !listed && (
                    <p className="border-t-2 border-dashed border-base-content/30 pt-3 text-sm">
                        {you ? (
                            <>
                                <span className="font-semibold">{b.mine}:</span>{" "}
                                {you.name && (
                                    <span className="break-words">
                                        {you.name}
                                        {you.detail && ` (${you.detail})`},{" "}
                                    </span>
                                )}
                                {place(you)}, {n(you.count)}{" "}
                                {countLabel(you.count, b.unit)}
                            </>
                        ) : (
                            <span className="opacity-80">{b.absent}</span>
                        )}
                    </p>
                )}
            </div>
        </article>
    );
}
