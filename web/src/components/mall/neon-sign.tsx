import type { ReactNode } from "react";

import { Zigzag } from "./memphis";

/**
 * The big sign over the concourse doors ("THRIFT WALK / MALL"): a black
 * board, coral neon lettering, a small teal line under it and a zigzag.
 * For a page's one hero sign. Small labels use the `.sign` class instead.
 */
export function NeonSign({
    children,
    sub,
    as: Tag = "div",
    className = "",
}: {
    children: ReactNode;
    /** The small line under the lettering, e.g. "MALL". */
    sub?: string;
    as?: "div" | "h1" | "h2" | "p";
    className?: string;
}) {
    return (
        <div
            className={`inline-flex flex-col items-center rounded-lg border-2 border-secondary bg-[var(--sign-board)] px-6 py-3 text-center shadow-[0_0_24px_rgb(0_168_150/0.25)] ${className}`}
        >
            <Tag className="neon-flicker font-sign text-2xl font-bold uppercase tracking-[0.18em] text-[var(--neon-coral)] [text-shadow:0_0_12px_rgb(255_75_75/0.6)] sm:text-3xl">
                {children}
            </Tag>
            {sub && (
                <span className="mt-0.5 font-sign text-xs font-bold uppercase tracking-[0.4em] text-[var(--neon-teal)]">
                    {sub}
                </span>
            )}
            <Zigzag className="mt-1.5 h-2 w-28" color="var(--neon-coral)" />
        </div>
    );
}
