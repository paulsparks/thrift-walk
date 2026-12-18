import { getHomeStats, type HomeStats } from "@/lib/home-stats";

type Stat = { value: string; label: string; note?: string; tone: string };

function count(n: number) {
    return n.toLocaleString("en-US");
}

function plural(n: number, one: string, many: string) {
    return n === 1 ? one : many;
}

/** Turns the counts into the tiles to show, leaving out any that are zero. */
function toStats(s: HomeStats): Stat[] {
    const stats: Stat[] = [];

    const open = s.stallCount - s.stallsClaimed;
    if (s.stallsClaimed === 0)
        stats.push({
            value: count(s.stallCount),
            label: "stalls, all free to claim right now",
            tone: "text-[var(--neon-teal)]",
        });
    else if (open === 0)
        stats.push({
            value: count(s.stallCount),
            label: "stalls, all taken right now",
            tone: "text-[var(--neon-teal)]",
        });
    else
        stats.push({
            value: count(open),
            label: `of ${count(s.stallCount)} stalls free to claim right now`,
            tone: "text-[var(--neon-teal)]",
        });

    if (s.itemsInStores > 0)
        stats.push({
            value: count(s.itemsInStores),
            label: `${plural(s.itemsInStores, "item", "items")} in members' stores`,
            note:
                s.itemsOnDisplay > 0
                    ? `${count(s.itemsOnDisplay)} set out in the mall now`
                    : undefined,
            tone: "text-[var(--neon-coral)]",
        });

    if (s.scansFinished > 0)
        stats.push({
            value: count(s.scansFinished),
            label: `3D ${plural(s.scansFinished, "scan", "scans")} finished`,
            tone: "text-[var(--neon-teal)]",
        });

    if (s.members > 0)
        stats.push({
            value: count(s.members),
            label: plural(s.members, "member", "members"),
            tone: "text-[var(--neon-coral)]",
        });

    return stats;
}

/**
 * The mall's numbers, read from the database on every request. Renders
 * nothing if the database can't be reached.
 */
export async function LiveStats() {
    const data = await getHomeStats();
    if (!data) return null;
    const stats = toStats(data);

    return (
        <section
            aria-labelledby="live-heading"
            className="section-dark border-b-2 border-base-content"
        >
            <div className="mx-auto max-w-6xl px-6 py-10">
                <h2 id="live-heading" className="sign sign-teal text-xs">
                    The mall right now
                </h2>
                <dl className="mt-6 grid grid-cols-2 gap-4 lg:grid-cols-4">
                    {stats.map((stat) => (
                        <div
                            key={stat.label}
                            className="flex flex-col-reverse justify-end rounded-box border-2 border-secondary bg-[var(--sign-board)] p-5"
                        >
                            <dt className="mt-2 text-sm text-neutral-content/85">
                                {stat.label}
                                {stat.note && (
                                    <span className="mt-1 block font-sign text-xs uppercase tracking-wider text-neutral-content/70">
                                        {stat.note}
                                    </span>
                                )}
                            </dt>
                            <dd
                                className={`font-sign text-4xl font-bold leading-none sm:text-5xl ${stat.tone}`}
                            >
                                {stat.value}
                            </dd>
                        </div>
                    ))}
                </dl>
            </div>
        </section>
    );
}
