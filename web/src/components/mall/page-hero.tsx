import type { ReactNode } from "react";

import { WallShapes } from "./memphis";

/**
 * The top of every page under the site header: a sign-board eyebrow, the
 * page title, a lead paragraph, the wall shapes behind, and the wall's teal
 * and coral rails along the bottom edge.
 */
export function PageHero({
    eyebrow,
    title,
    lead,
    children,
}: {
    /** Short label on a sign board, e.g. "Leaderboards". */
    eyebrow: string;
    title: ReactNode;
    lead?: ReactNode;
    /** Buttons or other content under the lead. */
    children?: ReactNode;
}) {
    return (
        <section className="relative overflow-hidden bg-base-200">
            <WallShapes className="absolute -left-6 top-6 hidden w-52 opacity-90 md:block lg:left-8 lg:w-60" />
            <WallShapes
                flip
                className="absolute -right-6 bottom-10 hidden w-52 opacity-90 md:block lg:right-8 lg:w-60"
            />
            <div className="relative mx-auto max-w-4xl px-6 py-16 text-center lg:py-24">
                <p className="sign text-sm">{eyebrow}</p>
                <h1 className="mt-6 font-display text-4xl font-extrabold leading-tight tracking-tight break-words min-[400px]:text-5xl sm:text-6xl lg:text-7xl">
                    {title}
                </h1>
                {lead && (
                    <p className="mx-auto mt-6 max-w-2xl text-xl opacity-80">
                        {lead}
                    </p>
                )}
                {children && (
                    <div className="mt-8 flex flex-wrap justify-center gap-4">
                        {children}
                    </div>
                )}
            </div>
            <div className="wall-stripes" aria-hidden="true" />
            <div className="border-b-2 border-base-content" />
        </section>
    );
}

/** The highlighted word in a hero title, tilted like a price sticker. */
export function Sticker({
    children,
    tone = "accent",
}: {
    children: ReactNode;
    tone?: "accent" | "secondary" | "info";
}) {
    const tones = {
        accent: "bg-accent text-accent-content",
        secondary: "bg-secondary text-secondary-content",
        info: "bg-info text-info-content",
    };
    return (
        <span
            className={`inline-block -rotate-1 rounded-lg px-3 ${tones[tone]}`}
        >
            {children}
        </span>
    );
}
