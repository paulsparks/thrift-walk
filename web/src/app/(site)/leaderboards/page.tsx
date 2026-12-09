import {
    IconCube,
    IconHeart,
    IconShoppingBag,
    IconTrophy,
    IconWalk,
} from "@tabler/icons-react";
import Link from "next/link";
import { redirect } from "next/navigation";
import type { ReactNode } from "react";

import { getSessionDb } from "@/lib/session-db";

import { type LeaderboardRow, mostWishlisted, topScanners } from "./data";

export const metadata = {
    title: "Leaderboards | ThriftWalk",
    description:
        "See the top sellers, scanners and explorers in the ThriftWalk market.",
};

type Board = {
    title: string;
    text: string;
    color: string;
    icon: ReactNode;
} & (
    | {
          // Ranked from real data.
          rows: LeaderboardRow[];
          unit: [singular: string, plural: string];
          empty: string;
      }
    | {
          // Needs data the app does not record yet (sales, stall visits).
          // Shows an empty state rather than made-up names.
          rows: null;
      }
);

const placeholderRows = [1, 2, 3];

function countLabel(count: number, [singular, plural]: [string, string]) {
    return `${count.toLocaleString("en-US")} ${count === 1 ? singular : plural}`;
}

export default async function Leaderboards() {
    // The proxy already requires sign-in; this also makes the page render per
    // request, so the rankings are current.
    const session = await getSessionDb();
    if (!session) redirect("/sign-in?redirect=/leaderboards");

    const [scanners, wishlisted] = await Promise.all([
        topScanners(),
        mostWishlisted(),
    ]);

    const boards: Board[] = [
        {
            title: "Top scanners",
            text: "Players ranked by finished 3D scans.",
            color: "bg-accent text-accent-content",
            icon: <IconCube size={32} aria-hidden="true" />,
            rows: scanners,
            unit: ["scan", "scans"],
            empty: "No finished scans yet. Be the first on the board.",
        },
        {
            title: "Most wishlisted",
            text: "Items the most players have saved.",
            color: "bg-info text-info-content",
            icon: <IconHeart size={32} aria-hidden="true" />,
            rows: wishlisted,
            unit: ["save", "saves"],
            empty: "No one has wishlisted an item yet.",
        },
        {
            title: "Top sellers",
            text: "Stores ranked by completed sales.",
            color: "bg-secondary text-secondary-content",
            icon: <IconShoppingBag size={32} aria-hidden="true" />,
            rows: null,
        },
        {
            title: "Explorers",
            text: "Players ranked by stalls visited.",
            color: "bg-base-100 text-base-content",
            icon: <IconWalk size={32} aria-hidden="true" />,
            rows: null,
        },
    ];

    return (
        <main>
            <section className="border-b-2 border-base-content bg-base-200 py-16 lg:py-24">
                <div className="mx-auto max-w-4xl px-6 text-center">
                    <div className="mx-auto mb-6 grid size-20 place-items-center rounded-full border-2 border-base-content bg-secondary text-secondary-content">
                        <IconTrophy size={40} aria-hidden="true" />
                    </div>
                    <h1 className="font-display text-5xl font-extrabold leading-tight tracking-tight sm:text-6xl lg:text-7xl">
                        Leaderboards
                    </h1>
                    <p className="mx-auto mt-6 max-w-2xl text-xl opacity-80">
                        The market’s top scanners and most wanted finds. More
                        boards are on the way.
                    </p>
                </div>
            </section>

            <section className="py-20">
                <div className="mx-auto max-w-6xl px-6">
                    <h2 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                        The boards
                    </h2>
                    <p className="mt-3 mb-12 max-w-lg opacity-80">
                        The top 10 on each board, updated every time you load
                        the page.
                    </p>
                    <ul className="grid gap-6 md:grid-cols-2">
                        {boards.map((b) => (
                            <li
                                key={b.title}
                                className="card card-border border-base-content bg-base-200"
                            >
                                <div className="card-body gap-5">
                                    <div className="flex items-center gap-4">
                                        <div
                                            className={`grid size-14 shrink-0 place-items-center rounded-full border-2 border-base-content ${b.color}`}
                                        >
                                            {b.icon}
                                        </div>
                                        <div className="min-w-0 flex-1">
                                            <h3 className="font-display text-2xl font-extrabold">
                                                {b.title}
                                            </h3>
                                            <p className="opacity-80">
                                                {b.text}
                                            </p>
                                        </div>
                                        {b.rows === null && (
                                            <span className="badge badge-accent shrink-0 self-start font-display font-extrabold">
                                                Coming soon
                                            </span>
                                        )}
                                    </div>
                                    {b.rows === null ? (
                                        <ol
                                            className="grid gap-2"
                                            aria-label={`${b.title} rankings (coming soon)`}
                                        >
                                            {placeholderRows.map((rank) => (
                                                <li
                                                    key={rank}
                                                    className="flex items-center gap-3 rounded-box border-2 border-dashed border-base-content/40 px-4 py-3"
                                                >
                                                    <span className="font-display text-lg font-extrabold opacity-60">
                                                        {rank}
                                                    </span>
                                                    <span className="opacity-60">
                                                        Spot open
                                                    </span>
                                                </li>
                                            ))}
                                        </ol>
                                    ) : b.rows.length === 0 ? (
                                        <p className="rounded-box border-2 border-dashed border-base-content/40 p-8 text-center opacity-70">
                                            {b.empty}
                                        </p>
                                    ) : (
                                        <ol
                                            className="grid gap-2"
                                            aria-label={`${b.title} rankings`}
                                        >
                                            {b.rows.map((row, i) => (
                                                <li
                                                    // Names can repeat; rank is unique.
                                                    // biome-ignore lint/suspicious/noArrayIndexKey: rank order is stable
                                                    key={i}
                                                    className="flex items-center gap-3 rounded-box border-2 border-base-content bg-base-100 px-4 py-3"
                                                >
                                                    <span className="w-6 shrink-0 font-display text-lg font-extrabold">
                                                        {i + 1}
                                                    </span>
                                                    <span className="min-w-0 flex-1 truncate font-semibold">
                                                        {row.name}
                                                    </span>
                                                    <span className="badge badge-outline shrink-0 border-dashed">
                                                        {countLabel(
                                                            row.count,
                                                            b.unit,
                                                        )}
                                                    </span>
                                                </li>
                                            ))}
                                        </ol>
                                    )}
                                </div>
                            </li>
                        ))}
                    </ul>
                </div>
            </section>

            <section className="border-t-2 border-base-content bg-neutral py-20 text-neutral-content">
                <div className="mx-auto max-w-6xl px-6 text-center">
                    <h2 className="font-display text-4xl font-extrabold tracking-tight sm:text-5xl">
                        Climb the boards
                    </h2>
                    <p className="mx-auto mt-3 max-w-lg opacity-80">
                        Scan your finds, open a stall and walk the market.
                    </p>
                    <div className="mt-10 flex flex-wrap justify-center gap-4">
                        <Link
                            href="/my-store/upload"
                            className="btn btn-secondary btn-lg"
                        >
                            Scan an item
                        </Link>
                        <Link
                            href="/my-store"
                            className="btn btn-accent btn-lg"
                        >
                            Open my store
                        </Link>
                    </div>
                </div>
            </section>
        </main>
    );
}
